#!/usr/bin/env python3
"""A login proxy with a certificate of its own, in front of a test server on this Mac:

    login-proxy.py <server port> <certificate> <key> <header> <value> [address:port]

Prints its port. A request without the header is sent to a login page on another host, as Cloudflare Access does; one
with it goes on without it. Only this Mac can reach it, on any free port, unless told otherwise: with 0.0.0.0:8443 a
phone on the same Wi-Fi can too. live-server.sh runs its tests through it, and it is there for trying things by hand,
never for a real server. A certificate to try it with:

    openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=jellyfin.lan" -keyout key -out certificate
"""
import re, socket, socketserver, ssl, sys, threading

server, certificate, key, name, value = int(sys.argv[1]), *sys.argv[2:6]
address, port = (sys.argv[6] if len(sys.argv) > 6 else "127.0.0.1:0").split(":")


class Proxy(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            player = tls.wrap_socket(self.request, server_side=True)
        except OSError:  # The certificate wasn't trusted.
            return
        head = b""
        while b"\r\n\r\n" not in head:
            piece = player.recv(65536)
            if not piece:
                return
            head += piece
        lines, rest = head.split(b"\r\n\r\n", 1)
        lines = lines.split(b"\r\n")
        wanted = f"{name}: {value}".lower().encode()
        if wanted not in [line.lower() for line in lines]:
            player.sendall(b"HTTP/1.1 302 Found\r\nLocation: https://login.example/\r\n"
                           b"Content-Length: 0\r\nConnection: close\r\n\r\n")
            return player.close()
        # One request a connection, so each is checked; a socket keeps its own.
        socketed = any(re.match(rb"upgrade:", line, re.I) for line in lines)
        kept = [line for line in lines if line.lower() != wanted]
        if not socketed:
            kept = [line for line in kept if not re.match(rb"connection:", line, re.I)]
        onward = socket.create_connection(("127.0.0.1", server))
        onward.sendall(b"\r\n".join(kept + ([] if socketed else [b"Connection: close"])) + b"\r\n\r\n" + rest)
        threading.Thread(target=self.pump, args=(player, onward), daemon=True).start()
        self.pump(onward, player)

    def pump(self, source, target):
        try:
            while piece := source.recv(65536):
                target.sendall(piece)
        except OSError:
            pass
        for end in (source, target):
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = daemon_threads = True


tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(certificate, key)
with Server((address, int(port)), Proxy) as proxy:
    print(proxy.server_address[1], flush=True)
    proxy.serve_forever()
