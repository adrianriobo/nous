# CI and tests

[`.github/workflows/ci.yaml`](../.github/workflows/ci.yaml) runs on pull requests to `main`, pushes to `main`, and version tags. Changes only to Markdown files or `docs/` do not start CI on pull requests or branch pushes. A mixed change starts CI. Version tags still start CI, regardless of the changed files.

The prep job computes the image tags once. Four parallel build jobs then build the four image targets: `nous`, `nous-productization`, `nous-oce`, and `nous-oce-productization`. Two Containerfiles define them: `Containerfile.nous` for the pi family and `Containerfile.nous-oce` for the OCE family. The build jobs run container structure tests on the base image and on the two `nous-oce` images, upload image artifacts for the other jobs, and push to GHCR on non-PR events. The shared skills-builder stage is byte-identical in both Containerfiles; `tests/check-containerfile-shared.sh` enforces that in the prep job. If branch protection requires these checks, a skipped workflow can leave them pending. Review required checks before you enable branch protection.

| Check | Purpose |
|---|---|
| Builds — 4 parallel jobs | Build the four images in parallel; check the base image and the two `nous-oce` images structure. |
| Policy Validation | Validate the OpenShell policies and the helper script. |
| Functional — Smoke Test | Run pi in the base image against a mock EnMaaS server. |
| Subagents — Model and Safety Tests | Test subagent roles and limits in the base image. |
| Router — Model Selection Tests | Test hosted routing, paid escalation, and retries in the base image. |
| Code Review — Tool Tests | Test the code_review tool repository resolution and argument handling in the base image. |
| Journal — Record and Resume Tests | Test journal records, status changes, and resume in the base image. |
| Self Review — Extension Tests | Test the one-reminder rule, the run baseline, the pull request repository scope, and the error guard in the base image. |
| Voice — Extension and Script Tests | Test the voice extension (socket injection, STT, command handling) and the host helper (record, transcribe, inject) with mocks. No microphone is needed. |
| Voice — Integration Test (mock EnMaaS) | Run the real extension inside the image against the mock gateway: inject through the socket, the agent answers, the session settles. No microphone is needed. |
| Title — Window Title Tests | Test `NOUS_TITLE` and the `/title` command in the base image. |
| MCP — Tool Discovery | Test MCP discovery with mock servers. |
| Skills — Productization Image | Check productization skills, base utilities, and selected tools. |
| OpenShell Egress Enforcement | Test allowed and blocked network access. |
| OpenShell — Helper Script | Run `scripts/nous-openshell.sh` against a local registry and a mock EnMaaS server. |
| Wiki — OKF 2.0 Integration | Test wiki search and ingestion. |

CI publishes the four images on pushes to `main` and version tags. The `nous-oce` image goes to `ghcr.io/<owner>/nous-oce` with the same tag rules as the base image. The `nous-oce-productization` image goes to `ghcr.io/<owner>/nous-oce-productization` with the productization tag scheme. CI also publishes PR-specific tags for pull requests from this repository. Fork pull requests do not push images. See [images](images.md#tags).

## OpenShell helper script test

The `openshell-helper` job runs the helper script against a local registry. It runs these steps:

1. Push the test image to `localhost:5000/nous:test`.
2. Start the mock EnMaaS server on the runner host.
3. Set `ENMAAS_BASE_URL` to `http://host.openshell.internal:4010/v1`.
4. Run the script with `--image`, `--tag`, `--workspace`, and `--task`.
5. Check the answer, the generated policy, and the upload in `/sandbox`.
6. Run the script again. It must start the existing sandbox.
7. Delete the sandbox.

The job uses a local OpenShell gateway. It does not connect to a cluster.

## Mock EnMaaS server

[`tests/mock-enmaas-server.mjs`](../tests/mock-enmaas-server.mjs) provides model discovery and streaming mock responses. The subagent tests also use a local mock Slack API. These tests do not require real service credentials. They do not establish the quality of model-generated summaries.

## Run tests locally

Run the router, subagent, journal, title, and self-review tests with a compatible Node.js and pi installation:

```bash
node --test tests/router.test.mjs
node --test --test-timeout=30000 tests/subagent.test.mjs
node --test tests/journal.test.mjs
node --test tests/title.test.mjs
node --test tests/self-review.test.mjs
node --test --test-timeout=30000 tests/code-review.test.mjs
```

Run `make integration` to build the image and exercise the mock gateway with Podman. `make test` runs the container structure tests against a built image. See [`Makefile`](../Makefile) for prerequisites and image tag defaults.

`ENMAAS_BASE_URL` is required for normal operation. For tests, point it at the mock server. For production, use the approved EnMaaS gateway URL.
