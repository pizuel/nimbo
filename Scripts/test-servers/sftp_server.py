#!/usr/bin/env python3
"""SFTP test server for Nimbo integration tests (asyncssh).

Usage: sftp_server.py --root DIR --port 2222 --host-key FILE [--authorized-key FILE.pub]
                      [--user test --password test]
Binds 127.0.0.1, accepts password, keyboard-interactive and (optionally) public-key auth for one user,
serves DIR as the SFTP root, prints READY once listening and runs until SIGTERM/SIGINT.
"""
import argparse
import asyncio
import os
import signal
import subprocess
import sys

import asyncssh


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--port", type=int, default=2222)
    ap.add_argument("--host-key", required=True)
    ap.add_argument("--authorized-key")
    ap.add_argument("--user", default="test")
    ap.add_argument("--password", default="test")
    args = ap.parse_args()

    root = os.path.abspath(args.root)
    os.makedirs(root, exist_ok=True)
    if not os.path.exists(args.host_key):
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", args.host_key], check=True)
    user, password = args.user, args.password

    class Server(asyncssh.SSHServer):
        def connection_made(self, conn):
            print(f"connection from {conn.get_extra_info('peername')}", flush=True)

        def begin_auth(self, username):
            return True

        def password_auth_supported(self):
            return True

        def validate_password(self, username, pw):
            return username == user and pw == password

        def kbdint_auth_supported(self):
            return True

        def get_kbdint_challenge(self, username, lang, submethods):
            return ("", "", "", [("Password: ", False)])

        def validate_kbdint_response(self, username, responses):
            return username == user and len(responses) == 1 and responses[0] == password

    async def run() -> None:
        kwargs = {}
        if args.authorized_key:
            kwargs["authorized_client_keys"] = args.authorized_key
        server = await asyncssh.create_server(
            Server, "127.0.0.1", args.port,
            server_host_keys=[args.host_key],
            sftp_factory=lambda chan: asyncssh.SFTPServer(chan, chroot=root.encode()),
            allow_scp=False, **kwargs)
        print("READY", flush=True)
        stop = asyncio.Event()
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGTERM, signal.SIGINT):
            loop.add_signal_handler(sig, stop.set)
        await stop.wait()
        server.close()
        await server.wait_closed()

    try:
        asyncio.run(run())
    except (OSError, asyncssh.Error) as exc:
        sys.exit(f"sftp_server failed: {exc}")


if __name__ == "__main__":
    main()
