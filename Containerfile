# ── Global build args (must be before any FROM to be usable in FROM) ──────────
# renovate: datasource=docker depName=quay.io/aipcc/base-images/agentic/pi
ARG BASE_TAG=1.7.0
ARG BASE_IMAGE=quay.io/aipcc/base-images/agentic/pi:${BASE_TAG}
# OpenClaw Enterprise runtime family. A release build passes a digest:
#   --build-arg OCE_BASE_IMAGE=quay.io/aipcc/base-images/agentic/oce-runtime@sha256:<digest>
# renovate: datasource=docker depName=quay.io/aipcc/base-images/agentic/oce-runtime
ARG OCE_BASE_TAG=latest
ARG OCE_BASE_IMAGE=quay.io/aipcc/base-images/agentic/oce-runtime:${OCE_BASE_TAG}
# renovate: datasource=github-releases depName=opendatahub-io/productization-skills
ARG SKILLS_REF=v0.9.1
# renovate: datasource=github-releases depName=rtk-ai/rtk
ARG RTK_VERSION=v1.4.0

# ── Skills builder ────────────────────────────────────────────────────────────
# Clones productization-skills and installs tool CLIs (gh, glab, kubectl, etc.)
# in a fully-equipped UBI image; binaries are staged for the productization target.
FROM registry.access.redhat.com/ubi9/ubi:latest AS skills-builder
ARG SKILLS_REF
# Tools whose installer fails today. The installer still runs and the build log
# still records the failure, but the failure does not stop the build. Remove a
# name when the upstream installer works again.
#   google-workspace-cli: the gws installer cannot verify its own download.
#   python: the requirements pin requests>=2.34.2, which does not exist.
# The productization image installs its own Python 3.12 with uv.
ARG TOOL_FAILURE_ALLOWLIST="google-workspace-cli python"
RUN dnf install -y --allowerasing --setopt=install_weak_deps=False \
      curl git tar gzip unzip python3 \
    && git clone --depth=1 --branch="${SKILLS_REF}" \
         https://github.com/opendatahub-io/productization-skills \
         /productization-skills \
    && TOOL_FAILURE_ALLOWLIST="${TOOL_FAILURE_ALLOWLIST}" bash -euc '\
        export TARGETARCH=$(uname -m | sed "s/x86_64/amd64/;s/aarch64/arm64/"); \
        src=/productization-skills/productization-plugin/tools; \
        failed=""; \
        for f in "$src"/*/install.sh; do \
          name=$(basename "$(dirname "$f")"); \
          echo "[nous-build] installing: $name"; \
          ok=""; \
          for attempt in 1 2 3; do \
            if bash "$f"; then ok=1; break; fi; \
            echo "[nous-build] attempt $attempt failed for $name"; \
            sleep 5; \
          done; \
          if [ -z "$ok" ]; then \
            case " ${TOOL_FAILURE_ALLOWLIST} " in \
              *" $name "*) \
                echo "[nous-build] allowed failure: $name (see TOOL_FAILURE_ALLOWLIST)";; \
              *) \
                echo "[nous-build] FAILED: $name"; \
                failed="$failed $name";; \
            esac; \
          fi; \
        done; \
        if [ -n "$failed" ]; then \
          echo "[nous-build] installer failures:$failed"; \
          exit 1; \
        fi' \
    && mkdir -p /opt/nous-tools \
    && { find /usr/local/bin -maxdepth 1 -type f -executable \
         -exec cp -t /opt/nous-tools {} + 2>/dev/null || true; }

# ── RTK builder ───────────────────────────────────────────────────────────────
# Downloads the rtk-oss static binary from GitHub releases. UBI has curl;
# the pi base image does not — so we stage the binary here and COPY it in.
FROM registry.access.redhat.com/ubi9/ubi:latest AS rtk-builder
ARG RTK_VERSION
RUN mkdir -p /tmp/rtk-install \
    && curl -fsSL "https://github.com/rtk-ai/rtk/releases/download/${RTK_VERSION}/rtk-oss-x86_64-unknown-linux-musl.tar.gz" \
       | tar -xzf - -C /tmp/rtk-install \
    && find /tmp/rtk-install -name 'rtk' -type f -exec install -m 755 {} /usr/local/bin/rtk \;

# ── Audio utilities builder ───────────────────────────────────────────────────
# The image must record the host microphone when the host audio socket is
# mounted (see docs/voice.md). Hummingbird has no audio tools. UBI carries
# none either, and EPEL 9 failed from the builder in CI — so this stage
# installs from the complete Fedora repository and stages each binary with
# its shared libraries, exactly like the base utilities stage. The final
# image uses its own glibc, so the glibc libraries stay out of the bundle.
FROM registry.fedoraproject.org/fedora:41 AS audio-utils
RUN dnf install -y --allowerasing --setopt=install_weak_deps=False \
      pulseaudio-utils alsa-utils \
    && mkdir -p /opt/audio-utils/bin /opt/audio-utils/lib \
    && for tool in pactl parec arecord aplay; do \
         cp -L "$(command -v ${tool})" "/opt/audio-utils/bin/${tool}"; \
       done \
    && for binary in /opt/audio-utils/bin/*; do ldd "$binary" 2>/dev/null || true; done \
         | awk '/=> \// { print $3 }' \
         | grep -Ev '/(libc|libm|libmvec|libpthread|libdl|librt|libresolv|libutil|libanl|libnsl|libthread_db|libBrokenLocale)\.so' \
         | sort -u \
         | xargs -r cp -L -t /opt/audio-utils/lib \
    && test -x /opt/audio-utils/bin/parec \
    && test -s "$(ls /opt/audio-utils/lib/* | head -1)"

# ── whisper.cpp builder ───────────────────────────────────────────────────────
# Local transcription for /voice. The CLI is static-ish (static libstdc++ and
# no OpenMP) so it runs on the final image's glibc. No model is baked into the
# image; mount one and point NOUS_VOICE_MODEL at it (see docs/voice.md).
FROM registry.access.redhat.com/ubi9/ubi:latest AS whisper-builder
# renovate: datasource=github-releases depName=ggml-org/whisper.cpp
ARG WHISPER_TAG=v1.9.6
RUN dnf install -y --allowerasing --setopt=install_weak_deps=False \
      git cmake gcc-c++ make libstdc++-static \
    && git clone --depth=1 --branch="${WHISPER_TAG}" \
         https://github.com/ggml-org/whisper.cpp \
         /whisper.cpp \
    && cmake -S /whisper.cpp -B /whisper.cpp/build \
         -DCMAKE_BUILD_TYPE=Release \
         -DCMAKE_EXE_LINKER_FLAGS="-static-libstdc++" \
         -DGGML_NATIVE=OFF \
         -DGGML_OPENMP=OFF \
         -DWHISPER_BUILD_TESTS=OFF \
         -DWHISPER_BUILD_EXAMPLES=ON \
         -DWHISPER_BUILD_SERVER=OFF \
    && cmake --build /whisper.cpp/build --target whisper-cli -j"$(nproc)" \
    && install -m 755 /whisper.cpp/build/bin/whisper-cli /usr/local/bin/whisper-cli

# ── Base utilities builder ────────────────────────────────────────────────────
# The pi base image is Hummingbird OS. It has no package manager and no common
# base utilities, so `command -v which` returns nothing and agents report false
# missing-tool blockers. This stage installs the utilities from UBI9 and stages
# each binary together with the shared libraries it needs. The final image
# uses its own (newer) glibc, so the glibc libraries stay out of the bundle.
FROM registry.access.redhat.com/ubi9/ubi:latest AS base-utils
RUN dnf install -y --allowerasing --setopt=install_weak_deps=False \
      which curl procps-ng openssl bind-utils \
    && mkdir -p /opt/base-utils/bin /opt/base-utils/lib \
    && for tool in which curl ps openssl dig host nslookup; do \
         cp -L "$(command -v ${tool})" "/opt/base-utils/bin/${tool}"; \
       done \
    && for binary in /opt/base-utils/bin/*; do ldd "$binary" 2>/dev/null || true; done \
         | awk '/=> \// { print $3 }' \
         | grep -Ev '/(libc|libm|libmvec|libpthread|libdl|librt|libresolv|libutil|libanl|libnsl|libthread_db|libBrokenLocale)\.so' \
         | sort -u \
         | xargs -r cp -L -t /opt/base-utils/lib \
    && test -s /opt/base-utils/lib/libssl.so.3 \
    && test -n "$(ls -A /opt/base-utils/lib)"

# ── Base nous image ────────────────────────────────────────────────────────────
FROM ${BASE_IMAGE} AS nous
USER 0

ARG VERSION=0.1.0
ARG NAME=nous
ARG SUMMARY="Minimal pi harness with EnMaaS integration"
# renovate: datasource=npm depName=@alibaba-group/open-code-review
ARG OPEN_CODE_REVIEW_VERSION=1.14.14

LABEL io.openshell.sandbox.harness="pi" \
      io.openshell.harness.version="${VERSION}" \
      io.openshell.hummingbird.runtime-image="${BASE_IMAGE}" \
      name="${NAME}" \
      com.redhat.component="${NAME}-container" \
      summary="${SUMMARY}" \
      description="${SUMMARY}" \
      io.k8s.display-name="${SUMMARY}" \
      io.k8s.description="${SUMMARY}" \
      io.openshift.tags="hummingbird pi ${NAME}" \
      distribution-scope="authoritative-source-only"

# Wrap pi to source the credentials file written by the entrypoint.
# The pi base image moved its install root from /opt/pi to /usr/local/lib/pi in
# the pi:1.7.0 rebuild of 2026-12-09. Search both roots. Stop the build when the
# bundle is absent, so a moved install fails here and not in the runtime tests.
RUN set -eu; \
    bundle=$(find /opt/pi /usr/local/lib/pi -name 'cli.js' -path '*/bundle/cli.js' 2>/dev/null | head -1); \
    test -n "${bundle}"; \
    test -f "${bundle}"; \
    rm -f /usr/local/sbin/pi; \
    printf '#!/bin/bash\n[ -f /sandbox/.pi-creds.env ] && source /sandbox/.pi-creds.env\nexec node "%s" "$@"\n' "${bundle}" \
       > /usr/local/sbin/pi; \
    chmod +x /usr/local/sbin/pi; \
    grep -q '.pi-creds.env' /usr/local/sbin/pi

COPY context/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

COPY --from=rtk-builder /usr/local/bin/rtk /usr/local/bin/rtk
COPY --from=whisper-builder /usr/local/bin/whisper-cli /usr/local/bin/whisper-cli

# Audio utilities for /voice. Each utility is a thin wrapper that points the
# dynamic loader at the staged libraries. The wrappers fail loudly when the
# shared library bundle is incomplete.
COPY --from=audio-utils /opt/audio-utils/ /opt/audio-utils/
RUN set -eux \
    && for binary in /opt/audio-utils/bin/*; do \
         name=$(basename "$binary"); \
         printf '#!/bin/sh\nexec env LD_LIBRARY_PATH=/opt/audio-utils/lib "%s" "$@"\n' "$binary" \
           > "/usr/local/bin/${name}"; \
         chmod 0755 "/usr/local/bin/${name}"; \
       done \
    && command -v parec \
    && command -v arecord

# Add the base utilities. Each utility is a thin wrapper that points the dynamic
# loader at the staged libraries, so the utilities never mix their own glibc
# with the glibc of the base image.
COPY --from=base-utils /opt/base-utils/ /opt/base-utils/
RUN set -eux \
    && for binary in /opt/base-utils/bin/*; do \
         name=$(basename "$binary"); \
         printf '#!/bin/sh\nexec env LD_LIBRARY_PATH=/opt/base-utils/lib "%s" "$@"\n' "$binary" \
           > "/usr/local/bin/${name}"; \
         chmod 0755 "/usr/local/bin/${name}"; \
       done \
    && for name in which curl ps openssl dig host nslookup; do \
         test -x "/usr/local/bin/${name}"; \
       done \
    && /usr/local/bin/openssl version \
    && /usr/local/bin/curl --version >/dev/null \
    && /usr/local/bin/ps -o pid= -p 1 >/dev/null \
    && /usr/local/bin/dig -v >/dev/null \
    && /usr/local/bin/which /bin/bash >/dev/null

# Install tools, register rtk extension, fix sandbox ownership.
# The EnMaaS provider is registered by the router extension at boot —
# the gateway speaks the OpenAI completions API that pi supports natively,
# so no provider package is installed here.
RUN mkdir -p /sandbox/.pi/agent/extensions \
    && npm install -g --allow-scripts=@alibaba-group/open-code-review @alibaba-group/open-code-review@${OPEN_CODE_REVIEW_VERSION} \
    && HOME=/sandbox rtk init --agent pi --global --auto-patch \
    && chown -R 1001:0 /sandbox

USER 1001
WORKDIR /sandbox
ENV HOME=/sandbox
ENV PATH="/sandbox/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
ENV AGENT_NAME=pi

COPY --chown=1001:0 context/router/ /sandbox/.pi/agent/extensions/router/
COPY --chown=1001:0 context/journal/ /sandbox/.pi/agent/extensions/journal/
COPY --chown=1001:0 context/self-review/ /sandbox/.pi/agent/extensions/self-review/
COPY --chown=1001:0 context/title/ /sandbox/.pi/agent/extensions/title/
COPY --chown=1001:0 context/voice/ /sandbox/.pi/agent/extensions/voice/
COPY --chown=1001:0 context/settings.json /sandbox/.pi/agent/settings.json
COPY --chown=1001:0 context/APPEND_SYSTEM.md /sandbox/.pi/agent/APPEND_SYSTEM.md

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD []

# ── nous-oce: nous on the OpenClaw Enterprise runtime ────────────────────────
# Build with: podman build --target nous-oce -t nous-oce .
#
# OCE ignores the image entrypoint. It runs /usr/bin/tini plus a generated
# Node.js program, so the base layout must stay intact: /app, /home/node,
# /usr/bin/tini, /usr/local/bin/node and /usr/local/bin/gh. The workspace setup
# program also runs from this image.
#
# OCE runs agent Pods as node (1000:1000) with runAsNonRoot. The base image
# already provides that identity and owns /home/node.
#
# The Agent Configuration supplies the model provider, the skills path and the
# MCP servers. This target adds the nous runtime surface only.
FROM ${OCE_BASE_IMAGE} AS nous-oce

USER 0

ARG VERSION=0.1.0
ARG NAME=nous-oce
ARG SUMMARY="nous agent runtime on OpenClaw Enterprise"

LABEL name="${NAME}" \
      com.redhat.component="${NAME}-container" \
      summary="${SUMMARY}" \
      description="${SUMMARY}" \
      io.k8s.display-name="${SUMMARY}" \
      io.k8s.description="${SUMMARY}" \
      io.nous.base-image="${OCE_BASE_IMAGE}" \
      io.nous.version="${VERSION}" \
      io.openshell.harness.version="${VERSION}" \
      io.openshift.tags="hummingbird openclaw nous ${NAME}" \
      distribution-scope="authoritative-source-only"

# Fail the build when the base loses a path that OCE depends on.
RUN test -x /usr/bin/tini \
    && test -x /usr/local/bin/node \
    && test -x /usr/local/bin/gh \
    && test -f /app/openclaw.mjs \
    && test -d /home/node

COPY context/oce/gateway.sh /usr/local/bin/nous-gateway
RUN chmod 0755 /usr/local/bin/nous-gateway \
    && bash -n /usr/local/bin/nous-gateway

USER node
WORKDIR /app
ENV HOME=/home/node
ENV AGENT_NAME=openclaw
ENV OPENCLAW_GATEWAY_PORT=8080

ENTRYPOINT ["/usr/bin/tini", "-s", "-e", "143", "--"]
CMD ["/usr/local/bin/nous-gateway"]

# ── nous-oce-productization: nous-oce + productization-skills ─────────────────
# Build with: podman build --target nous-oce-productization -t nous-oce-productization .
#
# OCE skills are loaded from `skills.load.extraDirs`, so the skills repo lands
# at /opt/productization-skills (world-readable). Point the Agent
# Configuration at that path:
#   skills: { load: { extraDirs: ["/opt/productization-skills"] } }
FROM nous-oce AS nous-oce-productization
USER 0

ARG NAME=nous-oce-productization
ARG SUMMARY="nous agent runtime on OpenClaw Enterprise with productization tools"

LABEL name="${NAME}" \
      com.redhat.component="${NAME}-container" \
      summary="${SUMMARY}" \
      description="${SUMMARY}" \
      io.k8s.display-name="${SUMMARY}" \
      io.k8s.description="${SUMMARY}" \
      io.openshift.tags="hummingbird openclaw nous ${NAME}" \
      distribution-scope="authoritative-source-only"

# Copy skills repo (preserves tools/ sibling layout so relative paths in
# SKILL.md remain valid) and all successfully-installed tool binaries.
COPY --from=skills-builder /productization-skills /opt/productization-skills
COPY --from=skills-builder /opt/nous-tools/ /usr/local/bin/
# The OCE base image has no package manager.
# uv (copied above) can manage a self-contained Python installation.
# UV_PYTHON_INSTALL_DIR puts it in /opt so it survives across layers and is
# readable by user 1000.
RUN UV_PYTHON_INSTALL_DIR=/opt/uv-python uv python install 3.12 \
    && PYTHON_BIN=$(UV_PYTHON_INSTALL_DIR=/opt/uv-python uv python find 3.12) \
    && find /opt/uv-python -name EXTERNALLY-MANAGED -delete \
    && ln -sf "$PYTHON_BIN" /usr/local/bin/python3 \
    && ln -sf "$PYTHON_BIN" /usr/local/bin/python \
    && "$PYTHON_BIN" -m ensurepip --upgrade \
    && ln -sf "$(dirname "$PYTHON_BIN")/pip3" /usr/local/bin/pip3 \
    && chmod -R a+rX /opt/uv-python /opt/productization-skills

USER node
WORKDIR /app
ENV HOME=/home/node
ENV AGENT_NAME=openclaw
ENV OPENCLAW_GATEWAY_PORT=8080

# ── nous-productization: nous + productization-skills ─────────────────────────
# Build with: podman build --target nous-productization -t nous:productization .
FROM nous AS nous-productization
USER 0
# Copy skills repo (preserves tools/ sibling layout so relative paths in
# SKILL.md remain valid) and all successfully-installed tool binaries.
COPY --from=skills-builder /productization-skills /sandbox/.pi/agent/productization-skills
COPY --from=skills-builder /opt/nous-tools/ /usr/local/bin/
# The pi base image (Hummingbird OS) has no package manager.
# uv (copied above) can manage a self-contained Python installation.
# UV_PYTHON_INSTALL_DIR puts it in /opt so it survives across layers and is
# readable by user 1001.
RUN UV_PYTHON_INSTALL_DIR=/opt/uv-python uv python install 3.12 \
    && PYTHON_BIN=$(UV_PYTHON_INSTALL_DIR=/opt/uv-python uv python find 3.12) \
    && find /opt/uv-python -name EXTERNALLY-MANAGED -delete \
    && ln -sf "$PYTHON_BIN" /usr/local/bin/python3 \
    && ln -sf "$PYTHON_BIN" /usr/local/bin/python \
    && "$PYTHON_BIN" -m ensurepip --upgrade \
    && ln -sf "$(dirname "$PYTHON_BIN")/pip3" /usr/local/bin/pip3 \
    && chmod -R a+rX /opt/uv-python \
    && chown -R 1001:0 /sandbox/.pi/agent/productization-skills
USER 1001
