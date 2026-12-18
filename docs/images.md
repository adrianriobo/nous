# Images

The [`Containerfile.nous`](../Containerfile.nous) and [`Containerfile.nous-oce`](../Containerfile.nous-oce) files define the four image targets. CI publishes all four under the repository owner's GitHub Container Registry namespace, in parallel build jobs.

| Target | Image | Contents |
|---|---|---|
| `nous` | `ghcr.io/adrianriobo/nous` | pi, EnMaaS router, subagents, wiki tools, web search, open-code-review, rtk-oss, and the voice tooling (`parec`, `whisper-cli`). |
| `nous-productization` | `ghcr.io/adrianriobo/nous-productization` | Base image plus productization skills, Python 3.12, and successfully installed CLI tools. |
| `nous-oce` | `ghcr.io/adrianriobo/nous-oce` | pi-free target. The OpenClaw Enterprise runtime plus the nous entrypoint. Published by CI to GHCR. The AIPCC release flow targets `quay.io/aipcc/base-images/agentic/nous-oce`. |
| `nous-oce-productization` | `ghcr.io/adrianriobo/nous-oce-productization` | `nous-oce` plus productization skills, Python 3.12, and the engineering CLIs. Published by CI to GHCR. |

The base image builds from `quay.io/aipcc/base-images/agentic/pi`. It installs [Alibaba open-code-review](https://github.com/alibaba/open-code-review) and [rtk-oss](https://github.com/rtk-ai/rtk). `Containerfile.nous` pins their versions.

The base image installs the pi CLI under `/opt/pi` in the builds before 2026-12-09. It installs the CLI under `/usr/local/lib/pi` from that date on. `Containerfile.nous` searches both roots. It writes `/usr/local/sbin/pi` as a wrapper that sources `/sandbox/.pi-creds.env` before it runs the CLI. The build stops when the search finds no bundle. The structure test checks the wrapper content.

The base image also provides the common utilities that Hummingbird OS omits. The list is `which`, `curl`, `ps`, `openssl`, `dig`, `host`, and `nslookup`. A separate builder stage installs them from UBI9 and stages the shared libraries that the binaries need. The image keeps its own glibc. Each utility is a small wrapper in `/usr/local/bin` that sets `LD_LIBRARY_PATH` to `/opt/base-utils/lib`. Use `command -v <tool>` to find a tool.

The productization image includes [productization-skills](https://github.com/opendatahub-io/productization-skills). These cover Jira, GitLab, Konflux, Slack, Google Workspace, AWS logs, and infrastructure provisioning. `SKILLS_REF` selects the skills release at build time.

The skills builder installs its CLI tools. Examples include `gh`, `glab`, `kubectl`, `kustomize`, `tkn`, `acli`, and `gws`. An installer failure fails the image build. The build log names each failure after the marker `[nous-build] FAILED` and lists all failures at the end. External services can require credentials and network access.

The build arg `TOOL_FAILURE_ALLOWLIST` names the tools that can fail without stopping the build. The default list is `google-workspace-cli` and `python`. The build log marks these tools with `[nous-build] allowed failure`. Remove a name from the list when the upstream installer works again.

## Tags

On a push to `main` that starts CI, the workflow publishes `latest` and the commit SHA for the base image and the `nous-oce` image. Documentation-only branch pushes do not start CI. A version-tag build also publishes the version tag on both the base image and the `nous-oce` image. The two productization images (`nous-productization`, `nous-oce-productization`) use a tag that combines the skills version and the nous version or commit SHA. For example, `0.9.1-0.3.0` identifies skills `v0.9.1` and nous `v0.3.0`.

The `nous-oce` image is published to `ghcr.io/<owner>/nous-oce` with the same tags as the base image: the commit SHA and `latest` on a push to `main`, the version tag on a version tag build, and `pr-<number>-<sha>` for a pull request from this repository. A release build for the OpenShift profile still pins the base by digest and targets `quay.io/aipcc/base-images/agentic/nous-oce`. The `nous-oce-productization` image publishes with the productization tag scheme: `<skills-ref>-<sha>` and `latest` on a push to `main`, `<skills-ref>-<version>` and `latest` on a version tag, and `<skills-ref>-pr-<number>-<sha>` on a pull request from this repository.

For a pull request from this repository, CI also pushes PR-specific tags. Fork pull requests build images but do not push them. See [CI](ci.md) for the current workflow.

## Build locally

Clone the repository. Build the desired target:

```bash
git clone https://github.com/adrianriobo/nous.git
cd nous
podman build --target nous -f Containerfile.nous -t nous:local .
podman build --target nous-productization -f Containerfile.nous -t nous:productization-local .
```

Set `--build-arg SKILLS_REF=<tag>` to select another skills release. `make build` is also available; it builds the `nous` target from `Containerfile.nous`. See [`Makefile`](../Makefile) for its image and tag defaults.

## OCE image family

The `nous-oce` target builds on `quay.io/aipcc/base-images/agentic/oce-runtime`. The OpenClaw Enterprise (OCE) runtime supplies the gateway, the OpenClaw harness, `gh`, and `tini`. The target adds the nous labels and the gateway entrypoint. It keeps the base layout that OCE requires.

| Item | Value |
|---|---|
| Base image | `quay.io/aipcc/base-images/agentic/oce-runtime`, selected by `OCE_BASE_TAG` |
| User | `node`, UID 1000 and GID 1000 |
| Workdir | `/app` |
| Required paths | `/app`, `/home/node`, `/usr/bin/tini`, `/usr/local/bin/node`, `/usr/local/bin/gh` |
| Entrypoint | `/usr/bin/tini -s -e 143 --` |
| Default command | `/usr/local/bin/nous-gateway` |

OCE ignores the image entrypoint. It starts the gateway with its own generated Node.js program. The default command serves a local run and the smoke test only.

OCE runs agent Pods as UID/GID 1000 with `runAsNonRoot`. Test every change with that identity:

```bash
make build-oce
make test-oce
make smoke-oce
```

A release build pins the base by digest:

```bash
podman build --target nous-oce -f Containerfile.nous-oce \
  --build-arg OCE_BASE_IMAGE=quay.io/aipcc/base-images/agentic/oce-runtime@sha256:<digest> \
  -t nous-oce:local .
```

`make push-oce` publishes to `OCE_REGISTRY`, which defaults to `quay.io/aipcc/base-images/agentic`. Override it when the namespace is not writable.

The RHOAI profile selects this image through `images.gateway`. That setting applies to every OpenClaw Agent on one Installation.

CI builds this target on every run and publishes it to `ghcr.io/<owner>/nous-oce` with the same tags as the base image. See [tags](#tags). A release build for the OpenShift profile still pins the base by digest and targets `quay.io/aipcc/base-images/agentic/nous-oce`. The quay target is reserved for the AIPCC release flow and is not produced by CI.

The `nous-oce-productization` target adds the productization skills and the engineering CLIs to `nous-oce`:

| Item | Value |
|---|---|
| Build | `podman build --target nous-oce-productization -f Containerfile.nous-oce -t nous-oce-productization .` |
| Base | `nous-oce` |
| Skills | `/opt/productization-skills`, loaded via `skills.load.extraDirs` in the Agent Configuration |
| Tools | `gh`, `glab`, `kubectl`, `tkn`, `acli`, `uv`, and the other [productization-skills](https://github.com/opendatahub-io/productization-skills) tools, in `/usr/local/bin` |
| Python | 3.12 via `uv` in `/opt/uv-python`, on PATH as `python3` |
| User | `node`, UID/GID 1000 |

Point the Agent Configuration at the skills, for example `skills: { load: { extraDirs: ["/opt/productization-skills"] } }`. CI builds and publishes the image to `ghcr.io/<owner>/nous-oce-productization`. See [tags](#tags).
