#!/usr/bin/env python3
"""Fake heavy-lock parent for #1152 tests: one SOCK_DGRAM control socket, scripted answers.

usage: control-parent.py <plan> <log> <command...>
<plan> is a comma list, one action per request (the last repeats): ok, no, drop (close the
reply FD unanswered), hold (never answer), late:<seconds> (answer OK after a delay),
kill-then-ok (SIGKILL the requested PID, wait until it is gone, then answer OK).
Each request appends one JSON line to <log>: the raw datagram, the number of passed FDs,
the action and the epoch time. stdin/stdout/stderr pass through to the command. Exits with
the command's status (128+signal when signalled).
"""
import json
import os
import signal
import socket
import subprocess
import sys
import threading
import time
from array import array

plan, log, command = sys.argv[1].split(','), sys.argv[2], sys.argv[3:]
parent, child = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
env = {**os.environ, 'MADO_HEAVY_CONTROL_FD': str(child.fileno())}
env.pop('MADO_HEAVY_FLOCK_FD', None)
process = subprocess.Popen(command, env=env, pass_fds=(child.fileno(),))
child.close()
for name in (signal.SIGTERM, signal.SIGINT):
    signal.signal(name, lambda number, frame: process.send_signal(number))
parent.settimeout(0.02)
held = []
count = 0


def answer(fd, data=b'OK'):
    try:
        os.write(fd, data)
    except OSError:
        pass
    finally:
        os.close(fd)


def gone(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except PermissionError:
        return False
    return False


while process.poll() is None:
    try:
        data, ancillary, _, _ = parent.recvmsg(4096, socket.CMSG_SPACE(4 * array('i').itemsize))
    except (socket.timeout, BlockingIOError):
        continue
    fds = array('i')
    for level, kind, payload in ancillary:
        if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
            fds.frombytes(payload[:len(payload) - len(payload) % fds.itemsize])
    action = plan[min(count, len(plan) - 1)]
    count += 1
    with open(log, 'a') as output:
        output.write(json.dumps({'data': data.decode(errors='replace'), 'fds': len(fds),
                                 'action': action, 'at': time.time() * 1000}) + '\n')
    for fd in fds:
        if action == 'ok':
            answer(fd)
        elif action == 'no':
            answer(fd, b'NO')
        elif action == 'drop':
            os.close(fd)
        elif action == 'hold':
            held.append(fd)
        elif action.startswith('late:'):
            threading.Timer(float(action[5:]), answer, (fd,)).start()
        elif action == 'kill-then-ok':
            pid = int(json.loads(data).get('pid', 0))
            if pid > 0:
                try:
                    os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass
                until = time.monotonic() + 5
                while not gone(pid) and time.monotonic() < until:
                    time.sleep(0.01)
            answer(fd)
        else:
            os.close(fd)
status = process.returncode
for fd in held:
    os.close(fd)
os._exit(128 - status if status < 0 else status)
