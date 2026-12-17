<p align="center">
  <img src="assets/nous-logo.svg" alt="nous" width="140"/>
</p>

<h1 align="center">nous</h1>

<p align="center"><strong>The engineering agent that works where you work.</strong></p>

<p align="center">One flavor for your laptop. One for your cluster. Same tools, same instructions, same model routing — pick the one that fits your day.</p>

Every engineer has a list of tasks that are too important to skip and too tedious to enjoy. nous takes those on. It reads your tickets, checks your cluster, reviews your diffs, and asks before it spends money. It runs in a container, so it runs the same on your laptop, in a hardened sandbox, and on your platform.

## Why engineers run nous

- **Cheaper by default.** `router/auto` starts on a hosted EnMaaS model. It escalates to a paid model only when the task is hard enough, or after a hosted retry fails. Set `NOUS_PAID_ESCALATION=off` to block escalation entirely.
- **Your tools, not someone else's UI.** Your wiki, your issue tracker, your cluster, your code-review rules — wired in from the start.
- **Two ways to run it.** Solo on your machine, or as the shared agent on your OpenClaw Enterprise installation.
- **Safe by design.** Egress policies with [OpenShell](docs/openshell.md) locally. Non-root (UID 1000) on the platform. Digest-pinned release images.

## Two flavors of nous

| | **nous (pi)** | **nous-oce (OpenClaw Enterprise)** |
|---|---|---|
| What it is | An interactive coding agent in a box | A gateway: the nous runtime on the OpenClaw Enterprise runtime |
| You are | The driver | The platform team; the installation gives every Agent the same runtime |
| Runtime | [pi](https://github.com/earendil-works/pi) | [OpenClaw Enterprise](https://github.com/red-hat-data-services/openclaw-enterprise) (pi-free) |
| Where it runs | Podman on your laptop, or an OpenShell sandbox | OCE on Kubernetes and OpenShift (RHOAI profile) |
| Identity | Your user | UID/GID 1000, `runAsNonRoot` |
| Image | `ghcr.io/adrianriobo/nous` | `ghcr.io/adrianriobo/nous-oce` |
| Best for | Focused, interactive work | A shared agent for your whole organization |

### nous — the driver's flavor

Everything you need inside one `podman run`:

- **EnMaaS model routing** that starts cheap and escalates only when it must. See [routing and costs](docs/architecture.md#model-routing).
- **Subagents on demand.** Ask for a separate model for review, wiki research, or Slack thread analysis. A paid advanced reviewer asks first. See [subagents](docs/subagents.md).
- **A wiki that answers.** Search, read, and ingest a mounted [OKF 2.0 wiki](docs/wiki.md). The wiki can feed a separate processor.
- **Rule-based code review.** [Alibaba open-code-review](https://github.com/alibaba/open-code-review) marks findings; the agent verifies them in the code. See [running](docs/running.md#self-review).
- **A journal that resumes.** The journal records each request and its outcome in `/workspace/journal.md`. Pick up where you left off after a restart.
- **OpenShell egress policies.** Pin what the agent may reach on the network. See [OpenShell](docs/openshell.md).
- **Voice input.** Talk to nous instead of typing. The image records through the host audio socket and transcribes via a shared STT service or local whisper.cpp. `/voice` toggles recording; `nous-voice toggle` binds push-to-talk to any hotkey; the transcript arrives as your next message. See [voice input](docs/voice.md).

Need the platform toolchain too? Use `ghcr.io/adrianriobo/nous-productization` — it adds the [productization skills](https://github.com/opendatahub-io/productization-skills), Python, and the engineering CLIs (`gh`, `glab`, `kubectl`, `tkn`, `acli`, `gws`) on top of the base image.

### nous-oce — the platform flavor

An installation gives every Agent the same runtime. Point `images.gateway` at `nous-oce` and every Agent on that Installation is nous — no per-user setup, no drift.

- **Runs as the gateway**, started by OCE. It is not an interactive shell. The base layout stays intact for the OCE harness: `/app`, `tini`, `node`, `gh`.
- **Non-root, always.** Agent pods run as UID/GID 1000 with `runAsNonRoot`. Every file is readable by that identity.
- **Fails fast.** The image refuses to build if the base loses a path OCE depends on. The smoke test starts the gateway as UID 1000 and polls `/readyz`.
- **Pinned for releases.** Release images pin the base by digest; the RHOAI profile selects them as `images.gateway`.
- **Skills stay skills.** The same `SKILL.md` files load unchanged. The nous tools move to a stdio MCP server (tracked in [#63](https://github.com/adrianriobo/nous/issues/63)). Model access is an Agent configuration; the full `router/auto` experience on OCE lands with [#71](https://github.com/adrianriobo/nous/issues/71).
- **Published to GHCR.** CI builds `nous-oce` on every run and pushes to `ghcr.io/adrianriobo/nous-oce`. Publishing to `quay.io/aipcc/base-images/agentic/nous-oce` needs a Konflux component; onboarding is not tracked yet.
- **Productization toolchain, same deal.** `ghcr.io/adrianriobo/nous-oce-productization` adds the productization skills, Python 3.12, and the engineering CLIs (`gh`, `glab`, `kubectl`, `tkn`, `acli`, `uv`) on top of `nous-oce`. The skills load from `/opt/productization-skills` via `skills.load.extraDirs` in the Agent Configuration. All tools run as UID 1000.

## Deployment models

| You want | Flavor | Do this |
|---|---|---|
| An agent on your laptop, now | nous | `podman run --rm -it --env ENMAAS_BASE_URL --env ENMAAS_API_KEY ghcr.io/adrianriobo/nous:latest` |
| A hardened sandbox | nous | `./scripts/nous-openshell.sh` (pin the egress policy; see [OpenShell](docs/openshell.md)) |
| A sandbox for productization work | nous-productization | `./scripts/nous-openshell.sh --productization` |
| nous for every Agent on one Installation | nous-oce | Deploy OCE; set `images.gateway` to the `nous-oce` digest. See [OCE image family](docs/images.md#oce-image-family) |
| nous-oce with the productization toolchain | nous-oce-productization | Point your Installation at the `ghcr.io/adrianriobo/nous-oce-productization` digest |

## Give nous three minutes

The fastest way to feel the difference:

```bash
podman run --rm -it \
  --env ENMAAS_BASE_URL \
  --env ENMAAS_API_KEY \
  ghcr.io/adrianriobo/nous:latest
```

Ask it to review a diff, or to trace a failing pipeline. Watch it choose a model that matches the task instead of defaulting to the most expensive one. That is the routine nous spares you, every day.

For the sandboxed version, run `./scripts/nous-openshell.sh`. For your platform, see [OCE image family](docs/images.md#oce-image-family) — and if you are responsible for an OCE installation, ask about the `images.gateway` setting. One line, every Agent, done.

## Images

| Image | Flavor | Contents |
|---|---|---|
| `ghcr.io/adrianriobo/nous` | pi | pi, the EnMaaS router, subagents, wiki tools, web search, open-code-review, rtk-oss. |
| `ghcr.io/adrianriobo/nous-productization` | pi | The base image plus productization skills, Python 3.12, and the engineering CLIs. |
| `ghcr.io/adrianriobo/nous-oce` | OCE | pi-free. The OpenClaw Enterprise runtime plus the nous gateway. |
| `ghcr.io/adrianriobo/nous-oce-productization` | OCE | The `nous-oce` image plus productization skills, Python 3.12, and the engineering CLIs. |

Tags: the base image and `nous-oce` carry the commit SHA and `latest` on pushes to `main`, plus a version tag on release builds. The two productization images (`nous-productization`, `nous-oce-productization`) carry `<skills-ref>-<sha>` on pushes to `main` and `<skills-ref>-<nous-version>` on release builds. See [tags](docs/images.md#tags).

## Documentation

| Topic | Guide |
|---|---|
| Models, routing, and built-in tools | [Architecture](docs/architecture.md) |
| Image contents, tags, and builds | [Images](docs/images.md) |
| Podman, credentials, and session settings | [Running](docs/running.md) |
| OpenShell sandbox, policy, and workspace | [OpenShell](docs/openshell.md) |
| Wiki search and source ingestion | [Wiki](docs/wiki.md) |
| Journal records and resume | [Journal](docs/journal.md) |
| MCP configuration and tool discovery | [MCP servers](docs/mcp.md) |
| Voice input | [Voice](docs/voice.md) |
| Subagent roles and limits | [Subagents](docs/subagents.md) |
| Builds, tests, and publishing | [CI](docs/ci.md) |
| Agent instructions | [AGENTS.md](AGENTS.md) |
