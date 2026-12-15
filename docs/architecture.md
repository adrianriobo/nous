# Architecture

nous extends [pi](https://github.com/earendil-works/pi) with an EnMaaS provider, a virtual model router, and tools. The extension lives in [`context/router/`](../context/router/).

## System overview

<p align="center">
  <img src="../assets/diagrams/system-overview.svg" alt="Diagram: the nous runtime contains the main session, the router, built-in tools, and subagent processes. External systems are the EnMaaS gateway, search and MCP servers, and Slack." width="100%"/>
</p>

A child uses its fixed model through EnMaaS. It does not use `router/auto`. A child and the main session share the filesystem, operating-system identity, and network policy. The child tool list is not a security sandbox.

OpenShell can apply a network policy around the runtime. A plain Podman run does not apply that policy. See [network boundary](#network-boundary).

## Model routing

The default session model is `router/auto`. At startup, nous queries the EnMaaS model list. It keeps the listed tier candidates and the locally pinned hosted models. If discovery fails, it uses the configured fallback tiers.

The router selects models from the discovered tiers. Automatic work starts on a hosted model. It uses a cheap model for trivial requests and after a step that can change files. For a nontrivial planning request, it uses GLM 5.3. A retry moves to the next hosted model.

Each candidate list is ordered by preference. The router takes the first available candidate. The router does not measure the difficulty of each request to choose between two hosted models. While the small model is available, every cheap request uses it. Change the order in [`enmaas.ts`](../context/router/enmaas.ts) to change the preference.

The configured tier order is:

1. Inkling 2 Small — hosted model. This is the small model.
2. GLM 5.3 — hosted model.
3. GPT 5.4 Mini — paid model.
4. GPT 6.1 Terra — paid model.

### Paid escalation

The router can escalate automatic work to a paid model. It does this in two cases. The first case is a very complex request. The second case is a retry after the router tried all hosted models. The router shows the escalation in its status line. Escalation needs no dialog, so it also works in print mode.

Set `NOUS_PAID_ESCALATION=off` to keep automatic routing on hosted models. In that mode, a very complex request stays on GLM 5.3, and an exhausted retry repeats the last hosted model. The default value is `auto`.

A manual selection can always use a paid model. A `high` thinking level selects the last tier. A `/model` selection uses the model that you choose. The advanced subagent keeps its own confirmation. Check gateway billing limits before you enable automatic escalation.

The hosted models are pinned because the gateway model list can omit them. For a new route, `low`, `medium`, and `high` thinking selections map to tier positions. The router passes thinking as `off` to the selected model. The catalog maps `off` to `reasoning_effort: "none"` for Inkling 2 Small, so pi sends the field on the wire instead of nothing. Without the map, pi sends no `reasoning_effort` and the gateway applies the model default, which thinks. `none` only conditions Inkling toward no reasoning. It is not a hard constraint: internal testing on 2026-12-15 measured 0 thinking tokens in a minority of runs, and the model thinks with a full pi system prompt and tools. Do not use Inkling 2 Small as a latency-critical classifier. GLM 5.3 is the most think-free hosted model with `none` (27 of 30 zero-reasoning runs on simple prompts at temperature 0, measured 2026-12-15). It is not a hard off: `none` maps to low reasoning, and reasoning prompts still think. GLM keeps thinking in the plan phase. A dedicated auto-mode safety classifier is under evaluation for this use case; until it ships, a non-thinking classifier on this gateway is best-effort, not guaranteed. Test this against the gateway before you rely on it for classification. The gateway provides the actual billing information; pi's catalog reports zero cost. The router uses the Responses API for OpenAI-family models. The hosted models use chat completions.

The router's phase and complexity decisions are heuristics. Trivial requests have fewer than 20 words and no matching technical keyword. A tool call that can change files can switch a continuation to the implementation phase. A shell command that only reads files does not switch the phase. The implementation phase keeps the small model for the rest of the user turn. A very complex request has at least 120 words and a design keyword, or at least 60 words and four file names. These rules do not guarantee the best model for every task. See [`model.ts`](../context/router/model.ts) and [`enmaas.ts`](../context/router/enmaas.ts) for the current rules and catalog.

## Subagents

The `subagent` tool starts a separate pi process for an explicitly requested task. Roles use fixed models and role-specific tools. The main session keeps `router/auto`. The advanced reviewer requires confirmation for each paid invocation.

A child shares the parent filesystem, operating-system identity, and network policy. Its tool list is not a security sandbox. See [subagents](subagents.md) for roles, limits, and credentials.

## Built-in tools

| Tool or integration | Purpose |
|---|---|
| `web_search` | Search DuckDuckGo Lite for current information. Network access must permit the endpoint. |
| `code_review` | Run Alibaba open-code-review in delegate mode. Review the resulting guidance against the source. The tool finds the git repository automatically (from the first file, or the process cwd); pass `repo` when pi's cwd is not a repository, for example /sandbox. `preview` lists the selected files; `rule` passes review guidance. With `from` set and no `files`, `rule` reviews the files the branch changed. ocr runs without a shell. |
| Wiki tools | Search or read a mounted wiki. Save source documents for a separate processor. See [wiki](wiki.md). |
| MCP discovery | Register tools from configured HTTP MCP servers. See [MCP servers](mcp.md). |
| rtk-oss | Compress supported shell command output before pi receives it. Savings depend on the command and output. |
| Session journal | Write each request and each tool call to `/workspace/journal.md`. Resume after a container restart. See [journal](journal.md). |
| Self review | Add one reminder at the last boundary when a run changes a file in a pull request repository and no review ran. A repository opts in with a `.nous-self-review` file at its top level. `NOUS_SELF_REVIEW=off` disables the reminder; `always` restores the old behavior everywhere. See [self review](running.md#self-review). |

The image also includes [`context/APPEND_SYSTEM.md`](../context/APPEND_SYSTEM.md). It provides common instructions for communication, work locations, wiki search, code review, self review, and the session journal. Task-specific instructions can add context.

## Network boundary

OpenShell policies restrict network access for the sandbox. The standard policy permits EnMaaS and GitHub. Separate examples permit DuckDuckGo or Slack. A Podman run alone does not apply a policy. Start a sandbox with `scripts/nous-openshell.sh`. See [OpenShell](openshell.md).
