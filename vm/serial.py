"""Drives the guest's root debug shell on the serial console: waits for it, runs
one command, powers the guest off and exits with the command's status.
Usage: serial.py SOCKET LOG TIMEOUT_SECONDS COMMAND"""
import re
import socket
import sys
import time

path, log_path, timeout, command = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
deadline = time.monotonic() + timeout
s = socket.socket(socket.AF_UNIX)
while True:
    try:
        s.connect(path)
        break
    except (FileNotFoundError, ConnectionRefusedError):
        if time.monotonic() > deadline:
            sys.exit("no serial socket")
        time.sleep(0.2)
s.settimeout(1)
log = open(log_path, "wb")
pending = b""


def read():
    global pending
    try:
        data = s.recv(65536)
    except TimeoutError:
        return b""
    if not data:
        sys.exit("guest closed the console before the result")
    log.write(data)
    log.flush()
    pending = (pending + data)[-4000:]
    return data


next_probe = 0
started = time.monotonic()
while b"\rSERIAL_READY\r\n" not in pending:
    if time.monotonic() > min(deadline, started + 180):
        sys.exit("guest shell not ready")
    if time.monotonic() >= next_probe:
        s.sendall(b"\necho SERIAL_READY\n")
        next_probe = time.monotonic() + 3
    read()

pending = b""
s.sendall(f'{command}; printf "\\nGUEST_RESULT=%s\\n" "$?"\n'.encode())
status = None
while status is None:
    if time.monotonic() > deadline:
        print("timeout", file=sys.stderr)
        status = 124
        break
    read()
    match = re.search(rb"\nGUEST_RESULT=([0-9]+)\r?\n", pending)
    if match:
        status = int(match[1])

s.sendall(b"sync; systemctl poweroff\n")
end = time.monotonic() + 90
while time.monotonic() < end:
    try:
        data = s.recv(65536)
    except TimeoutError:
        continue
    except OSError:
        break
    if not data:  # QEMU exited
        break
    log.write(data)
sys.exit(status)
