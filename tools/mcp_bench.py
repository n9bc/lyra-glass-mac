#!/usr/bin/env python3
"""Bench client for Lyra's MCP server (docs/architecture/mcp_server.md).

Python standard library only.  Run it as `python3 tools/mcp_bench.py <command>`:

    state                         get_state and get_transmit, summarised
    call <tool> [json-args]       one read or control tool; prints its result
    tune --seconds N              one TUNE key-down through set_tune
    sweep --from A --to B --step S --seconds N [--stop-watts W]
                                  TUNE at each tune drive from A to B percent

Keying goes only through set_tune, into a dummy load.  Before each key-down
the script reads get_transmit and does not key if why_refused.tune says MCP
would refuse, or if the mode is CWL/CWU.  While keyed it polls once a second
and calls stop_transmit on any read error, an SWR trip, or a key-down still
on after its seconds + 2.  Every keying command ends by checking that MCP is
no longer keyed.  `call` will not run transmit tools; use tune or sweep.

The access token, when Lyra has one, is read from an environment variable
(LYRA_MCP_TOKEN, or the one --token-env names) and is never printed.
"""

import argparse
import http.client
import json
import os
import sys
import time

TRANSMIT_TOOLS = {"set_mox", "set_tune", "set_two_tone", "send_cw"}
CW_MODES = {"CWL", "CWU"}
POLL_S = 1.0
OVERRUN_S = 2.0


class Client:
    def __init__(self, host, port, token):
        self.conn = http.client.HTTPConnection(host, port, timeout=5)
        self.headers = {"Content-Type": "application/json"}
        if token:
            self.headers["Authorization"] = "Bearer " + token
        self.next_id = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                "clientInfo": {"name": "mcp-bench", "version": "1"}})

    def rpc(self, method, params=None):
        self.next_id += 1
        body = {"jsonrpc": "2.0", "id": self.next_id, "method": method}
        if params is not None:
            body["params"] = params
        self.conn.request("POST", "/mcp", json.dumps(body), self.headers)
        resp = self.conn.getresponse()
        data = resp.read()
        if resp.status != 200:
            raise RuntimeError(f"HTTP {resp.status} from {method}")
        reply = json.loads(data or b"{}")
        if "error" in reply:
            raise RuntimeError(f"{method}: {reply['error'].get('message')}")
        return reply["result"]

    def call(self, name, args=None):
        """(is_error, decoded result) for one tool call."""
        res = self.rpc("tools/call", {"name": name, "arguments": args or {}})
        text = res["content"][0]["text"]
        try:
            value = json.loads(text)
        except ValueError:
            value = text
        return bool(res.get("isError")), value


def log(msg):
    print(f"{time.strftime('%H:%M:%S')}  {msg}", flush=True)


def guard_of(tx):
    return tx.get("mcp_transmit") or {}


def keyed(tx):
    return guard_of(tx).get("state") not in (None, "idle")


def stop(c, why):
    err, d = c.call("stop_transmit")
    log(f"STOP_TRANSMIT ({why}) -> {'refused: ' + json.dumps(d) if err else 'ok'}")


def finish(c):
    """The not-keyed check every keying command ends with.  Returns 0 or 1."""
    err, tx = c.call("get_transmit")
    if err or keyed(tx):
        stop(c, "still keyed at the end" if not err else "final read failed")
        err, tx = c.call("get_transmit")
    g = guard_of(tx)
    ok = not err and not keyed(tx)
    log(f"final: state={g.get('state')} blocked={g.get('blocked')} "
        f"tune_drive={tx.get('tune_drive_percent')}% -> {'not keyed' if ok else 'STILL KEYED'}")
    return 0 if ok else 1


def may_tune(c):
    """None when a TUNE may start, else why not."""
    err, tx = c.call("get_transmit")
    if err:
        return f"get_transmit failed: {tx}"
    if tx.get("mode") in CW_MODES:
        return f"the mode is {tx.get('mode')}; this script does not key in CW"
    why = (tx.get("why_refused") or {}).get("tune")
    if why:
        return why
    if keyed(tx):
        return "MCP is already keyed"
    return None


def tune_once(c, seconds):
    """One set_tune key-down, watched.  Returns (best forward W, SWR then, ok)."""
    why = may_tune(c)
    if why:
        log(f"not keying: {why}")
        return 0.0, None, False
    err, d = c.call("set_tune", {"on": True, "seconds": seconds})
    if err:
        log(f"set_tune refused: {json.dumps(d)}")
        return 0.0, None, False
    t0 = time.monotonic()
    best_w, best_swr, ok = 0.0, None, True
    while True:
        time.sleep(POLL_S)
        try:
            err, tx = c.call("get_transmit")
        except Exception as ex:  # any failure to read while keyed ends the key-down
            stop(c, f"read failed: {ex}")
            return best_w, best_swr, False
        elapsed = time.monotonic() - t0
        if err:
            stop(c, "get_transmit returned an error")
            return best_w, best_swr, False
        g, m = guard_of(tx), tx.get("meters") or {}
        prot = tx.get("protection") or tx.get("protections") or {}
        w = m.get("forward_watts")
        if isinstance(w, (int, float)) and w > best_w:
            best_w, best_swr = w, m.get("swr")
        log(f"  +{elapsed:4.1f}s state={g.get('state')} left={g.get('seconds_left')} "
            f"fwd={w} W swr={m.get('swr')}")
        if prot.get("swr_tripped"):
            stop(c, "SWR protection tripped")
            return best_w, best_swr, False
        if not keyed(tx):
            log(f"  ended: {g.get('last_end')}")
            return best_w, best_swr, ok
        if elapsed > seconds + OVERRUN_S:
            stop(c, f"still keyed after {elapsed:.1f} s")
            return best_w, best_swr, False


def cmd_state(c, _args):
    _, st = c.call("get_state")
    _, tx = c.call("get_transmit")
    mcp = dict(st.get("mcp") or {})
    rx = next((r for r in st.get("receivers") or [] if r.get("selected")), {})
    print(json.dumps({
        "mcp": {k: v for k, v in mcp.items() if k != "token"},
        "receiver": {k: rx.get(k) for k in ("receiver", "band", "mode", "dial_hz")},
        "transmit": {k: tx.get(k) for k in ("mode", "tx_hz", "drive_percent", "tune_drive_percent",
                                            "tune_drive_mode", "console_tx_live", "why_refused")},
    }, indent=1))
    return 0


def cmd_call(c, args):
    if args.tool in TRANSMIT_TOOLS:
        log(f"not calling {args.tool}: transmit goes through `tune` or `sweep`")
        return 2
    try:
        params = json.loads(args.json) if args.json else {}
    except ValueError as ex:
        log(f"the arguments are not JSON: {ex}")
        return 2
    err, d = c.call(args.tool, params)
    print(json.dumps({"is_error": err, "result": d}, indent=1))
    return 1 if err else 0


def cmd_tune(c, args):
    try:
        tune_once(c, args.seconds)
    finally:
        rc = finish(c)
    return rc


def cmd_sweep(c, args):
    if args.step <= 0 or args.start > args.end:
        log("need --from <= --to and --step > 0")
        return 2
    steps = list(range(args.start, args.end + 1, args.step))
    if steps[-1] != args.end:
        steps.append(args.end)
    results = []
    try:
        for pct in steps:
            err, d = c.call("set_transmit", {"tune_drive_percent": pct})
            if err:
                log(f"set_transmit tune drive {pct}% refused: {json.dumps(d)}")
                break
            log(f"tune drive {pct}%")
            w, swr, ok = tune_once(c, args.seconds)
            results.append((pct, w, swr))
            log(f"{pct}%: forward {w:.2f} W, SWR {swr}")
            if not ok:
                break
            if args.stop_watts is not None and w >= args.stop_watts:
                log(f"reached {args.stop_watts} W at {pct}%")
                break
            time.sleep(1.5)  # the guard's cooldown between MCP key-downs
    finally:
        rc = finish(c)
    for pct, w, swr in results:
        print(f"{pct:3d}%  {w:6.2f} W  SWR {swr}")
    return rc


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=47810)
    p.add_argument("--token-env", default="LYRA_MCP_TOKEN",
                   help="environment variable holding the access token, if Lyra has one")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("state")
    pc = sub.add_parser("call")
    pc.add_argument("tool")
    pc.add_argument("json", nargs="?")
    pt = sub.add_parser("tune")
    pt.add_argument("--seconds", type=int, required=True)
    ps = sub.add_parser("sweep")
    ps.add_argument("--from", dest="start", type=int, required=True)
    ps.add_argument("--to", dest="end", type=int, required=True)
    ps.add_argument("--step", type=int, required=True)
    ps.add_argument("--seconds", type=int, required=True)
    ps.add_argument("--stop-watts", type=float)
    args = p.parse_args()
    if getattr(args, "seconds", 1) < 1:
        p.error("--seconds must be at least 1")

    try:
        c = Client(args.host, args.port, os.environ.get(args.token_env, ""))
    except (OSError, RuntimeError) as ex:
        log(f"cannot reach Lyra's MCP server at {args.host}:{args.port}: {ex}")
        return 2
    run = {"state": cmd_state, "call": cmd_call, "tune": cmd_tune, "sweep": cmd_sweep}[args.cmd]
    try:
        return run(c, args)
    except (OSError, RuntimeError) as ex:
        # tune and sweep have already run their not-keyed check in a finally.
        log(f"failed: {ex}")
        return 2


if __name__ == "__main__":
    sys.exit(main())
