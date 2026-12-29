"""Drive b9r's real setup prompt without exposing test passwords in argv."""

import errno
import os
import pty
import select
import signal
import sys
import termios
import time

change_prompt = b"Management password is already set. Change it? [y/N]: "
password_prompt = b"Management password (empty to disable): "
answers = sys.stdin.buffer.readlines()
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])

transcript = bytearray()
deadline = time.monotonic() + 70
answer_index = 0
sent_change = False
sent_password = False
try:
    while time.monotonic() < deadline:
        if not sent_change and change_prompt in transcript:
            if answer_index >= len(answers):
                os.write(fd, b"\x04")
            else:
                os.write(fd, answers[answer_index])
                answer_index += 1
            sent_change = True
        if not sent_password and password_prompt in transcript and not termios.tcgetattr(fd)[3] & termios.ECHO:
            answer = answers[answer_index] if answer_index < len(answers) else b""
            if answer_index < len(answers):
                answer_index += 1
            if not answer:
                os.write(fd, b"\x04")
            else:
                os.write(fd, answer[:1] if answer[:1] in (b"\x03", b"\x04") else answer)
            sent_password = True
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
        raise TimeoutError("setup PTY did not close")
finally:
    os.close(fd)
    if time.monotonic() >= deadline:
        os.kill(pid, signal.SIGKILL)
    _, status = os.waitpid(pid, 0)
for answer in answers:
    raw = answer.rstrip(b"\n")
    if len(raw) > 1 and raw in transcript:
        sys.exit("password leaked into setup PTY transcript")
sys.stdout.buffer.write(transcript)
code = os.waitstatus_to_exitcode(status)
sys.exit(code if code >= 0 else 128 - code)
