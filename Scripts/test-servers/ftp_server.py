#!/usr/bin/env python3
"""Test FTP/FTPS server for Nimbo integration tests (pyftpdlib).

  FTP            --port           (default 2121)  plain
  FTPS explicit  --explicit-port  (default 2122)  AUTH TLS required
  FTPS implicit  --implicit-port  (default 2990)  TLS from the first byte

Requires: pip install pyftpdlib pyopenssl. Use --no-mlsd to make MLSD answer 500 (tests the LIST fallback).
"""
import argparse
import os
import sys

from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler, TLS_FTPHandler
from pyftpdlib.servers import FTPServer


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", default=".testenv/root")
    p.add_argument("--cert", default=".testenv/cert.pem")
    p.add_argument("--key", default=".testenv/key.pem")
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=2121)
    p.add_argument("--explicit-port", type=int, default=2122)
    p.add_argument("--implicit-port", type=int, default=2990)
    p.add_argument("--user", default="test")
    p.add_argument("--password", default="test")
    p.add_argument("--no-mlsd", action="store_true")
    a = p.parse_args()

    root = os.path.abspath(a.root)
    os.makedirs(root, exist_ok=True)
    auth = DummyAuthorizer()
    auth.add_user(a.user, a.password, root, perm="elradfmwMT")

    def common(cls):
        cls.authorizer = auth
        cls.passive_ports = range(60000, 60100)
        cls.encoding = "utf8"
        if a.no_mlsd:
            def no_mlsd(self, path=None):
                self.respond("500 MLSD disabled.")
            cls.ftp_MLSD = no_mlsd
        return cls

    class Plain(FTPHandler): pass

    class Explicit(TLS_FTPHandler):
        certfile = a.cert
        keyfile = a.key
        tls_control_required = True
        tls_data_required = True

    class Implicit(TLS_FTPHandler):
        certfile = a.cert
        keyfile = a.key
        tls_control_required = False
        tls_data_required = True

        def handle(self):
            self.secure_connection(self.get_ssl_context())
            super().handle()

    servers = [FTPServer((a.host, a.port), common(Plain))]
    if os.path.exists(a.cert) and os.path.exists(a.key):
        servers.append(FTPServer((a.host, a.explicit_port), common(Explicit)))
        servers.append(FTPServer((a.host, a.implicit_port), common(Implicit)))
    else:
        print("cert/key missing: FTPS servers disabled", file=sys.stderr)
    print("ftp_server ready root=%s ports=%s" % (root, [s.address[1] for s in servers]), flush=True)
    servers[0].serve_forever()  # shared IOLoop serves every server


if __name__ == "__main__":
    main()
