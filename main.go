package main

import (
	"context"
	_ "embed"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"syscall"
)

var version = "dev"

//go:embed install.sh
var installer string

var validName = regexp.MustCompile("^[a-zA-Z0-9][a-zA-Z0-9_.-]*$")

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := dispatch(ctx, os.Args[1:]); err != nil {
		var usage usageError
		var exit *exec.ExitError
		switch {
		case errors.As(err, &usage):
			fmt.Fprintln(os.Stderr, "b9r:", err)
			os.Exit(2)
		case errors.As(err, &exit):
			os.Exit(exit.ExitCode())
		default:
			fmt.Fprintln(os.Stderr, "b9r:", err)
			os.Exit(1)
		}
	}
}

type usageError string

func (e usageError) Error() string { return string(e) }

func dispatch(ctx context.Context, args []string) error {
	if len(args) == 0 {
		update(ctx, "--check")
	}
	switch {
	case len(args) == 0 || (len(args) == 1 && slices.Contains([]string{"help", "--help", "-h"}, args[0])):
		fmt.Print("Usage:\n" +
			"  b9r create debian:13 --name NAME\n" +
			"  b9r run --name NAME [--as USER] [--tty] -- COMMAND [ARG...]\n" +
			"  b9r rm --name NAME\n" +
			"  b9r update\n" +
			"  b9r --version\n")
		return nil
	case len(args) == 1 && args[0] == "--version":
		fmt.Println("b9r", version)
		return nil
	case len(args) == 1 && args[0] == "update":
		return update(ctx, "--update")
	}

	command, args := args[0], args[1:]
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	var name, user string
	var tty bool
	flags.StringVar(&name, "name", "", "environment name")

	var payload []string
	switch command {
	case "create":
		if len(args) == 0 || (args[0] != "debian:13" && args[0] != "debian-13") {
			return usageError("usage: b9r create debian:13 --name NAME")
		}
		args = args[1:]
	case "run":
		flags.StringVar(&user, "as", "", "user inside the environment")
		flags.BoolVar(&tty, "tty", false, "allocate a terminal")
		boundary := slices.Index(args, "--")
		if boundary < 0 || boundary == len(args)-1 {
			return usageError("usage: b9r run --name NAME [--as USER] [--tty] -- COMMAND [ARG...]")
		}
		payload, args = args[boundary+1:], args[:boundary]
	case "rm":
	default:
		return usageError("unknown command " + command + ". See b9r --help")
	}

	if err := flags.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return nil
		}
		return usageError(err.Error())
	}
	if flags.NArg() != 0 || !validName.MatchString(name) {
		return usageError("provide a valid --name and place command arguments after --")
	}

	switch command {
	case "create":
		return createEnvironment(ctx, name)
	case "run":
		return runInEnvironment(ctx, name, user, tty, payload)
	default:
		return removeEnvironment(ctx, name)
	}
}

func update(ctx context.Context, mode string) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	currentPath, err := os.Executable()
	if err != nil {
		return err
	}
	current, err := os.Stat(currentPath)
	if err != nil {
		return err
	}
	installed, err := os.Lstat(filepath.Join(home, ".local", "bin", "b9r"))
	if err != nil || !os.SameFile(current, installed) {
		if mode == "--check" {
			return nil
		}
		return errors.New("self-update requires the installation at ~/.local/bin/b9r")
	}

	// Use a command string so Bash leaves stdin connected to the user's terminal.
	cmd := exec.CommandContext(ctx, "bash", "-c", installer, "b9r", mode)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		if mode == "--check" {
			fmt.Fprintln(os.Stderr, "b9r: update check failed; retry with b9r update")
			return nil
		}
		return err
	}
	return nil
}
