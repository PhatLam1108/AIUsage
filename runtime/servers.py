#!/usr/bin/env python3
"""Website and server checks for the Cast "Web and servers" screen.

Reads the list to watch from ~/Library/Application Support/AIUsage/servers.json:

    {
      "sites":   [{"url": "https://example.com", "server": "web1"}],
      "servers": [{"id": "web1", "label": ".12", "group": "prod", "ssh": "web1-alias"}]
    }

and writes ~/.ai_usage_servers.json, which the app sends to the Cast display with the usage numbers.
Each site gets a response time, its status code and the days left on its TLS certificate; each
server gets CPU, memory and disk use read over SSH (key login only, BatchMode, read-only commands).
A server without "ssh" is listed without numbers. Response times of the last 24 hours are kept in
~/.ai_usage_servers_hist.json for the small chart. No config file means nothing to do.
"""
import json
import os
import socket
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from urllib.parse import urlparse

HOME = os.path.expanduser("~")
CONFIG = os.path.join(HOME, "Library/Application Support/AIUsage/servers.json")
CACHE = os.path.join(HOME, ".ai_usage_servers.json")
HIST = os.path.join(HOME, ".ai_usage_servers_hist.json")
DAY_MS = 24 * 3600 * 1000

# Two /proc/stat samples a second apart for CPU, then memory, root disk and uptime.
REMOTE = ('a=$(head -1 /proc/stat); sleep 1; b=$(head -1 /proc/stat); echo "$a"; echo "$b"; '
          'grep -E "^(MemTotal|MemAvailable):" /proc/meminfo; df -P / | tail -1; cut -d" " -f1 /proc/uptime')


def now_ms():
    return int(time.time() * 1000)


def load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return default


def save(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, separators=(",", ":"))
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def cert_days(host):
    try:
        ctx = ssl.create_default_context()
        with socket.create_connection((host, 443), timeout=8) as sock:
            with ctx.wrap_socket(sock, server_hostname=host) as tls:
                end = tls.getpeercert().get("notAfter")
        if not end:
            return None
        exp = datetime.strptime(end, "%b %d %H:%M:%S %Y %Z").replace(tzinfo=timezone.utc)
        return int((exp - datetime.now(timezone.utc)).total_seconds() // 86400)
    except Exception:
        return None


def rtt(host, port, tries=3):
    best = None
    for i in range(tries):
        if i:
            time.sleep(0.3)
        start = time.monotonic()
        try:
            with socket.create_connection((host, port), timeout=5):
                ms = (time.monotonic() - start) * 1000
            best = ms if best is None else min(best, ms)
        except OSError:
            pass
    # A short burst of congestion on the home line can slow all three tries at once (one site
    # read 187 ms while the others on the same server read 23): measure a slow result again a
    # little later and keep the better one.
    if best is not None and best >= 100:
        time.sleep(2)
        for _ in range(3):
            time.sleep(0.3)
            start = time.monotonic()
            try:
                with socket.create_connection((host, port), timeout=5):
                    best = min(best, (time.monotonic() - start) * 1000)
            except OSError:
                pass
    return None if best is None else max(1, round(best))


def check_site(site):
    url = site.get("url", "")
    host = urlparse(url).hostname or ""
    out = {"name": site.get("name") or host, "server": site.get("server", ""), "up": False, "ms": None, "code": None}
    req = urllib.request.Request(url, headers={"User-Agent": "AIUsage-monitor/1.0"})
    start = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            r.read(1024)
            out["code"] = r.status
    except urllib.error.HTTPError as e:
        out["code"] = e.code
    except Exception:
        pass
    if out["code"] is not None:
        # "load": the whole page request (DNS, TLS, server work), used to flag a slow site.
        out["load"] = int((time.monotonic() - start) * 1000)
        out["up"] = out["code"] < 500
        # "ms": one network round trip, like ping. A TCP connect is a single round trip, and ICMP
        # is often blocked; the best of three keeps one late packet from showing as the latency.
        out["ms"] = rtt(host, 443 if url.startswith("https") else 80)
    out["ssl"] = cert_days(host) if url.startswith("https") else None
    if out["ssl"] is None and url.startswith("https"):
        out["ssl"] = cert_days(host)  # one dropped handshake should not read as "no certificate"
    return out


def check_server(srv):
    out = {"id": srv.get("id", ""), "label": srv.get("label", srv.get("id", "")),
           "group": srv.get("group", "prod"), "up": False}
    alias = srv.get("ssh")
    if not alias:
        out["nossh"] = True
        return out
    try:
        cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=5", alias, REMOTE]
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=25)
        # A lossy route can drop one connection ("Connection reset", a timeout) while the server is
        # fine: try once more before calling it down. A refused key is not retried.
        if r.returncode != 0 and "Permission denied" not in r.stderr:
            time.sleep(3)
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=25)
        lines = r.stdout.strip().splitlines()
        if r.returncode != 0 or len(lines) < 6:
            out["error"] = (r.stderr.strip().splitlines() or ["no reply"])[-1][:120]
            # The server answered but did not take the key: not an outage, just no numbers.
            if "Permission denied" in r.stderr:
                out["nossh"] = True
            return out
        a = [int(x) for x in lines[0].split()[1:]]
        b = [int(x) for x in lines[1].split()[1:]]
        idle = (b[3] + b[4]) - (a[3] + a[4])
        total = sum(b) - sum(a)
        mem = {l.split(":")[0]: int(l.split()[1]) for l in lines[2:4]}
        disk = lines[4].split()[4].rstrip("%")
        out.update({
            "up": True,
            "cpu": round(100 * (total - idle) / total) if total > 0 else 0,
            "ram": round(100 * (1 - mem["MemAvailable"] / mem["MemTotal"])),
            "disk": int(disk),
            "days": int(float(lines[5]) // 86400),
            "hours": int(float(lines[5]) // 3600),
        })
    except Exception as e:
        out["error"] = str(e)[:120]
    return out


def history(sites, t):
    """Adds this run's response times and returns, per site, 24 hourly averages (None = no answer)."""
    hist = load(HIST, {})
    keep = {}
    for s in sites:
        pts = [p for p in hist.get(s["name"], []) if t - p[0] < DAY_MS]
        pts.append([t, s["ms"] if s["up"] else None])
        keep[s["name"]] = pts
        buckets = [[] for _ in range(24)]          # oldest hour first, the last one ends now
        for p in pts:
            if p[1] is not None:
                buckets[23 - min(23, int((t - p[0]) // 3600000))].append(p[1])
        s["hist"] = [round(sum(v) / len(v)) if v else None for v in buckets]
    save(HIST, keep)


def main():
    cfg = load(CONFIG, None)
    if not cfg:
        return 0
    sites, servers = cfg.get("sites", []), cfg.get("servers", [])
    with ThreadPoolExecutor(max_workers=16) as pool:
        site_res = list(pool.map(check_site, sites))
        srv_res = list(pool.map(check_server, servers))
    t = now_ms()
    history(site_res, t)
    prev = {s.get("id"): s for s in load(CACHE, {}).get("servers", [])}
    for s in srv_res:
        # When a server stops answering, keep when it was last seen.
        s["seen"] = t if s["up"] else prev.get(s["id"], {}).get("seen")
    save(CACHE, {"updated": t, "sites": site_res, "servers": srv_res})
    return 0


if __name__ == "__main__":
    sys.exit(main())
