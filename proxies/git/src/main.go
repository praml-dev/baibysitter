package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const maxSessions = 16
const sshDirectory = "/run/b9r-git/ssh"

func main() {
	log.SetFlags(0)
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "serve":
			if err := serve(os.Args[2:]); err != nil {
				log.Fatal(err)
			}
			return
		case "ready":
			if err := ready(os.Args[2:]); err != nil {
				log.Fatal(err)
			}
			return
		case "client":
			code, err := client(os.Args[2:])
			if err != nil {
				log.Fatal(err)
			}
			os.Exit(code)
		}
	}
	log.Fatal("usage: b9r-git-proxy serve [flags] | client [SSH options] destination <git-upload-pack command>")
}

func client(args []string) (int, error) {
	request, err := parseGitSSH(args)
	if err != nil {
		return 1, err
	}
	address := os.Getenv("B9R_GIT_PROXY")
	if address == "" {
		address = "b9r-proxy-git:9418"
	}
	conn, err := net.DialTimeout("tcp", address, 5*time.Second)
	if err != nil {
		return 1, err
	}
	defer conn.Close()
	if err := writeRequest(conn, request); err != nil {
		return 1, err
	}
	go func() {
		_, _ = io.Copy(conn, os.Stdin)
		_ = conn.(*net.TCPConn).CloseWrite()
	}()
	return readResponse(conn, os.Stdout, os.Stderr)
}

func ready(args []string) error {
	flags := flag.NewFlagSet("ready", flag.ContinueOnError)
	subnet := flags.String("workspace-cidr", "", "IPv4 CIDR of the workspace bridge")
	if err := flags.Parse(args); err != nil {
		return err
	}
	address, err := workspaceAddress(*subnet)
	if err != nil {
		return err
	}
	conn, err := net.DialTimeout("tcp4", net.JoinHostPort(address, "9418"), time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(time.Second))
	// The empty repository is always rejected. An exit frame proves that the
	// serving process can accept and handle requests.
	if _, err := fmt.Fprintln(conn); err != nil {
		return err
	}
	code, err := readResponse(conn, io.Discard, io.Discard)
	if err == nil && code != 1 {
		return errors.New("unexpected Git proxy readiness response")
	}
	return err
}

func serve(args []string) error {
	flags := flag.NewFlagSet("serve", flag.ContinueOnError)
	subnet := flags.String("workspace-cidr", "", "IPv4 CIDR of the workspace bridge")
	if err := flags.Parse(args); err != nil {
		return err
	}
	address, err := workspaceAddress(*subnet)
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", net.JoinHostPort(address, "9418"))
	if err != nil {
		return err
	}
	defer listener.Close()
	log.Printf("Git proxy listening on %s", listener.Addr())

	slots := make(chan struct{}, maxSessions)
	for {
		conn, err := listener.Accept()
		if err != nil {
			return err
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				handle(conn)
			}()
		default:
			_ = conn.SetWriteDeadline(time.Now().Add(time.Second))
			reject(conn, "Git proxy is busy")
			_ = conn.Close()
		}
	}
}

func workspaceAddress(cidr string) (string, error) {
	ip, subnet, err := net.ParseCIDR(cidr)
	if err != nil || ip.To4() == nil || len(subnet.Mask) != net.IPv4len {
		return "", fmt.Errorf("invalid IPv4 workspace CIDR %q", cidr)
	}
	addresses, err := net.InterfaceAddrs()
	if err != nil {
		return "", err
	}
	var match string
	for _, address := range addresses {
		ip, _, err := net.ParseCIDR(address.String())
		if err != nil || !subnet.Contains(ip) {
			continue
		}
		if match != "" {
			return "", fmt.Errorf("multiple listener addresses in workspace CIDR %s", cidr)
		}
		match = ip.String()
	}
	if match == "" {
		return "", fmt.Errorf("no listener address in workspace CIDR %s", cidr)
	}
	return match, nil
}

func sshIdentityFiles(directory string) ([]string, error) {
	entries, err := os.ReadDir(directory)
	if err != nil {
		return nil, err
	}
	var keys []string
	for _, entry := range entries {
		if !entry.Type().IsRegular() || strings.ContainsAny(entry.Name(), "%$~\r\n") {
			continue
		}
		path := filepath.Join(directory, entry.Name())
		file, err := os.Open(path)
		if err != nil {
			continue
		}
		header, err := bufio.NewReaderSize(file, 128).ReadSlice('\n')
		_ = file.Close()
		if err != nil {
			continue
		}
		switch strings.TrimRight(string(header), "\r\n") {
		case "-----BEGIN OPENSSH PRIVATE KEY-----", "-----BEGIN RSA PRIVATE KEY-----",
			"-----BEGIN EC PRIVATE KEY-----", "-----BEGIN DSA PRIVATE KEY-----",
			"-----BEGIN PRIVATE KEY-----", "-----BEGIN ENCRYPTED PRIVATE KEY-----":
			keys = append(keys, path)
		}
	}
	return keys, nil
}

func handle(conn net.Conn) {
	defer conn.Close()
	deadline := time.Now().Add(5 * time.Minute)
	_ = conn.SetDeadline(deadline)
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	input := bufio.NewReaderSize(conn, 4096)
	line, err := input.ReadSlice('\n')
	if err != nil {
		reject(conn, "invalid Git proxy request")
		return
	}
	_ = conn.SetReadDeadline(deadline)
	request, err := readRequest(line)
	if err != nil {
		reject(conn, "invalid Git proxy request")
		return
	}

	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	sshArgs := []string{"-F", "/dev/null", "-T",
		"-oBatchMode=yes", "-oIdentitiesOnly=yes", "-oIdentityAgent=none",
		"-oForwardAgent=no", "-oClearAllForwardings=yes",
		"-oStrictHostKeyChecking=yes", "-oGlobalKnownHostsFile=/dev/null",
		"-oUserKnownHostsFile=" + sshDirectory + "/known_hosts " + sshDirectory + "/known_hosts2",
		"-oConnectTimeout=10", "-oServerAliveInterval=15", "-oServerAliveCountMax=2"}
	keys, err := sshIdentityFiles(sshDirectory)
	if err != nil || len(keys) == 0 {
		reject(conn, "no usable SSH key files in the proxy SSH directory")
		return
	}
	for _, key := range keys {
		sshArgs = append(sshArgs, "-i", key)
	}
	sshArgs = append(sshArgs, "-p", strconv.Itoa(request.Port), "-l", request.User,
		"--", request.Host, "git-upload-pack '"+request.Repository+"'")
	cmd := exec.CommandContext(ctx, "/usr/bin/ssh", sshArgs...)
	response := &responseWriter{out: conn, cancel: cancel}
	cmd.Stdout = response.stream(stdoutFrame)
	cmd.Stderr = response.stream(stderrFrame)

	upstreamInput, err := cmd.StdinPipe()
	if err != nil {
		reject(conn, "could not open upstream SSH input")
		return
	}
	defer upstreamInput.Close()
	if err := cmd.Start(); err != nil {
		reject(conn, "could not start upstream SSH")
		return
	}
	go func() {
		_, err := io.Copy(upstreamInput, input)
		_ = upstreamInput.Close()
		if err != nil {
			cancel()
		}
	}()
	code := byte(0)
	if err := cmd.Wait(); err != nil {
		code = 1
		var exit *exec.ExitError
		if errors.As(err, &exit) && exit.ExitCode() > 0 {
			code = byte(exit.ExitCode())
		}
	}
	_ = response.write(exitFrame, []byte{code})
}
