#!/usr/bin/env bash
# Tests for scripts/nous-voice.sh. No microphone required: the recorder and
# the STT endpoint are mocked. Run with: bash tests/voice-script.test.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/nous-voice.sh"
WORK=$(mktemp -d /tmp/nous-voice-test-XXXXXX)
trap 'rm -rf "$WORK"; kill ${STT_PID:-} 2>/dev/null || true' EXIT
pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1" >&2; }

# ── 1. inject subcommand: send a file through the socket ────────────────────
SOCK="$WORK/mock.sock"
OUTF="$WORK/received.bin"
printf 'review this diff please\n' > "$WORK/transcript.txt"
python3 - "$SOCK" "$OUTF" <<'PY' &
import socket, sys, os
sock_path, out_path = sys.argv[1], sys.argv[2]
try:
    os.unlink(sock_path)
except FileNotFoundError:
    pass
srv = socket.socket(socket.AF_UNIX)
srv.bind(sock_path)
srv.listen(1)
srv.settimeout(10)
conn, _ = srv.accept()
data = b""
while True:
    chunk = conn.recv(65536)
    if not chunk:
        break
    data += chunk
conn.sendall(b"ok\n")
conn.close()
srv.close()
with open(out_path, "wb") as f:
    f.write(data)
PY
MOCK_PID=$!
for _ in $(seq 1 50); do [ -S "$SOCK" ] && break; sleep 0.1; done

if bash "$SCRIPT" inject --file "$WORK/transcript.txt" --socket "$SOCK"; then
  wait "$MOCK_PID"
  if [ "$(cat "$OUTF")" = "review this diff please" ]; then
    ok "inject subcommand delivers the transcript through the socket"
  else
    bad "inject subcommand: mock received: $(cat "$OUTF")"
  fi
else
  bad "inject subcommand exited nonzero"
fi

# ── 2. missing socket must fail with a clear error ──────────────────────────
if bash "$SCRIPT" inject --file "$WORK/transcript.txt" --socket "$WORK/does-not-exist.sock" 2>/tmp/nous-voice-err.log; then
  bad "inject against a missing socket unexpectedly succeeded"
else
  grep -qi "socket" /tmp/nous-voice-err.log && ok "inject against a missing socket fails with a clear error" || bad "inject error message did not mention the socket"
fi

# ── 3. record → STT → --dry-run prints the transcript ───────────────────────
FAKEBIN="$WORK/bin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/rec" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in *.wav) printf 'fake wav bytes' > "$a" ;; esac; done
EOF
chmod +x "$FAKEBIN/rec"

PORTFILE="$WORK/stt-port"
python3 - "$PORTFILE" <<'PY' &
import http.server, json, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        self.rfile.read(length)
        body = json.dumps({"text": "hello from stt"}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1], "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
PY
STT_PID=$!
for _ in $(seq 1 50); do [ -s "$PORTFILE" ] && break; sleep 0.1; done
PORT=$(cat "$PORTFILE")

out=$(NOUS_VOICE_STT_URL="http://127.0.0.1:${PORT}/audio/transcriptions" \
      PATH="$FAKEBIN:$PATH" \
      bash "$SCRIPT" --dry-run)
kill "$STT_PID" 2>/dev/null || true
wait "$STT_PID" 2>/dev/null || true
unset STT_PID

if [ "$out" = "hello from stt" ]; then
  ok "record + STT + dry-run prints the transcript"
else
  bad "record + STT + dry-run printed: $out"
fi

# ── 4. toggle subcommand sends /voice through the socket ────────────────────
SOCK2="$WORK/toggle.sock"
OUTF2="$WORK/received-toggle.bin"
python3 - "$SOCK2" "$OUTF2" <<'PY' &
import socket, sys, os
sock_path, out_path = sys.argv[1], sys.argv[2]
try:
    os.unlink(sock_path)
except FileNotFoundError:
    pass
srv = socket.socket(socket.AF_UNIX)
srv.bind(sock_path)
srv.listen(1)
srv.settimeout(10)
conn, _ = srv.accept()
data = b""
while True:
    chunk = conn.recv(65536)
    if not chunk:
        break
    data += chunk
conn.sendall(b"command\n")
conn.close()
srv.close()
with open(out_path, "wb") as f:
    f.write(data)
PY
MOCK2_PID=$!
for _ in $(seq 1 50); do [ -S "$SOCK2" ] && break; sleep 0.1; done

if bash "$SCRIPT" toggle --socket "$SOCK2"; then
  wait "$MOCK2_PID"
  if [ "$(cat "$OUTF2")" = "/voice" ]; then
    ok "toggle sends /voice through the socket"
  else
    bad "toggle sent: $(cat "$OUTF2")"
  fi
else
  bad "toggle exited nonzero"
fi

echo "nous-voice script tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
