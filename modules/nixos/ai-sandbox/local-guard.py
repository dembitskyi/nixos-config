"""mitmproxy addon: no upstreams on this machine, except `tunnels`."""

import ipaddress
import socket

from mitmproxy import ctx
from mitmproxy.addonmanager import Loader
from mitmproxy.proxy import server_hooks

# 127.0.0.1 and LISTEN in /proc/net/tcp.
LOOPBACK = "0100007F"
LISTEN = "0A"


def _local(ip: str) -> bool:
    family = (
        socket.AF_INET6 if ipaddress.ip_address(ip).version == 6 else socket.AF_INET
    )
    with socket.socket(family, socket.SOCK_DGRAM) as probe:
        try:
            probe.bind((ip, 0))
        except OSError:
            return False
    return True


def _listening(port: int) -> bool:
    # Not by connecting, which would open a tunnel.
    address = f"{LOOPBACK}:{port:04X}"
    with open("/proc/net/tcp") as table:
        next(table)
        return any(
            fields[1] == address and fields[3] == LISTEN
            for fields in (line.split() for line in table)
        )


class LocalGuard:
    def __init__(self) -> None:
        self.tunnels: dict[tuple[str, int], int] = {}

    def load(self, loader: Loader) -> None:
        loader.add_option(
            "tunnels",
            str,
            "",
            "Comma-separated host:port=local_port forwards, used while listening.",
        )

    def configure(self, updated: set[str]) -> None:
        if "tunnels" not in updated:
            return
        self.tunnels = {}
        for entry in filter(None, ctx.options.tunnels.split(",")):
            upstream, _, local = entry.partition("=")
            host, _, port = upstream.rpartition(":")
            self.tunnels[(host.lower(), int(port))] = int(local)

    def server_connect(self, data: server_hooks.ServerConnectionHookData) -> None:
        if data.server.address is None:
            return
        host, port = data.server.address
        forward = self.tunnels.get((host.lower(), port))
        if forward is not None and _listening(forward):
            data.server.address = ("127.0.0.1", forward)
            return
        try:
            infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
        except OSError as e:
            data.server.error = f"cannot resolve {host}: {e}"
            return
        ips = [info[4][0] for info in infos]
        local = [ip for ip in ips if _local(ip)]
        if local:
            ctx.log.warn(f"refused {host}:{port} ({local[0]} is this machine)")
            data.server.error = (
                "the AI sandbox's proxy does not connect to this machine"
            )
            return
        data.server.address = (ips[0], port)


addons = [LocalGuard()]
