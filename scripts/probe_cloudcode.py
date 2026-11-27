#!/usr/bin/env python3
"""Three-route probe for Antigravity's Cloud Code endpoint.

Decides whether `loadCodeAssist: EOF` is a link-layer failure or an
account/session-layer issue. Uses only stdlib plus the system curl.

Usage:
    python probe_cloudcode.py [--proxy 127.0.0.1:7890] [--target URL] [--timeout 12]

Verdict guide:
    SOCKS5 -> 401 UNAUTHENTICATED, HTTP_CONNECT -> TLS/EOF
        => HTTPS_PROXY must be socks5://..., not http://...
    both routes -> 401
        => network is fine; investigate account / eligibility / session
    all routes fail
        => proxy or upstream is blocked
"""

import argparse
import json
import re
import shutil
import subprocess
import sys

DEFAULT_TARGET = "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist"


def probe(curl, target, timeout, name, extra):
    cmd = [
        curl, "-sS", "-i", "--max-time", str(timeout), "--http1.1",
        "-X", "POST", target,
        "-H", "Content-Type: application/json",
        "-d", "{}",
    ] + extra
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout + 8)
        raw = (p.stdout or "") + (p.stderr or "")
    except subprocess.TimeoutExpired:
        raw = "curl: (28) Operation timed out"
    except OSError as exc:
        raw = f"curl: (0) {exc}"

    codes = re.findall(r"HTTP/1\.[01] (\d{3})", raw)
    curl_err = re.search(r"curl: \((\d+)\)([^\r\n]*)", raw)
    low = raw.lower()
    tls_broken = any(k in low for k in ("handshake", "ssl/tls connection failed", "ssl connect error"))
    eof_like = "eof" in low or "empty reply" in low
    final_code = codes[-1] if codes else None
    reached_google = final_code == "401" and "UNAUTHENTICATED" in raw

    if reached_google:
        state = "OK"
    elif tls_broken or eof_like or curl_err:
        state = "BROKEN"
    else:
        state = "UNKNOWN"

    return {
        "route": name,
        "state": state,
        "final_http": final_code,
        "connect_tunnel": "200 Connection established" in raw,
        "reached_google": reached_google,
        "tls_broken": tls_broken,
        "curl_error": curl_err.group(0).strip() if curl_err else None,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--proxy", default="127.0.0.1:7890")
    ap.add_argument("--target", default=DEFAULT_TARGET)
    ap.add_argument("--timeout", type=int, default=12)
    args = ap.parse_args()

    curl = shutil.which("curl") or shutil.which("curl.exe")
    if not curl:
        print(json.dumps({"error": "curl not found"}, ensure_ascii=False, indent=2))
        return 2

    routes = [
        ("HTTP_CONNECT", ["-x", f"http://{args.proxy}"]),
        ("SOCKS5", ["-x", f"socks5://{args.proxy}"]),
        ("DIRECT", ["--noproxy", "*"]),
    ]
    results = [probe(curl, args.target, args.timeout, n, e) for n, e in routes]
    by_name = {r["route"]: r for r in results}

    if by_name["SOCKS5"]["state"] == "OK" and by_name["HTTP_CONNECT"]["state"] != "OK":
        verdict = "HTTP CONNECT TLS path is broken; set HTTPS_PROXY to socks5://" + args.proxy
    elif by_name["SOCKS5"]["state"] == "OK" and by_name["HTTP_CONNECT"]["state"] == "OK":
        verdict = "Network reaches Google; investigate account/session/eligibility"
    elif all(r["state"] != "OK" for r in results):
        verdict = "Proxy or upstream blocked; check proxy software and node"
    else:
        verdict = "Inconclusive; inspect per-route details"

    print(json.dumps({"target": args.target, "proxy": args.proxy,
                      "routes": results, "verdict": verdict},
                     ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
