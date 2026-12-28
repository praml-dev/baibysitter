package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	githubSSH   = "git@github.com"
	maxSessions = 16
)

var repositoryName = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9-]{0,38}/[a-zA-Z0-9_.-]{1,100}$`)

func validRepository(name string) bool {
	repo := filepath.Base(name)
	return repositoryName.MatchString(name) && repo != "." && repo != ".."
}

func main() {
	log.SetFlags(0)
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "serve":
			if err := serve(os.Args[2:]); err != nil {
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
	log.Fatal("usage: b9r-git-proxy serve [flags] | client git@github.com <git-upload-pack command>")
}

func client(args []string) (int, error) {
	if len(args) != 2 || args[0] != githubSSH {
		return 1, errors.New("only git@github.com is supported")
	}
	path, ok := strings.CutPrefix(args[1], "git-upload-pack '")
	if !ok {
		return 1, errors.New("only git-upload-pack is supported (clone and fetch)")
	}
	path, ok = strings.CutSuffix(path, "'")
	repo := strings.TrimSuffix(path, ".git")
	if !ok || !validRepository(repo) {
		return 1, errors.New("invalid GitHub repository")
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
	if _, err := fmt.Fprintln(conn, repo); err != nil {
		return 1, err
	}
	go func() {
		_, _ = io.Copy(conn, os.Stdin)
		_ = conn.(*net.TCPConn).CloseWrite()
	}()
	return readResponse(conn, os.Stdout, os.Stderr)
}

func serve(args []string) error {
	flags := flag.NewFlagSet("serve", flag.ContinueOnError)
	subnet := flags.String("workspace-cidr", "", "IPv4 CIDR of the workspace bridge")
	allowlist := flags.String("allowlist", "/run/b9r-git/allowlist.json", "JSON map of repositories to SSH identity files")
	knownHosts := flags.String("known-hosts", "/run/b9r-git/known_hosts", "trusted OpenSSH host keys")
	if err := flags.Parse(args); err != nil {
		return err
	}
	repos, err := loadAllowlist(*allowlist)
	if err != nil {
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
	log.Printf("Git proxy listening on %s for %d repositories", listener.Addr(), len(repos))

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
				handle(conn, repos, *knownHosts)
			}()
		default:
			_ = conn.SetWriteDeadline(time.Now().Add(time.Second))
			reject(conn, "Git proxy is busy")
			_ = conn.Close()
		}
	}
}

func loadAllowlist(path string) (map[string]string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var repos map[string]string
	if err := json.Unmarshal(data, &repos); err != nil {
		return nil, err
	}
	if len(repos) == 0 {
		return nil, errors.New("allowlist is empty")
	}
	for repo, key := range repos {
		// OpenSSH expands %, $ and ~ in identity paths. Accept literal file paths only.
		if !validRepository(repo) || !filepath.IsAbs(key) || strings.ContainsAny(key, "%$~\r\n\x00") {
			return nil, fmt.Errorf("invalid allowlist entry for %q", repo)
		}
	}
	return repos, nil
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

func handle(conn net.Conn, repos map[string]string, knownHosts string) {
	defer conn.Close()
	deadline := time.Now().Add(5 * time.Minute)
	_ = conn.SetDeadline(deadline)
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	input := bufio.NewReaderSize(conn, 256)
	line, err := input.ReadSlice('\n')
	if err != nil {
		reject(conn, "invalid Git proxy request")
		return
	}
	_ = conn.SetReadDeadline(deadline)
	repo := string(line[:len(line)-1])
	key, allowed := repos[repo]
	if !allowed {
		reject(conn, "repository is not allowed")
		return
	}

	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/usr/bin/ssh", "-F", "/dev/null", "-T",
		"-oBatchMode=yes", "-oIdentitiesOnly=yes", "-oIdentityAgent=none",
		"-oForwardAgent=no", "-oClearAllForwardings=yes",
		"-oStrictHostKeyChecking=yes", "-oGlobalKnownHostsFile=/dev/null",
		"-oUserKnownHostsFile="+knownHosts, "-oConnectTimeout=10",
		"-oServerAliveInterval=15", "-oServerAliveCountMax=2",
		"-i", key, githubSSH, "git-upload-pack '"+repo+".git'")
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
