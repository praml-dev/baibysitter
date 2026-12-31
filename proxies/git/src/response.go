package main

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"sync"
)

const (
	stdoutFrame byte = 1
	stderrFrame byte = 2
	exitFrame   byte = 3
	maxFrame         = 32 * 1024
)

type responseWriter struct {
	out    io.Writer
	cancel func()
	mu     sync.Mutex
}

func (w *responseWriter) write(kind byte, payload []byte) error {
	w.mu.Lock()
	defer w.mu.Unlock()
	var header [5]byte
	header[0] = kind
	binary.BigEndian.PutUint32(header[1:], uint32(len(payload)))
	if _, err := w.out.Write(header[:]); err != nil {
		return err
	}
	_, err := w.out.Write(payload)
	return err
}

func (w *responseWriter) stream(kind byte) frameStream {
	return frameStream{response: w, kind: kind}
}

type frameStream struct {
	response *responseWriter
	kind     byte
}

func (s frameStream) Write(p []byte) (int, error) {
	written := 0
	for len(p) > 0 {
		size := min(len(p), maxFrame)
		if err := s.response.write(s.kind, p[:size]); err != nil {
			s.response.cancel()
			return written, err
		}
		written += size
		p = p[size:]
	}
	return written, nil
}

func reject(out io.Writer, reason string) {
	response := &responseWriter{out: out}
	_ = response.write(stderrFrame, []byte(reason+"\n"))
	_ = response.write(exitFrame, []byte{1})
}

func readResponse(in io.Reader, stdout, stderr io.Writer) (int, error) {
	var header [5]byte
	for {
		if _, err := io.ReadFull(in, header[:]); err != nil {
			return 1, fmt.Errorf("Git proxy closed before sending an exit status: %w", err)
		}
		size := binary.BigEndian.Uint32(header[1:])
		if size > maxFrame {
			return 1, errors.New("Git proxy response exceeds frame limit")
		}
		switch header[0] {
		case stdoutFrame:
			if _, err := io.CopyN(stdout, in, int64(size)); err != nil {
				return 1, err
			}
		case stderrFrame:
			if _, err := io.CopyN(stderr, in, int64(size)); err != nil {
				return 1, err
			}
		case exitFrame:
			if size != 1 {
				return 1, errors.New("invalid Git proxy exit status")
			}
			var status [1]byte
			_, err := io.ReadFull(in, status[:])
			return int(status[0]), err
		default:
			return 1, errors.New("unknown Git proxy response type")
		}
	}
}
