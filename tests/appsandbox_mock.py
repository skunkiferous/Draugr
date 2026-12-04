#!/usr/bin/env python3
"""Stand in for the AppSandbox daemon when testing Forge PowerShell scripts.

Let tests/forge-api.bats start this server. Do not start it by hand.

The server handles the HTTP routes that the scripts use. It logs each
authenticated request as "METHOD /path". Tests can check the order of
requests such as /shutdown before /stop and branch removal before restart.

The server models these API responses:
  - A request to snapshot a running VM returns 409.
  - /shutdown requests a clean stop. With --ignore-shutdown, it leaves the
    VM running so the caller can exercise the timeout and /stop fallback.
  - An unknown VM returns 404. A bad bearer token returns 401.

The server tracks whether each VM runs or stops. It leaves timing and
snapshot defects to the callers and their test fixtures.

    python3 tests/appsandbox_mock.py --port N --state FILE [--log FILE] [--ignore-shutdown]

The mock reads the JSON state file at startup. It updates that file
after each change so tests can inspect the result.

    {"token": "...", "vms": {"test": {"running": false, "diskDirectory": "C:\\\\ForgeLayers",
     "ramMb": 8192, "snapshots": [], "current": {"snapIndex": -1, "branchIndex": -1}}}}
"""
import argparse
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

ARGS = None
STATE = None
LOCK = threading.Lock()
# Count requests to the route for one VM. --fail-vm-get-after uses this count.
VM_GETS = 0


def save():
    with open(ARGS.state, "w", encoding="utf-8") as fh:
        json.dump(STATE, fh, indent=2)


def note(method, path):
    if ARGS.log:
        with open(ARGS.log, "a", encoding="utf-8") as fh:
            fh.write("%s %s\n" % (method, path))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    # --- plumbing ---------------------------------------------------------------------
    def reply(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass  # our own log is the real one. note() writes it

    def authed(self):
        want = "Bearer " + STATE["token"]
        if self.headers.get("Authorization") != want:
            self.reply(401, {"errorCode": "unauthorized"})
            return False
        return True

    def vm(self, name):
        v = STATE["vms"].get(name)
        if v is None:
            self.reply(404, {"errorCode": "not_found"})
        return v

    # --- routing ----------------------------------------------------------------------
    # Match the most specific routes first. Use the same paths as AppSandbox.
    def do_GET(self):
        if not self.authed():
            return
        note("GET", self.path)
        with LOCK:
            if self.path == "/v1/version":
                return self.reply(200, {"version": "0.1.8-mock",
                                        "capabilities": {"snapshots": True, "templates": True}})
            if self.path == "/v1/vms":
                if ARGS.fail_vm_list:
                    return self.reply(500, {"error": {"code": "core_failure"}})
                return self.reply(200, {"vms": [dict(name=k, running=v["running"])
                                                for k, v in STATE["vms"].items()]})
            m = re.match(r"^/v1/vms/([^/]+)/snapshots$", self.path)
            if m:
                v = self.vm(m.group(1))
                if v is None:
                    return
                return self.reply(200, {"snapshots": v.get("snapshots", []),
                                        "baseBranches": v.get("baseBranches", []),
                                        "current": v.get("current",
                                                         {"snapIndex": -1, "branchIndex": -1})})
            m = re.match(r"^/v1/vms/([^/]+)/sshInfo$", self.path)
            if m:
                v = self.vm(m.group(1))
                if v is None:
                    return
                return self.reply(200, {"port": v.get("sshPort", 57350),
                                        "user": v.get("user", "forge")})
            m = re.match(r"^/v1/vms/([^/]+)$", self.path)
            if m:
                global VM_GETS
                VM_GETS += 1
                if ARGS.fail_vm_get_after and VM_GETS >= ARGS.fail_vm_get_after:
                    return self.reply(500, {"error": {"code": "core_failure"}})
                v = self.vm(m.group(1))
                if v is None:
                    return
                out = dict(v)
                out.pop("snapshots", None)
                out["name"] = m.group(1)
                return self.reply(200, out)
            return self.reply(404, {"errorCode": "not_found"})

    def do_POST(self):
        if not self.authed():
            return
        note("POST", self.path)
        n = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            body = {}
        with LOCK:
            m = re.match(r"^/v1/vms/([^/]+)/(start|stop|shutdown|delete)$", self.path)
            if m:
                name, verb = m.group(1), m.group(2)
                v = self.vm(name)
                if v is None:
                    return
                if verb == "start":
                    # Starting a VM creates a branch. Rollback must discard the
                    # old branch before the next start. The log shows that order.
                    if body.get("branchName") is not None:
                        si = int(body.get("snapIndex", -1))
                        snap = next((s for s in v.get("snapshots", []) if s["index"] == si), None)
                        if snap is None:
                            return self.reply(404, {"errorCode": "no_such_snapshot"})
                        bi = max([b["index"] for b in snap.get("branches", [])] + [-1]) + 1
                        snap.setdefault("branches", []).append(
                            {"index": bi, "name": body["branchName"]})
                        snap["branchCount"] = len(snap["branches"])
                        v["current"] = {"snapIndex": si, "branchIndex": bi}
                    v["running"] = True
                elif verb == "shutdown":
                    # With --ignore-shutdown, accept the request and leave the
                    # VM running. The caller can then reach its timeout.
                    if not ARGS.ignore_shutdown:
                        v["running"] = False
                elif verb == "stop":
                    v["running"] = False
                elif verb == "delete":
                    if v["running"]:
                        return self.reply(409, {"errorCode": "vm_running"})
                    del STATE["vms"][name]
                save()
                return self.reply(202, {"accepted": True})

            m = re.match(r"^/v1/vms/([^/]+)/snapshots$", self.path)
            if m:
                v = self.vm(m.group(1))
                if v is None:
                    return
                # AppSandbox returns 409 if the caller tries to snapshot a running VM.
                if v["running"]:
                    return self.reply(409, {"errorCode": "vm_running"})
                snaps = v.setdefault("snapshots", [])
                idx = max([s["index"] for s in snaps] + [-1]) + 1
                snaps.append({"index": idx, "name": body.get("name") or "snapshot",
                              "branchCount": 1,
                              "branches": [{"index": 0, "name": "Default Branch"}]})
                # A snapshot moves the VM to a new branch of it. A test on the real daemon
                # showed this. `rollback` is written for that state.
                v["current"] = {"snapIndex": idx, "branchIndex": 0}
                save()
                return self.reply(202, {"accepted": True})
            return self.reply(404, {"errorCode": "not_found"})

    def do_DELETE(self):
        if not self.authed():
            return
        note("DELETE", self.path)
        with LOCK:
            m = re.match(r"^/v1/vms/([^/]+)/snapshots/(-?\d+)/branches/(\d+)$", self.path)
            if m:
                v = self.vm(m.group(1))
                if v is None:
                    return
                si, bi = int(m.group(2)), int(m.group(3))
                snap = next((s for s in v.get("snapshots", []) if s["index"] == si), None)
                if snap is None:
                    return self.reply(404, {"errorCode": "no_such_snapshot"})
                before = len(snap.get("branches", []))
                snap["branches"] = [b for b in snap.get("branches", []) if b["index"] != bi]
                if len(snap["branches"]) == before:
                    return self.reply(404, {"errorCode": "no_such_branch"})
                snap["branchCount"] = len(snap["branches"])
                save()
                return self.reply(200, {"deleted": True})
            return self.reply(404, {"errorCode": "not_found"})


def main():
    global ARGS, STATE
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, required=True)
    p.add_argument("--state", required=True)
    p.add_argument("--log")
    p.add_argument("--ignore-shutdown", action="store_true")
    # AppSandbox returns 500 when it cannot read the VM state. Test that
    # callers report the failure instead of treating the VM as stopped or gone.
    #
    # --fail-vm-get-after N returns 500 on the Nth single-VM request and each
    # later request. Earlier requests can succeed so a script reaches its
    # wait for a stop or its check after deletion.
    p.add_argument("--fail-vm-get-after", type=int, default=0)
    # --fail-vm-list makes every GET /v1/vms request return 500.
    # daemon.ps1 uses that list to read the VM state.
    p.add_argument("--fail-vm-list", action="store_true")
    ARGS = p.parse_args()
    with open(ARGS.state, encoding="utf-8") as fh:
        STATE = json.load(fh)
    HTTPServer(("127.0.0.1", ARGS.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
