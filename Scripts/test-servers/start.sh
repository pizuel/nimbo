#!/usr/bin/env bash
# Starts the local integration test servers in the background (pidfiles in .testenv/pids/).
#
# Servers (user test / password test, root .testenv/root):
#   FTP            127.0.0.1:2121   plain
#   FTPS explicit  127.0.0.1:2122   TLS required (AUTH TLS), self-signed cert
#   FTPS implicit  127.0.0.1:2990   TLS on connect
#   SFTP           127.0.0.1:2222   password test/test, or key .testenv/keys/test_ed25519
#
# ARGUMENT CONTRACT for the Python servers (written by W1 / W2, invoked with the venv python):
#   .testenv/venv/bin/python Scripts/test-servers/ftp_server.py \
#       --root .testenv/root --cert .testenv/cert.pem --key .testenv/key.pem \
#       --port 2121 --explicit-port 2122 --implicit-port 2990 [--user test --password test]
#     -> ONE process serving all three FTP listeners (plain on --port, explicit FTPS on --explicit-port,
#        implicit FTPS on --implicit-port). Passive port range is the server's choice (e.g. 60000-60100).
#   .testenv/venv/bin/python Scripts/test-servers/sftp_server.py \
#       --root .testenv/root --port 2222 --host-key .testenv/keys/ssh_host_ed25519 \
#       --authorized-key .testenv/keys/test_ed25519.pub [--user test --password test]
#     -> the host key file is created by this script (ssh-keygen ed25519, no passphrase).
#   Both: bind 127.0.0.1, print one "READY" line on stdout once listening, run until SIGTERM,
#   log to stdout/stderr (this script redirects to .testenv/logs/<name>.log).
#   Paths are passed as absolute paths. Missing optional flags must be ignored by the server, so the
#   server may omit support for any it does not need only if it still accepts the flag.
#
# Fixture tree (.testenv/root): ñandú/, "archivo con espacios.txt", big_50MB.bin, hello.txt.
# Usage: Scripts/test-servers/start.sh   (idempotent)    Stop with Scripts/test-servers/stop.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HERE="$ROOT/Scripts/test-servers"
ENV="$ROOT/.testenv"
PIDS="$ENV/pids"; LOGS="$ENV/logs"; KEYS="$ENV/keys"; FIX="$ENV/root"
VENV="$ENV/venv"
PY="$VENV/bin/python"

mkdir -p "$PIDS" "$LOGS" "$KEYS" "$FIX"

# --- python venv -------------------------------------------------------------------------------------------
if [[ ! -x "$PY" ]]; then
    echo "==> creating venv in .testenv/venv"
    python3 -m venv "$VENV"
fi
if ! "$PY" -c "import pyftpdlib, OpenSSL, asyncssh" 2>/dev/null; then
    echo "==> installing pyftpdlib pyopenssl asyncssh"
    "$PY" -m pip install --quiet --disable-pip-version-check pyftpdlib pyopenssl asyncssh
fi

# --- self-signed certificate (FTPS) ------------------------------------------------------------------------
if [[ ! -f "$ENV/cert.pem" || ! -f "$ENV/key.pem" ]]; then
    echo "==> generating self-signed certificate"
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=localhost" \
        -keyout "$ENV/key.pem" -out "$ENV/cert.pem" >/dev/null 2>&1
    chmod 600 "$ENV/key.pem"
fi

# --- ssh keys (SFTP): host key + client test key -----------------------------------------------------------
[[ -f "$KEYS/ssh_host_ed25519" ]] || ssh-keygen -q -t ed25519 -N "" -C "nimbo-test-host" -f "$KEYS/ssh_host_ed25519"
[[ -f "$KEYS/test_ed25519" ]] || ssh-keygen -q -t ed25519 -N "" -C "nimbo-test-client" -f "$KEYS/test_ed25519"

# --- fixtures ---------------------------------------------------------------------------------------------
mkdir -p "$FIX/ñandú"
[[ -f "$FIX/hello.txt" ]] || printf 'hola nimbo\n' > "$FIX/hello.txt"
[[ -f "$FIX/archivo con espacios.txt" ]] || printf 'nombre con espacios\n' > "$FIX/archivo con espacios.txt"
[[ -f "$FIX/ñandú/canción.txt" ]] || printf 'ñandú\n' > "$FIX/ñandú/canción.txt"
if [[ ! -f "$FIX/big_50MB.bin" || $(stat -f %z "$FIX/big_50MB.bin") -ne 52428800 ]]; then
    dd if=/dev/urandom of="$FIX/big_50MB.bin" bs=1048576 count=50 2>/dev/null
fi

# --- launch -----------------------------------------------------------------------------------------------
running() { [[ -f "$PIDS/$1.pid" ]] && kill -0 "$(cat "$PIDS/$1.pid")" 2>/dev/null; }

launch() {   # name script port args...
    local name="$1" script="$2" port="$3"; shift 3
    if running "$name"; then echo "==> $name already running (pid $(cat "$PIDS/$name.pid"))"; return 0; fi
    if [[ ! -f "$HERE/$script" ]]; then
        echo "!! $script not found in Scripts/test-servers/ (written by the FTP/SFTP workstream). Skipping $name." >&2
        return 1
    fi
    : > "$LOGS/$name.log"
    nohup "$PY" "$HERE/$script" "$@" >> "$LOGS/$name.log" 2>&1 &
    echo $! > "$PIDS/$name.pid"
    for _ in $(seq 1 100); do
        if ! running "$name"; then
            echo "!! $name exited early; see .testenv/logs/$name.log" >&2; tail -5 "$LOGS/$name.log" >&2; return 1
        fi
        if nc -z 127.0.0.1 "$port" 2>/dev/null; then echo "==> $name up on 127.0.0.1:$port (pid $(cat "$PIDS/$name.pid"))"; return 0; fi
        sleep 0.2
    done
    echo "!! $name did not open port $port within 20 s; see .testenv/logs/$name.log" >&2
    return 1
}

rc=0
launch ftp ftp_server.py 2121 \
    --root "$FIX" --cert "$ENV/cert.pem" --key "$ENV/key.pem" \
    --port 2121 --explicit-port 2122 --implicit-port 2990 --user test --password test || rc=1
launch sftp sftp_server.py 2222 \
    --root "$FIX" --port 2222 --host-key "$KEYS/ssh_host_ed25519" \
    --authorized-key "$KEYS/test_ed25519.pub" --user test --password test || rc=1

if [[ $rc -eq 0 ]]; then
    echo "All test servers running. Client key: .testenv/keys/test_ed25519"
else
    echo "Some servers did not start (see messages above)." >&2
fi
exit $rc
