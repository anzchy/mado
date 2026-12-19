#!/usr/bin/env python3
"""#1152 harness: control servicing during heavy-lock process scans.

usage: scan-service.py <heavy-lock.py> <case>; prints one JSON object.
"""
import importlib.util
import json
import os
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from unittest import mock

spec = importlib.util.spec_from_file_location('hl', sys.argv[1])
hl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hl)
case = sys.argv[2]

parent, worker = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
parent.setblocking(False)
groups, hosts, events = set(), set(), []
lock = threading.Lock()
host = subprocess.Popen(['/bin/sleep', '30'], start_new_session=True)
session = os.getsid(0)


def note(*event):
    with lock:
        events.append(list(event))


def service():
    hl.receive_control(parent, groups, hosts, session)


def register(pid=None):
    reply = hl.send_control(worker.fileno(), {'kind': 'host', 'pid': pid or host.pid})
    note('ack', reply.decode(errors='replace'))


def later(delay, action):
    def run():
        time.sleep(delay)
        action()
    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    return thread


slow_ps = ['/bin/sh', '-c', 'sleep 0.8; exec /bin/ps -axo pid=,pgid=,stat=']
result = {}
try:
    if case in ('scan-with-service', 'scan-without-service'):
        thread = later(0.1, register)
        rows = hl.process_rows(slow_ps, service=service if case == 'scan-with-service' else None)
        note('scan-done', rows is not None)
        if case == 'scan-without-service':
            # The supervisor loop services control after the scan returns.
            until = time.monotonic() + 3
            while thread.is_alive() and time.monotonic() < until:
                service()
                time.sleep(0.01)
        thread.join(5)
        result = {'hostRegistered': host.pid in hosts}
    elif case == 'requery-after-growth':
        calls = []

        def query(service=None):
            calls.append(service is not None)
            if len(calls) == 1:
                hosts.add(host.pid)  # what a mid-scan registration does
                return []
            return [(host.pid, os.getpgid(host.pid))]
        rows = hl.owned_state(-1, groups, hosts, query=query, service=lambda: None)
        result = {'calls': len(calls), 'serviceForwarded': all(calls), 'rows': rows, 'hostKept': host.pid in hosts}
    elif case == 'endless-growth':
        calls = []

        def query(service=None):
            calls.append(1)
            hosts.add(100000 + len(calls))
            return []
        rows = hl.owned_state(-1, groups, hosts, query=query, service=lambda: None)
        result = {'calls': len(calls), 'rows': rows}
    elif case == 'scan-timeout-under-traffic':
        children = []
        real = subprocess.Popen

        def capture(*args, **kwargs):
            child = real(*args, **kwargs)
            children.append(child)
            return child
        stop = threading.Event()

        def traffic():
            while not stop.is_set():
                register()
                time.sleep(0.3)
        thread = threading.Thread(target=traffic, daemon=True)
        thread.start()
        with mock.patch.object(hl.subprocess, 'Popen', capture):
            rows = hl.process_rows(['/bin/sleep', '5'], service=service)
        note('scan-done', rows)
        stop.set()
        thread.join(5)
        result = {'rows': rows, 'scanReturncode': children[0].returncode if children else None,
                  'ackedDuringScan': sum(1 for event in events[:events.index(['scan-done', rows])] if event[0] == 'ack')}
    elif case == 'exit-query-service':
        with tempfile.TemporaryDirectory() as directory:
            plan = os.path.join(directory, 'plan')
            with open(plan, 'w') as output:
                output.write('timeout')
            os.environ['MADO_HEAVY_FAULT_EXIT_QUERY_PLAN'] = plan
            thread = later(0.1, register)
            rows = hl.exit_query(service=service)
            note('scan-done', rows is not None)
            thread.join(5)
        result = {'rows': rows}
    elif case == 'growth-during-alternate-scan':
        root = os.getpgrp()
        calls = []

        def query(service=None):
            calls.append(1)
            if len(calls) == 1:
                return []  # the root group is missing: owned_state runs the alternate scan
            return [(os.getpid(), root), (host.pid, os.getpgid(host.pid))]

        def alternate(root_, groups_, hosts_, excluded=0, service=None):
            if service is not None:
                service()
            return [], False
        grow = lambda: hosts.add(host.pid)  # a registration served during the alternate scan
        with mock.patch.object(hl, 'ps_group_rows', alternate), mock.patch.object(hl, 'proc_group_rows', alternate):
            rows = hl.owned_state(root, groups, hosts, query=query, service=grow)
        result = {'calls': len(calls), 'rows': rows, 'hostKept': host.pid in hosts}
    elif case in ('service-raises', 'slow-service-finished-scan'):
        # Review L2 / L1: the scan child is never left running, and a finished scan is not discarded
        # because serving a request took the scan past its deadline.
        children = []
        real = subprocess.Popen

        def capture(*args, **kwargs):
            child = real(*args, **kwargs)
            children.append(child)
            return child
        calls = []

        def faulty():
            calls.append(1)
            if case == 'service-raises':
                raise BrokenPipeError('stderr closed')
            if len(calls) == 1:
                time.sleep(1.3)  # one forward that outlives the 1 s scan deadline
        command = ['/bin/sleep', '5'] if case == 'service-raises' else None
        with mock.patch.object(hl.subprocess, 'Popen', capture):
            rows = hl.process_rows(command, service=faulty)
        child = children[0] if children else None
        result = {'rows': rows, 'childRunning': child is not None and child.poll() is None,
                  'childReaped': child is not None and child.returncode is not None}
        if child is not None and child.poll() is None:
            child.kill()
            child.wait()
    else:
        result = {'error': f'unknown case {case}'}
finally:
    host.kill()
    host.wait()
print(json.dumps({**result, 'events': events}, default=list))
