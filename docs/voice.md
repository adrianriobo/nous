# Voice input

Talk to nous instead of typing. Three paths exist. All end in the same place: the transcribed text is submitted as a user message, exactly as if you had typed it.

| Path | Where capture happens | Use when |
|---|---|---|
| A — `/voice` inside nous | Inside the container, through the host audio socket | Linux host with PipeWire or PulseAudio, and the image contains the voice tooling |
| B — `scripts/nous-voice.sh` | On the host | Any host, including OpenShell sandboxes and CI |
| C — shared STT service | Any server that speaks `/v1/audio/transcriptions` | Larger models, GPU, a team sharing one endpoint, or no local model at all |

![nous voice input pipeline](../assets/diagrams/voice-pipeline.svg)

## Path A — `/voice` inside the session

### Requirements

- Linux host running PipeWire or PulseAudio.
- The `nous:latest` image with the voice tooling (audio utilities and `whisper-cli`).
- The host audio socket mounted into the container, with a matching uid.
- A transcription backend: `whisper-cli` plus a model, or an OpenAI-compatible `/audio/transcriptions` endpoint.

### Run it

With a model mounted (fully local):

```bash
mkdir -p /tmp/nous-models && cd /tmp/nous-models
curl -L -O https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin

podman run --rm -it \
  --userns=keep-id \
  -v /run/user/$(id -u)/pipewire-0:/run/pipewire/pipewire-0 \
  -e PULSE_SERVER=unix:/run/pipewire/pipewire-0 \
  -v /tmp/nous-models:/models:ro \
  -e NOUS_VOICE_MODEL=/models/ggml-base.en.bin \
  --env ENMAAS_BASE_URL --env ENMAAS_API_KEY \
  ghcr.io/adrianriobo/nous:latest
```

If your host runs PulseAudio instead of PipeWire, mount `pulse/native` instead:
`-v /run/user/$(id -u)/pulse/native:/run/pulse/native -e PULSE_SERVER=unix:/run/pulse/native`.

With a transcription endpoint instead of a local model (no model download):

```bash
podman run --rm -it \
  --userns=keep-id \
  -v /run/user/$(id -u)/pipewire-0:/run/pipewire/pipewire-0 \
  -e PULSE_SERVER=unix:/run/pipewire/pipewire-0 \
  -e NOUS_VOICE_STT_URL=https://your-endpoint/v1/audio/transcriptions \
  -e NOUS_VOICE_STT_KEY=... \
  --env ENMAAS_BASE_URL --env ENMAAS_API_KEY \
  ghcr.io/adrianriobo/nous:latest
```

On SELinux-enforcing hosts, the audio socket cannot be relabeled. Add `--security-opt label=disable`, the same trade-off as passing `/dev/snd`.

### Use it

1. Type `/voice` and press Enter. Recording starts.
2. Speak.
3. Type `/voice` again and press Enter. Recording stops, the wav is transcribed, and the text appears as your next user message.

`/voice-status` shows whether recording is active and whether the socket path on the host side is listening.

## Path B — host helper, no audio in the container

Works everywhere, including OpenShell and CI, because capture never enters the container.

```bash
mkdir -p /tmp/nous-voice
podman run --rm -it \
  -v /tmp/nous-voice:/sandbox/voice \
  -e NOUS_VOICE_SOCKET=/sandbox/voice/voice.sock \
  --env ENMAAS_BASE_URL --env ENMAAS_API_KEY \
  ghcr.io/adrianriobo/nous:latest

# in another terminal
NOUS_VOICE_SOCKET=/tmp/nous-voice/voice.sock ./scripts/nous-voice.sh
# speak, press Ctrl-C — the transcript lands in nous
```

Host requirements: python3, one of `sox` (`rec`), `ffmpeg`, or `arecord`, and either `whisper-cli` plus a model or `NOUS_VOICE_STT_URL`.

The helper supports `--dry-run` (print, do not inject) and `inject --file transcript.txt` (inject without a microphone).

## Path C — a shared STT service

One STT service serves every nous container and OpenShell sandbox on the host. The model stays hot in memory and the cost is paid once. The only contract nous needs is `POST /v1/audio/transcriptions` in the OpenAI shape.

The fastest path is the helper script. It creates a shared podman network, starts the speaches pod with a persistent model volume, pre-downloads the model, and prints the `podman run` line for nous:

```bash
./deploy/run.sh start    # network + pod + model download
./deploy/run.sh nous     # print the podman run line for nous again
./deploy/run.sh stop     # stop the pod (model volume stays)
```

Configuration is through environment variables (`NOUS_STT_MODEL`, `NOUS_STT_PORT`, ...). See the header of `deploy/run.sh`. No Hugging Face token is needed for the default model (`Systran/faster-whisper-base.en` is public). For a gated or private model, export `HF_TOKEN` before `./deploy/run.sh start`; the script passes it to the STT pod and does not log it. The script sets `HF_HOME=/models`, so the model downloads from Hugging Face into the shared `nous-stt-models` volume — once, and shared by every consumer of the service. The pre-download step only warms the cache; if it fails, the first transcription request downloads into the same volume (`NOUS_STT_PRELOAD=0` skips the warm-up).

A compose file is also available:

```bash
podman compose -f deploy/voice-stt.compose.yaml up -d
```

Both run speaches, which ships the endpoint natively. A faster-whisper server works the same. Both images are starting points — pin a tag or digest for release use and verify the current CLI against the image's docs.

Then point nous at it — nothing in nous changes. Note that the script puts nous on the shared `nous` network, so it reaches the service by name:

```bash
podman run --rm -it --network nous \
  -v /run/user/$(id -u)/pipewire-0:/run/pipewire/pipewire-0 \
  -e PULSE_SERVER=unix:/run/pipewire/pipewire-0 \
  -e NOUS_VOICE_STT_URL=http://nous-stt:8000/v1/audio/transcriptions \
  -e NOUS_VOICE_STT_MODEL=Systran/faster-whisper-base.en \
  --userns=keep-id \
  --env ENMAAS_BASE_URL --env ENMAAS_API_KEY \
  ghcr.io/adrianriobo/nous:latest
```

If you bind the service to `127.0.0.1` only (the compose default), a container cannot reach it. Use the script, or publish on `0.0.0.0`, or add `--network=host` to both containers and use `http://127.0.0.1:8000/...`.

For one-off runs without a service, whisper-cli in the image works as in Path A (mount a model and set `NOUS_VOICE_MODEL`). Path C exists to make voice cheap and shared everywhere.

## Push to talk — inform the active session with a hotkey

`nous-voice toggle` sends `/voice` to the session through the socket — the extension treats a line starting with `/` as an extension command, so the session toggles recording without an LLM round-trip. Bind it to a hotkey:

```bash
# KDE Plasma, XFCE, i3, etc. — command to bind:
mkdir -p /tmp/nous-voice && NOUS_VOICE_SOCKET=/tmp/nous-voice/voice.sock /path/to/nous-voice toggle
# Start with: NOUS_VOICE_SOCKET=/tmp/nous-voice/voice.sock nous-voice toggle
# Speak, press the hotkey again — the transcript is sent.
```

Tap once to start recording, tap again to stop and send. Works with Path A and Path B containers; `/voice` in the TUI does the same but is bound to the keyboard only, not the desktop hotkey.

## Verify without a microphone

```bash
echo "say hello" > /tmp/hello.txt
NOUS_VOICE_SOCKET=/tmp/nous-voice/voice.sock ./scripts/nous-voice.sh inject --file /tmp/hello.txt
```

If nous answers, the pipe works. Inside the session, `/voice-file /tmp/hello.txt` does the same through the extension.

## Security and privacy

- The unix socket is created with mode 0600. Only the running user can inject messages.
- Recording happens on the host or through the host audio socket. Nothing else hears it.
- With `NOUS_VOICE_STT_URL` set, the wav leaves your machine to that endpoint. Choose a trusted endpoint or run whisper-cli locally.
- The socket path is on a shared directory you mount. Mount the smallest directory possible.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `socket not found` / `/voice-status` says not listening | The extension is not in the image, or the mount or `NOUS_VOICE_SOCKET` differs between host and container. Check `ls -l /tmp/nous-voice/`. |
| `nous-voice toggle` does nothing | Same cause as above: the session is not listening on the socket you point at it. Start nous with the mount, or check `NOUS_VOICE_SOCKET`. |
| `recorder failed ... is the audio socket mounted?` | The container sees no audio. Check `-v` and `PULSE_SERVER`, and uid mapping (`--userns=keep-id`). On SELinux, add `--security-opt label=disable`. |
| `empty transcript` | Silence or a too-quiet source. Check the host input level. |
| `whisper-cli ... model not found` | Mount the model and set `NOUS_VOICE_MODEL`. |
| `transcription endpoint answered 401/404` | `NOUS_VOICE_STT_URL` or `NOUS_VOICE_STT_KEY` wrong. |
| First `/voice` press does nothing | `parec` not on PATH. The wrapper lives in `/usr/local/bin`; check `command -v parec`. |

## Limits

- Recording stops with `/voice` or when the process dies; there is no voice activity detection yet.
- The OCE image family (`nous-oce`) is out of scope; this targets the pi harness.
- Path A needs Linux. Path B works on any host with the dependencies.
