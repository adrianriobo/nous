<p align="center">
  <img src="assets/nous-logo.svg" alt="nous" width="140"/>
</p>

<h1 align="center">nous</h1>

<p align="center">A containerized <a href="https://github.com/earendil-works/pi">pi</a> coding agent with EnMaaS.</p>

nous combines model routing, research tools, and container images for engineering work.

Two image families share this repository: [pi](https://github.com/earendil-works/pi) images for local and sandboxed runs, and a pi-free [OpenClaw Enterprise](docs/images.md#oce-image-family) (OCE) runtime image, `nous-oce`, for gateway workloads on OCE installations.

## How nous works

<p align="center">
  <img src="assets/diagrams/system-overview.svg" alt="Diagram: the main session routes model calls through the EnMaaS gateway, uses built-in tools, and delegates explicit tasks to read-only subagents." width="100%"/>
</p>

The advanced reviewer requires confirmation before each paid invocation. The main session must verify subagent findings. Child processes share the parent's filesystem and network policy. See [architecture](docs/architecture.md) and [subagents](docs/subagents.md).

## Smart features

- **Model routing:** `router/auto` starts on a hosted EnMaaS model. It escalates to a paid model for very complex requests and after hosted retries fail. Set `NOUS_PAID_ESCALATION=off` to block this escalation. See [routing and costs](docs/architecture.md#model-routing).
- **Subagents:** Request a separate model for repository review, wiki research, or Slack thread analysis. A paid advanced reviewer requires interactive confirmation. See [subagents](docs/subagents.md).
- **Knowledge and research:** Search a mounted [OKF 2.0 wiki](docs/wiki.md), use DuckDuckGo, or connect [MCP servers](docs/mcp.md). The wiki can also receive source documents for a separate processor.
- **Window title:** Set `NOUS_TITLE` to name the terminal tab, or use `/title` during a session. See [running](docs/running.md#window-title).
- **Code review:** [Alibaba open-code-review](https://github.com/alibaba/open-code-review) supplies rule-based guidance. The agent then inspects the changes and verifies the findings.
- **Self review:** After a run changes a file in a pull request repository, the `self-review` extension adds one reminder before the final answer. The reminder is not a hard block. A repository opts in with a `.nous-self-review` file at its top level. Set `NOUS_SELF_REVIEW=off` to disable the reminder everywhere. See [self review](docs/running.md#self-review).
- **Smaller tool output:** [rtk-oss](https://github.com/rtk-ai/rtk) compresses supported shell output before the agent reads it.
- **Network controls:** [OpenShell](https://github.com/ai-openshell/openshell) enforces an egress policy. A plain Podman run does not apply a policy. Start a sandbox with `./scripts/nous-openshell.sh`. See [OpenShell](docs/openshell.md).

## Image variants

| Image | Contents |
|---|---|
| `ghcr.io/adrianriobo/nous` | pi, the EnMaaS router, subagents, wiki tools, web search, open-code-review, and rtk-oss. |
| `ghcr.io/adrianriobo/nous-productization` | The base image plus [productization skills](https://github.com/opendatahub-io/productization-skills), Python, and engineering CLI tools. |
| `ghcr.io/adrianriobo/nous-oce` | pi-free image. The OpenClaw Enterprise runtime plus the nous gateway. |
| `nous-oce-productization` | **Not built yet.** The `nous-oce` image plus productization skills and CLI tools. Tracked by [#65](https://github.com/adrianriobo/nous/issues/65). |

The productization tools support workflows for Jira, GitLab, Konflux, Slack, Google Workspace, AWS, and infrastructure provisioning. Examples include `gh`, `glab`, `kubectl`, `tkn`, `acli`, and `gws`. Tool installation can vary by build; see [image details](docs/images.md).

### OpenClaw Enterprise (OCE) image family

The `nous-oce` image runs nous as a gateway on the OpenClaw Enterprise runtime, for OCE installations on Kubernetes.

| Item | Value |
|---|---|
| Base image | `quay.io/aipcc/base-images/agentic/oce-runtime`, selected by `OCE_BASE_TAG` |
| User | `node`, UID/GID 1000, `runAsNonRoot` |
| Workdir | `/app` |
| Entrypoint | `/usr/bin/tini -s -e 143 --` (OCE ignores it and starts its own program) |
| Command | `/usr/local/bin/nous-gateway` |
| Contents | OCE runtime, `gh`, `tini`, Node.js 24, the nous gateway helper |

Key facts:

- The image is a gateway, not an interactive shell. OCE starts it. The default command serves a local run and the smoke test only.
- `podman run --user 1000` works. Every file is readable by UID 1000.
- The pi extension code does not run on OCE. Skills port unchanged. The nous tools (wiki, Slack, code review) are planned as a stdio MCP server; see epic [#63](https://github.com/adrianriobo/nous/issues/63).
- CI builds the image on every run and publishes it to `ghcr.io/adrianriobo/nous-oce` on pushes to `main`, on version tags (`<sha>`, `latest`, `<version>`), and as `pr-<number>-<sha>` for pull requests from this repository. See [tags](docs/images.md#tags).
- The AIPCC release flow targets `quay.io/aipcc/base-images/agentic/nous-oce` and is not built by CI. It needs a Konflux component (`agentic-base-images` in `ai-tenant`); onboarding is not tracked yet.
- `make build-oce`, `make test-oce`, and `make smoke-oce` build and verify the image locally. The smoke test starts the gateway as UID 1000 and checks `/readyz`.

Release images for the OpenShift profile pin the base image by digest. See [images](docs/images.md#oce-image-family) for the digest-pinned build and [running](docs/running.md) for Podman and OpenShell.

## Quick start

Set `ENMAAS_BASE_URL` and `ENMAAS_API_KEY` in your environment.

### Podman

```bash
podman run --rm -it \
  --env ENMAAS_BASE_URL \
  --env ENMAAS_API_KEY \
  ghcr.io/adrianriobo/nous:latest
```

Replace the image name with `ghcr.io/adrianriobo/nous-productization:latest` for productization workflows. Mount `/workspace` to keep work across container runs. See [running nous](docs/running.md) for mounts and credentials.

For the OCE runtime image (`nous-oce`), see [OCE image family](#openclaw-enterprise-oce-image-family). OCE starts the image. A direct Podman run only serves the default command and the smoke test.

### OpenShell

OpenShell adds an enforced egress policy. Install OpenShell and clone this repository. Then start the sandbox with the helper script:

```bash
./scripts/nous-openshell.sh
./scripts/nous-openshell.sh --productization
```

The script sets the provider, the policy for your gateway, the sandbox, and the workspace. Pass the same variables that you pass to Podman with `--env-file .env`. See [OpenShell](docs/openshell.md) for the options and the limits.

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
| Subagent roles and limits | [Subagents](docs/subagents.md) |
| Builds, tests, and publishing | [CI](docs/ci.md) |
| Agent instructions | [AGENTS.md](AGENTS.md) |
