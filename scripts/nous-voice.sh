#!/usr/bin/env bash
# nous-voice — speak to nous instead of typing.
#
# Records from the host microphone, transcribes locally with whisper.cpp
# or through an OpenAI-compatible /audio/transcriptions endpoint, and injects
# the text into the running nous session through the unix socket the voice
# extension opens (context/voice/index.ts in the image).
#
# nous runs as a container. The microphone is on the host. The container
# only receives text.
#
# Usage:
#   nous-voice [--seconds N] [--dry-run]   record, transcribe, inject
#   nous-voice inject --file <transcript>  skip capture and STT; inject the file
#   nous-voice toggle                     toggle /voice in the session (push-to-talk)
#   nous-voice --help
#
# Configuration (environment):
#   NOUS_VOICE_SOCKET   unix socket path the extension listens on
#                       (default: /sandbox/voice/voice.sock — mount a shared
#                       directory and set the same path in the container, e.g.
#                       -v /tmp/nous-voice:/sandbox/voice -e NOUS_VOICE_SOCKET=/sandbox/voice/voice.sock)
#   NOUS_VOICE_MODEL    whisper.cpp GGML model (default: ~/.local/share/nous/ggml-base.en.bin)
#   NOUS_VOICE_STT_URL  OpenAI-compatible transcription endpoint.
#                       When set, whisper-cli is not used.
#   NOUS_VOICE_STT_KEY  Bearer token for the endpoint (optional).
#
# Host requirements: python3 and one of sox (rec), ffmpeg, arecord;
# plus whisper-cli (whisper.cpp) or an endpoint via NOUS_VOICE_STT_URL.

set -euo pipefail

SOCKET="${NOUS_VOICE_SOCKET:-/sandbox/voice/voice.sock}"
MODEL="${NOUS_VOICE_MODEL:-$HOME/.local/share/nous/ggml-base.en.bin}"
SECONDS_LIMIT=""
DRY_RUN=0

usage() {
  sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}

die() {
  echo "nous-voice: error: $*" >&2
  exit 1
}

# ── argument parsing ─────────────────────────────────────────────────────────
MODE=record
FILE=""
ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) usage ;;
    --dry-run) DRY_RUN=1; shift ;;
    --seconds) SECONDS_LIMIT="${2:?--seconds needs a value}"; shift 2 ;;
    --socket) SOCKET="${2:?--socket needs a value}"; shift 2 ;;
    inject) MODE=inject; shift ;;
    toggle) MODE=toggle; shift ;;
    --file) FILE="${2:?--file needs a value}"; shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
[ ${#ARGS[@]} -eq 0 ] || die "unexpected arguments: ${ARGS[*]}"
[ "$MODE" = "inject" ] || [ -z "$FILE" ] || die "--file only works with the inject subcommand"

# ── recording ────────────────────────────────────────────────────────────────
record() {
  local out="$1"
  if command -v rec >/dev/null 2>&1; then
    if [ -n "$SECONDS_LIMIT" ]; then rec -q "$out" trim 0 "$SECONDS_LIMIT"; else rec -q "$out"; fi
  elif command -v ffmpeg >/dev/null 2>&1; then
    if [ -n "$SECONDS_LIMIT" ]; then
      ffmpeg -nostdin -loglevel error -f alsa -i default -t "$SECONDS_LIMIT" -y "$out"
    else
      ffmpeg -nostdin -loglevel error -f alsa -i default -y "$out"
    fi
  elif command -v arecord >/dev/null 2>&1; then
    if [ -n "$SECONDS_LIMIT" ]; then arecord -q -d "$SECONDS_LIMIT" "$out"; else arecord -q "$out"; fi
  else
    die "no recorder found (install sox, ffmpeg, or alsa-utils)"
  fi
}

# ── transcription ────────────────────────────────────────────────────────────
transcribe() {
  local file="$1"
  if [ -n "${NOUS_VOICE_STT_URL:-}" ]; then
    command -v curl >/dev/null 2>&1 || die "curl is required for NOUS_VOICE_STT_URL"
    local auth=()
    [ -n "${NOUS_VOICE_STT_KEY:-}" ] && auth=(-H "Authorization: Bearer ${NOUS_VOICE_STT_KEY}")
    local body
    body=$(curl -sSf "${auth[@]}" -F file=@"$file" -F model=whisper-1 "$NOUS_VOICE_STT_URL") \
      || die "transcription endpoint failed"
    python3 -c 'import json,sys; print(json.loads(sys.stdin.read()).get("text", "").strip())' <<< "$body"
  elif command -v whisper-cli >/dev/null 2>&1; then
    [ -f "$MODEL" ] || die "model not found: $MODEL (set NOUS_VOICE_MODEL)"
    whisper-cli -m "$MODEL" -f "$file" -nt -np 2>/dev/null | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
  else
    die "no transcription available (set NOUS_VOICE_STT_URL or install whisper.cpp)"
  fi
}

# ── injection ────────────────────────────────────────────────────────────────
toggle() {
  # A push-to-talk hotkey runs `nous-voice toggle`. The session extension
  # receives "/voice" and toggles recording.
  inject "/voice"
}

inject() {
  local text="$1"
  command -v python3 >/dev/null 2>&1 || die "python3 is required"
  if [ "$DRY_RUN" = "1" ]; then
    printf '%s\n' "$text"
    return 0
  fi
  [ -S "$SOCKET" ] || die "socket not found: $SOCKET (is nous running with the voice extension? set NOUS_VOICE_SOCKET)"
  python3 - "$SOCKET" "$text" <<'PY'
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(5)
s.connect(sys.argv[1])
s.sendall(sys.argv[2].encode("utf-8"))
s.shutdown(socket.SHUT_WR)
out = s.recv(64).decode("utf-8", "replace").strip()
sys.exit(0 if out in ("ok", "queued", "command") else 1)
PY
}

# ── main ─────────────────────────────────────────────────────────────────────
main() {
  if [ "$MODE" = "toggle" ]; then
    toggle
    return
  fi
  if [ "$MODE" = "inject" ]; then
    [ -n "$FILE" ] || die "inject needs --file <transcript.txt>"
    [ -f "$FILE" ] || die "no such file: $FILE"
    inject "$(cat "$FILE")"
    return
  fi
  command -v python3 >/dev/null 2>&1 || die "python3 is required"
  local tmp
  tmp=$(mktemp /tmp/nous-voice-XXXXXX.wav)
  # Expand $tmp now: the EXIT trap runs after main() returns, when the
  # local is out of scope and set -u would abort the cleanup.
  trap "rm -f '$tmp'" EXIT
  echo "nous-voice: recording… press Ctrl-C to stop" >&2
  record "$tmp" || die "recording failed"
  local text
  text=$(transcribe "$tmp") || die "transcription failed"
  [ -n "$text" ] || die "empty transcript"
  echo "nous-voice: ${#text} chars transcribed${DRY_RUN:+ (dry run)}" >&2
  inject "$text"
}

main
