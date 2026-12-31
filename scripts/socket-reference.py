#!/usr/bin/env python3
"""Compare a pair of effective .socket files with Linux bind(2) results."""

import errno
import json
from pathlib import Path
import socket
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
CLI = ROOT / "_build/native/debug/build/cmd/main/main.exe"
TCP = socket.SOCK_STREAM
UDP = socket.SOCK_DGRAM
SEQ = socket.SOCK_SEQPACKET


def directive(kind, address, flags=""):
    keys = {TCP: "ListenStream", UDP: "ListenDatagram", SEQ: "ListenSequentialPacket"}
    return f"[Socket]\n{keys[kind]}={address}\n{flags}"


def check(left, right, observed):
    with tempfile.TemporaryDirectory() as tmp:
        for name, unit in [("left", left), ("right", right)]:
            (Path(tmp) / f"{name}.socket").write_text(unit, encoding="utf-8")
            (Path(tmp) / f"{name}.service").write_text(
                "[Service]\nExecStart=/bin/true\nUser=worker\n"
                "NoNewPrivileges=yes\nCapabilityBoundingSet=\n", encoding="utf-8"
            )
        output = subprocess.check_output([CLI, "audit", "--format", "json", tmp])
    findings = json.loads(output)["findings"]
    expected = [] if observed is None else [("socket-listen-conflict", observed)]
    actual = [(f["rule_id"], f["level"]) for f in findings]
    if actual != expected:
        raise AssertionError((left, right, observed, findings))


def occupied(sock, address):
    try:
        sock.bind(address)
    except OSError as exc:
        if exc.errno != errno.EADDRINUSE:
            raise
        return True
    return False


def internet(first, second, kind=TCP, other=TCP, v6only=False, reuse=(False, False)):
    def family(host):
        return socket.AF_INET6 if ":" in host else socket.AF_INET

    def config(host, port, protocol, shared):
        addr = f"[{host}]:{port}" if ":" in host else f"{host}:{port}"
        policy = "ipv6-only" if v6only else "both"
        return directive(protocol, addr, f"BindIPv6Only={policy}\nReusePort={int(shared)}\n")

    with socket.socket(family(first), kind) as a, socket.socket(family(second), other) as b:
        for sock, shared in zip((a, b), reuse):
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, int(shared))
            if sock.family == socket.AF_INET6:
                sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, int(v6only))
        # Only a loopback socket ever enters listen(). The kernel chooses the port.
        a.bind((first, 0))
        if kind == TCP:
            a.listen(1)
        port = a.getsockname()[1]
        conflict = occupied(b, (second, port))
        level = "error" if conflict else None
        if kind == other == UDP:
            # Identical UDP endpoints with SO_REUSEADDR admit both binds.
            # The checker flags ambiguous delivery, not an occupied port.
            if conflict or a.getsockname() != b.getsockname():
                raise AssertionError("expected shared UDP endpoint")
            level = "warning"
    check(config(first, port, kind, reuse[0]), config(second, port, other, reuse[1]), level)


def unix(kind, other, path=None):
    with socket.socket(socket.AF_UNIX, kind) as a, socket.socket(socket.AF_UNIX, other) as b:
        a.bind(path or "")
        name = a.getsockname()
        conflict = occupied(b, name)
    address = path or "@" + name[1:].decode("ascii")
    check(directive(kind, address), directive(other, address), "error" if conflict else None)


def main():
    for shared in [(False, False), (True, False), (False, True), (True, True)]:
        internet("127.0.0.1", "127.0.0.1", reuse=shared)
    internet("127.0.0.1", "127.0.0.2")
    internet("127.0.0.1", "0.0.0.0")
    internet("127.0.0.1", "127.0.0.1", TCP, UDP)
    internet("127.0.0.1", "127.0.0.1", UDP, UDP)
    internet("::1", "::")
    internet("127.0.0.1", "::1")
    internet("127.0.0.1", "::ffff:127.0.0.1")
    internet("127.0.0.1", "::", v6only=True)
    internet("127.0.0.1", "::", v6only=False)
    print("13 Internet socket pairs matched Linux bind and sharing behavior")
    for kind in [TCP, UDP, SEQ]:
        for other in [TCP, UDP, SEQ]:
            unix(kind, other)
            with tempfile.TemporaryDirectory() as tmp:
                unix(kind, other, f"{tmp}/endpoint")
    print("18 Unix socket pairs matched across abstract and pathname namespaces")


if __name__ == "__main__":
    main()
