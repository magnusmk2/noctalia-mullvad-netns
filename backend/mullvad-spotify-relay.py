#!/usr/bin/python3
"""Forward Spotify OAuth loopback callbacks across the Mullvad veth only."""
import argparse
import select
import socket
import socketserver
import threading

PORTS = (4381, 4382, 4383)


def relay_pair(left, right):
    def pump(source, destination):
        try:
            while True:
                ready, _, _ = select.select([source], [], [])
                if source not in ready:
                    continue
                data = source.recv(65536)
                if not data:
                    break
                destination.sendall(data)
        except (OSError, ValueError):
            pass
        finally:
            try:
                destination.shutdown(socket.SHUT_WR)
            except OSError:
                pass

    a = threading.Thread(target=pump, args=(left, right), daemon=True)
    b = threading.Thread(target=pump, args=(right, left), daemon=True)
    a.start()
    b.start()
    a.join()
    b.join()


class ThreadedServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def make_handler(target_host, port):
    class Handler(socketserver.BaseRequestHandler):
        def handle(self):
            try:
                with socket.create_connection((target_host, port), timeout=5) as upstream:
                    upstream.settimeout(None)
                    relay_pair(self.request, upstream)
            except OSError:
                return
    return Handler


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bind", required=True)
    parser.add_argument("--target", required=True)
    args = parser.parse_args()
    servers = []
    threads = []
    for port in PORTS:
        server = ThreadedServer((args.bind, port), make_handler(args.target, port))
        servers.append(server)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        threads.append(thread)
    try:
        for thread in threads:
            thread.join()
    finally:
        for server in servers:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    main()
