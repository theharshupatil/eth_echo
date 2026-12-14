#!/usr/bin/env python3
"""PC side of the eth_echo test (plain Python 3, no packages needed).

  python3 pc_monitor.py            # print beacons + let you type lines to echo
  python3 pc_monitor.py --flood 1000   # send 1000 numbered packets, count echoes

Set your Ethernet adapter to a manual IP 192.168.137.50 / 255.255.255.0 first.
"""
import argparse, socket, sys, threading, time

FPGA = ("192.168.137.210", 5005)

ap = argparse.ArgumentParser()
ap.add_argument("--flood", type=int, default=0, help="send N packets and count echoes")
args = ap.parse_args()

# one socket for everything: bound to 5005 so beacons (broadcast to :5005) arrive too
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
s.bind(("", 5005))

if args.flood:
    s.settimeout(0.5)
    ok = lost = bad = 0
    t0 = time.time()
    for i in range(args.flood):
        msg = f"PKT {i:06d} " .encode() + bytes((i + k) & 0xFF for k in range(40))
        s.sendto(msg, FPGA)
        while True:
            try:
                data, src = s.recvfrom(2048)
            except socket.timeout:
                lost += 1
                break
            if data.startswith(b"KC705 #"):      # a beacon, skip it
                continue
            ok += data == msg
            bad += data != msg
            break
    dt = time.time() - t0
    print(f"sent {args.flood}: {ok} echoed OK, {bad} corrupted, {lost} lost "
          f"({dt:.1f} s, {dt / args.flood * 1e3:.2f} ms round trip avg)")
    sys.exit(0 if ok == args.flood else 1)


def rx():
    last = None
    while True:
        data, src = s.recvfrom(2048)
        if data.startswith(b"KC705 #"):
            n = int(data[7:15], 16)
            gap = "" if last is None or n == last + 1 else f"   <-- {n - last - 1} beacon(s) missed"
            last = n
            print(f"\r[beacon] {data.decode().strip()} from {src[0]}{gap}")
        else:
            print(f"\r[echo]   {data!r}")
        print("> ", end="", flush=True)


threading.Thread(target=rx, daemon=True).start()
print("listening on UDP 5005. Type a line + Enter to send it to the FPGA (Ctrl+C quits).")
try:
    while True:
        line = input("> ")
        s.sendto(line.encode(), FPGA)
except (KeyboardInterrupt, EOFError):
    pass
