#!/usr/bin/env python3
"""Reports which windows host a herdr agent that needs you.

Prints one JSON line whenever the answer changes:

    {"blocked": 1, "done": 0, "pids": [8145, 8127, ...]}

`blocked` and `done` count agents waiting on an answer and agents that
finished a turn you have not looked at yet. `pids` are every herdr client
process and its ancestors, so the bar can match them against window pids to
find the terminal (and so the workspace) herdr is showing in. Nothing is
printed while herdr is not running.

Listens for herdr's agent status events and also re-reads every few seconds,
in case an event is missed or herdr restarts.
"""

import json
import os
import select
import socket
import subprocess
import sys
import time

SOCKET = os.path.join(os.environ.get("HOME", ""), ".config", "herdr", "herdr.sock")
POLL = 5.0
ATTENTION = ("blocked", "done")


def agents():
    try:
        out = subprocess.run(["herdr", "agent", "list"], capture_output=True, text=True, timeout=3).stdout
        return json.loads(out)["result"]["agents"]
    except Exception:
        return None


def parent(pid):
    try:
        with open(f"/proc/{pid}/stat") as f:
            stat = f.read()
        return int(stat[stat.rindex(")") + 2:].split()[1])
    except Exception:
        return 0


def client_pids():
    pids = set()
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            with open(f"/proc/{entry}/cmdline", "rb") as f:
                argv = f.read().split(b"\0")
        except Exception:
            continue
        if not argv or os.path.basename(argv[0]) != b"herdr" or b"server" in argv[1:]:
            continue
        pid = int(entry)
        while pid > 1 and pid not in pids:
            pids.add(pid)
            pid = parent(pid)
    return sorted(pids)


def subscribe(panes):
    subs = [{"type": t} for t in ("pane.created", "pane.closed", "pane.agent_detected", "pane.updated", "workspace.updated")]
    subs += [{"type": "pane.agent_status_changed", "pane_id": p} for p in panes]
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.connect(SOCKET)
        s.sendall((json.dumps({"id": "bar", "method": "events.subscribe", "params": {"subscriptions": subs}}) + "\n").encode())
        return s
    except Exception:
        return None


def main():
    last = None
    sock = None
    panes = None
    while True:
        listed = agents()
        if listed is None:
            report = {"blocked": 0, "done": 0, "pids": []}
        else:
            report = {
                "blocked": sum(1 for a in listed if a.get("agent_status") == "blocked"),
                "done": sum(1 for a in listed if a.get("agent_status") == "done"),
                "pids": client_pids(),
            }
            ids = sorted(a.get("pane_id", "") for a in listed)
            if sock is None or ids != panes:
                if sock:
                    sock.close()
                panes = ids
                sock = subscribe(panes)
        line = json.dumps(report, sort_keys=True)
        if line != last:
            print(line, flush=True)
            last = line

        if sock is None:
            time.sleep(POLL)
            continue
        ready, _, _ = select.select([sock], [], [], POLL)
        if ready:
            try:
                data = sock.recv(65536)
            except Exception:
                data = b""
            if not data:
                sock.close()
                sock = None
            # Let a burst of events settle before reading again.
            time.sleep(0.15)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
