package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os/user"
	"regexp"
	"strconv"
	"strings"
)

type gitRequest struct {
	User       string
	Host       string
	Port       int
	Repository string
}

var (
	loginPattern      = regexp.MustCompile(`^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,63}$`)
	hostLabelPattern  = regexp.MustCompile(`^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$`)
	repositoryPattern = regexp.MustCompile(`^[/~a-zA-Z0-9_][a-zA-Z0-9_./~ -]*$`)
)

func (r gitRequest) valid() bool {
	if !loginPattern.MatchString(r.User) || r.Port < 1 || r.Port > 65535 ||
		len(r.Repository) > 1024 || !repositoryPattern.MatchString(r.Repository) {
		return false
	}
	if net.ParseIP(r.Host) != nil {
		return true
	}
	if len(r.Host) > 253 {
		return false
	}
	for _, label := range strings.Split(strings.TrimSuffix(r.Host, "."), ".") {
		if !hostLabelPattern.MatchString(label) {
			return false
		}
	}
	return true
}

func parseGitSSH(args []string) (gitRequest, error) {
	request := gitRequest{Port: 22}
	for len(args) > 0 && strings.HasPrefix(args[0], "-") {
		switch {
		case args[0] == "--":
			args = args[1:]
			goto destination
		case len(args) >= 2 && args[0] == "-o" && args[1] == "SendEnv=GIT_PROTOCOL":
			args = args[2:]
		case len(args) >= 2 && args[0] == "-p":
			port, err := strconv.Atoi(args[1])
			if err != nil {
				return request, errors.New("invalid Git SSH port")
			}
			request.Port = port
			args = args[2:]
		default:
			return request, errors.New("unsupported Git SSH option")
		}
	}
destination:
	if len(args) != 2 {
		return request, errors.New("expected a Git SSH destination and command")
	}
	login, host, hasLogin := strings.Cut(args[0], "@")
	if !hasLogin {
		host = login
		account, err := user.Current()
		if err != nil {
			return request, errors.New("specify an SSH username in the remote URL")
		}
		login = account.Username
	}
	request.User = login
	request.Host = strings.TrimSuffix(strings.TrimPrefix(host, "["), "]")
	repository, ok := strings.CutPrefix(args[1], "git-upload-pack '")
	if !ok {
		return request, errors.New("only git-upload-pack is supported (clone and fetch)")
	}
	request.Repository, ok = strings.CutSuffix(repository, "'")
	if !ok || !request.valid() {
		return request, errors.New("invalid Git SSH destination or repository path")
	}
	return request, nil
}

func writeRequest(w io.Writer, request gitRequest) error {
	return json.NewEncoder(w).Encode(request)
}

func readRequest(line []byte) (gitRequest, error) {
	var request gitRequest
	decoder := json.NewDecoder(bytes.NewReader(line))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&request); err != nil {
		return request, err
	}
	if decoder.Decode(new(any)) != io.EOF || !request.valid() {
		return request, errors.New("invalid Git request")
	}
	return request, nil
}
