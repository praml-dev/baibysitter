"""Drive b9r's real controlling terminal, without passing test passwords in argv."""

import errno
import os
import pty
import select
import signal
import sys
import termios
import time

prompts = (b"New management password (empty to cancel): ", b"Confirm management password: ")
answers = [sys.stdin.buffer.readline(), sys.stdin.buffer.readline()]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])

transcript = bytearray()
deadline = time.monotonic() + 70
sent = 0
try:
    while time.monotonic() < deadline:
        if sent < len(prompts) and prompts[sent] in transcript:
            # b9r prints the prompt just before read -s changes the line discipline.
            if not termios.tcgetattr(fd)[3] & termios.ECHO:
                answer = answers[sent]
                os.write(fd, answer[:1] if answer[:1] in (b"\x03", b"\x04") else answer)
                sent += 1
        if not select.select([fd], [], [], 0.02)[0]:
            continue
        try:
            chunk = os.read(fd, 4096)
        except OSError as exc:
            if exc.errno != errno.EIO:
                raise
            break
        if not chunk:
            break
        transcript.extend(chunk)
    else:
        raise TimeoutError("management PTY did not close")
finally:
    os.close(fd)
    if time.monotonic() >= deadline:
        os.kill(pid, signal.SIGKILL)
    _, status = os.waitpid(pid, 0)
for answer in answers:
    raw = answer.rstrip(b"\n")
    if len(raw) > 1 and raw in transcript:
        sys.exit("password leaked into management PTY transcript")
sys.stdout.buffer.write(transcript)
code = os.waitstatus_to_exitcode(status)
sys.exit(code if code >= 0 else 128 - code)
