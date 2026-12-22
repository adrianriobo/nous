#!/usr/bin/env bash
# deploy/run.sh — Start the shared STT service for nous voice input (Path C).
#
# One command does the full setup:
#   1. Create the podman network (default: nous) if it does not exist.
#   2. Pull and start the STT pod (speaches) with a persistent model volume.
#      HF_HOME=/models is set so the Hugging Face cache lands in the volume,
#      regardless of the image's default cache path. The model is then shared
#      and persisted across restarts.
#   3. Wait for the API, then ask speaches to download the model.
#      If speaches is configured to download on first use instead, the first
#      request fills the same volume, so the download still happens once and
#      is shared. A failed pre-download is not fatal.
#      Set NOUS_STT_PRELOAD=0 to skip step 3.
#   4. Print the `podman run` line to use for nous. Add your own flags to it.
#
# Usage:
#   ./deploy/run.sh start    # create network, start pod, preload model (default)
#   ./deploy/run.sh stop     # stop and remove the pod (the model volume stays)
#   ./deploy/run.sh status   # show pod state and the model volume
#   ./deploy/run.sh nous     # print the `podman run` line for nous again
#
# Configuration (environment variables):
#   NOUS_STT_IMAGE     STT image. Default: ghcr.io/speaches-ai/speaches:latest
#   NOUS_STT_MODEL     Model ID. Default: Systran/faster-whisper-base.en
#   NOUS_STT_MODELS    Model volume name. Default: nous-stt-models
#   NOUS_STT_NETWORK   Podman network. Default: nous
#   NOUS_STT_NAME      Pod name. Default: nous-stt
#   NOUS_STT_PORT      Host port on 127.0.0.1. Default: 8000
#   NOUS_STT_PRELOAD   1 = ask speaches to download the model (default).
#                      0 = skip the pre-download.
#   HF_TOKEN           Hugging Face token. Only needed for gated or private
#                      models. Public models (the default) do not need one.
#                      Passed through to the STT pod when set. Not logged.
#   NOUS_IMAGE         nous image for the printed command.
#                      Default: ghcr.io/adrianriobo/nous:latest
set -euo pipefail

IMAGE="${NOUS_STT_IMAGE:-ghcr.io/speaches-ai/speaches:latest}"
MODEL="${NOUS_STT_MODEL:-Systran/faster-whisper-base.en}"
MODELS="${NOUS_STT_MODELS:-nous-stt-models}"
NETWORK="${NOUS_STT_NETWORK:-nous}"
NAME="${NOUS_STT_NAME:-nous-stt}"
PORT="${NOUS_STT_PORT:-8000}"
PRELOAD="${NOUS_STT_PRELOAD:-1}"
HF_TOKEN="${HF_TOKEN:-}"
NOUS_IMAGE="${NOUS_IMAGE:-ghcr.io/adrianriobo/nous:latest}"

log() { printf 'run.sh: %s\n' "$*"; }

nous_cmd() {
  cat <<EOF
podman run --rm -it \\
  --network ${NETWORK} \\
  --userns=keep-id \\
  -v /run/user/\$(id -u)/pipewire-0:/run/pipewire/pipewire-0 \\
  -e PULSE_SERVER=unix:/run/pipewire/pipewire-0 \\
  -e NOUS_VOICE_STT_URL=http://${NAME}:${PORT}/v1/audio/transcriptions \\
  -e NOUS_VOICE_STT_MODEL=${MODEL} \\
  --env ENMAAS_BASE_URL --env ENMAAS_API_KEY \\
  ${NOUS_IMAGE}
EOF
}

case "${1:-start}" in
  start)
    if ! podman network exists "${NETWORK}"; then
      log "creating podman network ${NETWORK}"
      podman network create "${NETWORK}" >/dev/null
    fi

    if podman container exists "${NAME}"; then
      log "container ${NAME} exists; starting it as-is"
      log "warning: an existing container keeps its old configuration."
      log "run '$0 stop' and then '$0 start' to apply the current settings"
      podman start "${NAME}" >/dev/null
    else
      log "starting ${NAME} from ${IMAGE}"
      # Pass the token by name only. The value never appears on the
      # command line or in `ps`. It may still be visible in
      # `podman inspect`; use a podman secret for high-security hosts.
      hf_args=()
      if [ -n "${HF_TOKEN}" ]; then
        hf_args=(-e HF_TOKEN)
      fi
      podman run -d \
        --name "${NAME}" \
        --network "${NETWORK}" \
        -p "127.0.0.1:${PORT}:8000" \
        -v "${MODELS}:/models" \
        -e HF_HOME=/models \
        ${hf_args[@]+"${hf_args[@]}"} \
        --restart unless-stopped \
        "${IMAGE}" \
        --host 0.0.0.0 --port 8000 >/dev/null
    fi

    log "waiting for the STT API on 127.0.0.1:${PORT}"
    for _ in $(seq 1 60); do
      code="$(curl -s --max-time 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/v1/models" || true)"
      if [ "${code}" != "000" ]; then
        break
      fi
      sleep 2
    done
    if [ "${code}" = "000" ]; then
      log "the STT API did not answer in time. Check: podman logs ${NAME}"
      exit 1
    fi

    if [ "${PRELOAD}" = "1" ]; then
      log "preloading model ${MODEL} (this can take a while on first run)"
      if curl -sf --max-time 600 -X POST "http://127.0.0.1:${PORT}/v1/models/${MODEL}" >/dev/null; then
        log "model ready"
      else
        log "pre-download failed. Speaches downloads the model on the first"
        log "transcription request, so you can continue anyway."
      fi
    fi

    cat <<EOF

STT service is up as ${NAME} on the ${NETWORK} network.
Model volume: ${MODELS}

Run nous with:

$(nous_cmd)

Add your own flags (mounts, env, hooks) to that command as usual.
The only voice-specific settings are the network, NOUS_VOICE_STT_URL,
and NOUS_VOICE_STT_MODEL.

EOF
    ;;
  stop)
    log "stopping and removing ${NAME} (model volume ${MODELS} stays)"
    podman rm -f "${NAME}" >/dev/null 2>&1 || true
    ;;
  status)
    podman ps -a --filter "name=${NAME}" --format '{{.Names}}\t{{.Status}}\t{{.Image}}'
    podman volume inspect "${MODELS}" --format 'volume {{.Name}} -> {{.Mountpoint}}' 2>/dev/null || true
    ;;
  nous)
    nous_cmd
    ;;
  *)
    echo "usage: $0 {start|stop|status|nous}" >&2
    exit 2
    ;;
esac
