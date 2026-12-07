package main

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"
)

const sysboxRuntime = "sysbox-runc"
const environmentLabel = "dev.baibysitter.managed"

//go:embed images/debian-13/Dockerfile
var dockerfile string

func createEnvironment(ctx context.Context, name string) error {
	runtimesJSON, err := dockerOutput(ctx, "info", "--format", "{{json .Runtimes}}")
	if err != nil {
		return fmt.Errorf("connect to Docker: %w", err)
	}
	var runtimes map[string]json.RawMessage
	if err := json.Unmarshal([]byte(runtimesJSON), &runtimes); err != nil {
		return fmt.Errorf("read Docker runtimes: %w", err)
	}
	if _, ok := runtimes[sysboxRuntime]; !ok {
		return errors.New("Docker does not advertise sysbox-runc; install and configure Sysbox on the Docker host")
	}

	build := exec.CommandContext(ctx, "docker", "build", "--quiet", "-")
	build.Stdin, build.Stderr = strings.NewReader(dockerfile), os.Stderr
	fmt.Fprintln(os.Stderr, "Building the Debian 13 Docker-in-Docker image…")
	output, err := build.Output()
	if err != nil {
		return fmt.Errorf("build Debian 13 image: %w", err)
	}
	image := strings.TrimSpace(string(output))
	if !strings.HasPrefix(image, "sha256:") || len(image) != 71 {
		return errors.New("Docker did not return an image ID")
	}

	id, err := dockerOutput(ctx, "create", "--name", name,
		"--runtime", sysboxRuntime, "--label", environmentLabel+"=true", image)
	if err != nil {
		return fmt.Errorf("create environment %s: %w", name, err)
	}

	if err := startEnvironment(ctx, id); err != nil {
		cleanup, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		logs := exec.CommandContext(cleanup, "docker", "logs", "--tail", "40", id)
		logs.Stdout, logs.Stderr = os.Stderr, os.Stderr
		_ = logs.Run()
		if _, cleanupErr := dockerOutput(cleanup, "rm", "--force", id); cleanupErr != nil {
			return errors.Join(err, fmt.Errorf("remove failed environment %s: %w", name, cleanupErr))
		}
		return err
	}

	fmt.Println(name)
	return nil
}

func startEnvironment(ctx context.Context, id string) error {
	if _, err := dockerOutput(ctx, "start", id); err != nil {
		return fmt.Errorf("start environment: %w", err)
	}

	ready, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	timer := time.NewTicker(time.Second)
	defer timer.Stop()
	for {
		probe, stop := context.WithTimeout(ready, 3*time.Second)
		err := exec.CommandContext(probe, "docker", "exec", id, "docker", "info").Run()
		stop()
		if err == nil {
			return nil
		}
		select {
		case <-ready.Done():
			return fmt.Errorf("the inner Docker daemon did not become ready: %w", ready.Err())
		case <-timer.C:
		}
	}
}

func runInEnvironment(ctx context.Context, name, user string, tty bool, payload []string) error {
	id, err := environmentID(ctx, name)
	if err != nil {
		return err
	}
	args := []string{"exec", "--interactive"}
	if tty {
		args = append(args, "--tty")
	}
	if user != "" {
		args = append(args, "--user", user)
	}
	args = append(append(args, id), payload...)
	cmd := exec.CommandContext(ctx, "docker", args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}

func removeEnvironment(ctx context.Context, name string) error {
	id, err := environmentID(ctx, name)
	if err != nil {
		return err
	}
	if _, err := dockerOutput(ctx, "rm", "--force", id); err != nil {
		return fmt.Errorf("remove environment %s: %w", name, err)
	}
	fmt.Println(name)
	return nil
}

func environmentID(ctx context.Context, name string) (string, error) {
	out, err := dockerOutput(ctx, "inspect", "--type", "container", "--format",
		"{{.Id}} {{.HostConfig.Runtime}} {{index .Config.Labels \""+environmentLabel+"\"}}", name)
	if err != nil {
		return "", fmt.Errorf("inspect environment %s: %w", name, err)
	}
	fields := strings.Fields(out)
	if len(fields) != 3 || len(fields[0]) != 64 || fields[1] != sysboxRuntime || fields[2] != "true" {
		return "", fmt.Errorf("%s is not a b9r-managed Sysbox environment", name)
	}
	return fields[0], nil
}

func dockerOutput(ctx context.Context, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "docker", args...)
	cmd.Stderr = os.Stderr
	out, err := cmd.Output()
	return strings.TrimSpace(string(out)), err
}
