#!/usr/bin/env python3
"""Fast adb wireless-debug port finder.

usage: adbfind.py <host> [hint_port ...]
env:   ANDROID_ADB_SERVER_PORT (default 5039), ADB_WAIT (default 180s)

Strategy: try last-known ports first, then threaded full scan of 30000-65535
(short connect timeout, closed ports RST so it is fast).  Each open port is
verified by 'adb connect' + 'adb devices' showing state=device.  Repeats the
scan until success or ADB_WAIT elapses, without long fixed sleeps.
"""
import os, socket, sys, subprocess, threading, time

HOST = sys.argv[1]
HINTS = [int(x) for x in sys.argv[2:] if x.isdigit()]
ADB_PORT = os.environ.get("ANDROID_ADB_SERVER_PORT", "5039")
WAIT = float(os.environ.get("ADB_WAIT", "180"))
LO, HI = 30000, 65535
TIMEOUT = 0.20
THREADS = 600

def tcp_open(port, timeout=TIMEOUT):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        return s.connect_ex((HOST, port)) == 0
    except Exception:
        return False
    finally:
        s.close()

def adb(*args, **kw):
    return subprocess.run(["adb", "-P", ADB_PORT] + list(args),
                          capture_output=True, text=True, timeout=kw.get("timeout", 15))

def adb_ok(port):
    target = f"{HOST}:{port}"
    try:
        adb("connect", target)
        out = adb("devices").stdout
        for line in out.splitlines():
            parts = line.split()
            if len(parts) >= 2 and parts[0] == target and parts[1] == "device":
                return True
    except Exception:
        pass
    return False

def try_ports(ports):
    for p in ports:
        if tcp_open(p, 0.5) and adb_ok(p):
            return p
    return None

def full_scan():
    found, lock = [], threading.Lock()
    ports = list(range(LO, HI + 1))
    per = (len(ports) + THREADS - 1) // THREADS
    def worker(chunk):
        for p in chunk:
            if tcp_open(p):
                with lock:
                    found.append(p)
    ts = [threading.Thread(target=worker, args=(ports[i*per:(i+1)*per],), daemon=True)
          for i in range(THREADS)]
    for t in ts: t.start()
    for t in ts: t.join()
    return sorted(found)

def main():
    t0 = time.time()
    last = "/tmp/adb_last_port"
    hints = list(HINTS)
    if not hints and os.path.exists(last):
        try: hints.append(int(open(last).read().strip()))
        except Exception: pass
    while time.time() - t0 < WAIT:
        p = try_ports(hints)
        if p:
            print(p); open(last, "w").write(str(p)); return 0
        opens = full_scan()
        print(f"[scan {time.time()-t0:.0f}s] open={opens}", file=sys.stderr)
        for p in opens:
            if adb_ok(p):
                print(p); open(last, "w").write(str(p)); return 0
        # 设备可能还没起完：只做很短的重试间隔
        time.sleep(3)
    return 1

if __name__ == "__main__":
    sys.exit(main())
