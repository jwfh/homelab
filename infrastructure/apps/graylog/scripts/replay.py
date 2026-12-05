#!/usr/bin/env python3
"""Replay archived syslog lines into a Graylog syslog input.

Usage:
    replay.py HOST PORT [--proto tcp|udp] [--rate LINES_PER_SECOND]

Lines are read from stdin, one raw syslog message per line, exactly as the
syslog-ng archive stored them. Example (three days of one firewall, over TCP):

    for d in 2026-12-01 2026-12-02 2026-12-03; do
      kubectl -n prod-graylog exec syslog-archive-0 -- sh -c \\
        "zcat -f /archive/10.174.15.253/$d.log* 2>/dev/null"
    done | ./replay.py 10.174.12.176 31514 --proto tcp --rate 500

Replay only into an empty or rebuilt Graylog. Replaying on top of existing
data creates duplicates. Messages keep their own header timestamps, but
gl2_remote_ip becomes the host running this script.
"""
import argparse
import socket
import sys
import time


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("host", help="Graylog node address (the k8s worker)")
    p.add_argument("port", type=int, help="Node port of the matching syslog input")
    p.add_argument("--proto", choices=["tcp", "udp"], default="tcp")
    p.add_argument("--rate", type=int, default=500, help="Maximum lines per second (default 500)")
    a = p.parse_args()

    if a.rate < 1:
        p.error("--rate must be at least 1")

    if a.proto == "tcp":
        sock = socket.create_connection((a.host, a.port))

        def send(line: bytes) -> None:
            sock.sendall(line + b"\n")
    else:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

        def send(line: bytes) -> None:
            sock.sendto(line, (a.host, a.port))

    sent = 0
    start = time.monotonic()
    for line in sys.stdin.buffer:
        line = line.rstrip(b"\r\n")
        if not line:
            continue
        send(line)
        sent += 1
        if sent % a.rate == 0:
            # Sleep so that the average rate never exceeds --rate.
            delay = sent / a.rate - (time.monotonic() - start)
            if delay > 0:
                time.sleep(delay)

    print(f"sent {sent} lines", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
