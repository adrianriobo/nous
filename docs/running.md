# Running nous

## Podman

Set `ENMAAS_BASE_URL` to your gateway base URL. Set `ENMAAS_API_KEY` to your gateway key. The base URL has no default.

```bash
podman run --rm -it \
  --env ENMAAS_BASE_URL \
  --env ENMAAS_API_KEY \
  -v /path/to/workspace:/workspace:z \
  ghcr.io/adrianriobo/nous:latest
```

Replace the image with `ghcr.io/adrianriobo/nous-productization:latest` for the productization skills. The workspace mount keeps files after the container exits. Give the container user access to the mount.

To pipe a task:

```bash
echo 'Review PR https://github.com/OWNER/REPO/pull/42' | \
  podman run --rm -i \
    --env ENMAAS_BASE_URL \
    --env ENMAAS_API_KEY \
    -v /path/to/workspace:/workspace:z \
    ghcr.io/adrianriobo/nous:latest
```

Private repositories and external services can require additional credentials. Supply only the credentials needed for the task. A stored pi EnMaaS credential can replace `ENMAAS_API_KEY`; `ENMAAS_BASE_URL` remains required.

See [wiki](wiki.md) for a wiki mount. See [MCP servers](mcp.md) for an MCP configuration. See [subagents](subagents.md) for Slack credentials.

## Session journal

The journal extension records each request in `/workspace/journal.md`. The extension adds an entry for each tool call and each final answer. The agent adds notes and closes the record with the `journal` tool. The file is append-only. A record closes with the status `done`, `blocked`, or `handed-over`. See [journal](journal.md) for the actions and the record format.

The journal persists only when `/workspace` is a host mount. The extension uses the first writable path from `NOUS_JOURNAL`, `/workspace`, and `/sandbox`. Set `--env NOUS_JOURNAL=/workspace/journal.md` to fix the location. Without the mount, the journal is lost when the container exits.

Give the container user access to the mount. User `1001` creates the journal file.

Resume the work after a container restart:

```bash
podman run --rm -it \
  --env ENMAAS_BASE_URL \
  --env ENMAAS_API_KEY \
  -v /path/to/workspace:/workspace:z \
  ghcr.io/adrianriobo/nous:latest \
  --print 'Continue the work from /workspace/journal.md. Use the newest open record.'
```

List the records that are not closed:

```bash
grep -nE -- '- status: (open|blocked)' /path/to/workspace/journal.md
```

A record ID has the form `J-YYYYMMDD-NN`. Keep the journal file with the workspace artifacts. The journal adds context when you start a new session.

## Window title

Each container sets the pi terminal title. Use `NOUS_TITLE` to give each tab its own name:

```bash
podman run --rm -it \
  --env ENMAAS_BASE_URL \
  --env ENMAAS_API_KEY \
  --env NOUS_TITLE="nous | RHAII migration" \
  -v /path/to/workspace:/workspace:z \
  ghcr.io/adrianriobo/nous:latest
```

Without `NOUS_TITLE`, pi sets `π - <session name> - <cwd>`. The container working directory is constant, so every tab then shows `π - sandbox`.

Change the title during a session:

```text
/title RHAII migration      set the title for this session
/title                      show the current title source
/title reset                return to NOUS_TITLE or the pi default
```

The title needs a TTY. Use `podman run -t`. tmux shows the title only with `set -g set-titles on` and `set -g set-titles-string "#T"`.

The extension removes control characters from the value. Keep the value on one line.

pi writes its own title after the extension writes the custom title. The extension rewrites each title sequence that pi writes. The custom title therefore shows at startup, without `/reload`. The title stays after `/name`, `/reload`, and a session switch.

## Self review

The `self-review` extension adds one reminder when a run changes a file in a pull request repository and no `code_review` call ran. The reminder arrives at the last boundary, before the final answer. It tells the agent to review the diff, to fix the blocking findings, and to answer after that.

A repository opts in with a `.nous-self-review` file at its top level. Add the file to `.git/info/exclude` to keep it out of the pull request diff. Scratch work, documents, wiki and journal edits, and evaluation clones stay out of scope. They do not get a reminder.

The extension records a baseline at the start of each request: `git rev-parse HEAD` and `git status --porcelain`. A run is a change when the baseline differs at the end, or when `edit` or `write` succeeded. A dirty file from an earlier session is part of the baseline, so it does not start a reminder. The gate reads the marker at the end of the run. An untracked marker shows in `git status --porcelain` as a change, so add it to `.git/info/exclude`. An excluded marker then never starts a reminder by itself.

The reminder is not a hard block. Pi cannot stop the answer. The extension requests one continuation, and it does not repeat the reminder in the same run. A review is one check. It does not guarantee correct code. See [architecture](architecture.md#built-in-tools).

Set `NOUS_SELF_REVIEW=off` to disable the reminder everywhere. Set `NOUS_SELF_REVIEW=always` to restore the reminder for every directory. The default value is `auto`, which scopes the reminder to marked pull request repositories. A handler error writes one line to stderr and does not stop the run.

## Private certificate authority

Mount a CA bundle for Node.js connections to internal services:

```bash
-v /path/to/ca-bundle.crt:/run/secrets/ca-bundle.crt:ro,z
```

The entrypoint sets `NODE_EXTRA_CA_CERTS` when the bundle exists. An explicitly set `NODE_EXTRA_CA_CERTS` takes precedence.

## OpenShell

OpenShell runs the agent in a sandbox with an enforced egress policy. A plain Podman run does not apply the policy.

Use the helper script. It prepares the provider, the policy for your gateway, and the sandbox:

```bash
export ENMAAS_BASE_URL=https://your-gateway.example.com/v1
export ENMAAS_API_KEY=your-key
./scripts/nous-openshell.sh
```

OpenShell replaces the image entrypoint. The sandbox command is therefore `/usr/local/bin/entrypoint.sh`. The helper script sets this command.

The sandbox workspace is `/sandbox`. The journal is `/sandbox/journal.md`. The sandbox uploads the current folder to `/sandbox`.

See [OpenShell](openshell.md) for the setup, the options, the workspace upload, resume, extra network access, and troubleshooting.

## Local tests

`make integration` builds an image and runs it against the local mock EnMaaS server. It requires Podman and Node.js, but not a real EnMaaS key. See [CI](ci.md) for the test suite.
