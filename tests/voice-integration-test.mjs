// Integration test for the voice extension against a live pi process and the
// mock EnMaaS gateway. No microphone and no production gateway involved.
//
// Flow: spawn the mock EnMaaS server and pi in RPC mode with the voice
// extension loaded; wait for the extension to open its socket (created on
// session_start); inject one line through the socket — that is the only
// user message in the session; assert the mock's marker text streams back
// through pi and the session settles.
//
// In CI this runs inside the nous image (pi is on PATH there):
//   podman run --rm --network=host -v "$PWD:/workspace/nous:ro,z" \
//     nous:test -c 'node tests/voice-integration-test.mjs'
// Outside the image (where a developer's ~/.pi-creds wrapper may exist),
// point PI_BUNDLE at the pi bundle to bypass the wrapper:
//   PI_BUNDLE=/path/to/pi/bundle/cli.js node tests/voice-integration-test.mjs

import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createConnection } from "node:net";
import { rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const MOCK_PORT = "4017";
const MARKER = "integration-ack-7f3a";

function spawnPi(args, env) {
  const bundle = process.env.PI_BUNDLE;
  if (bundle) return spawn(process.execPath, [bundle, ...args], { env, stdio: ["pipe", "pipe", "pipe"] });
  return spawn("pi", args, { env, stdio: ["pipe", "pipe", "pipe"] });
}

test("voice extension injects a message into a live pi session against the mock gateway", { timeout: 90000 }, async () => {
  const sock = join(tmpdir(), `nous-voice-it-${process.pid}.sock`);
  rmSync(sock, { force: true });

  const mock = spawn(process.execPath, [join(ROOT, "tests", "mock-enmaas-server.mjs")], {
    env: { ...process.env, PORT: MOCK_PORT, MOCK_RESPONSE: MARKER },
    stdio: "ignore",
  });

  const env = {
    ...process.env,
    ENMAAS_BASE_URL: `http://127.0.0.1:${MOCK_PORT}/v1`,
    ENMAAS_API_KEY: "test-key",
    NOUS_VOICE_SOCKET: sock,
  };
  const child = spawnPi(
    ["--mode", "rpc", "--no-session", "-e", join(ROOT, "context", "voice", "index.ts")],
    env,
  );

  let out = "";
  let err = "";
  child.stdout.on("data", (chunk) => {
    out += chunk.toString();
  });
  child.stderr.on("data", (chunk) => {
    err += chunk.toString();
  });

  try {
    // The extension opens the socket on session_start; existence means
    // the runtime is up and action methods are callable.
    const deadline = Date.now() + 45_000;
    while (!existsSync(sock)) {
      if (Date.now() > deadline) {
        throw new Error(`socket never appeared.\nstderr:\n${err}`);
      }
      if (child.exitCode !== null) {
        throw new Error(`pi exited early with code ${child.exitCode}.\nstderr:\n${err}`);
      }
      await new Promise((resolve) => setTimeout(resolve, 100));
    }

    await new Promise((resolve, reject) => {
      const conn = createConnection(sock);
      conn.on("connect", () => {
        conn.write("integration test line\n");
        conn.end();
      });
      // The reply must be consumed: without a 'data' listener the socket
      // stays paused and 'end' never fires.
      conn.on("data", () => {});
      conn.on("end", resolve);
      conn.on("error", reject);
    });

    // The injected line is the only user message; the mock answers every
    // turn with MARKER. Wait for it to stream back through pi.
    const settle = Date.now() + 45_000;
    while (Date.now() < settle) {
      if (out.includes(MARKER) && out.includes("agent_settled")) break;
      if (child.exitCode !== null) break;
      await new Promise((resolve) => setTimeout(resolve, 100));
    }

    child.stdin.end();
    const code = await Promise.race([
      new Promise((resolve) => child.on("exit", resolve)),
      new Promise((resolve) => setTimeout(() => resolve(null), 10_000)),
    ]);

    assert.match(out, new RegExp(MARKER), `expected the mock's marker in pi output.\nstderr:\n${err}\nstdout tail:\n${out.slice(-3000)}`);
    assert.match(out, /agent_settled/, `expected agent_settled in pi output.\nstdout tail:\n${out.slice(-3000)}`);
    assert.equal(code, 0, `pi should exit cleanly on stdin close.\nstderr:\n${err}`);
  } finally {
    mock.kill();
    child.kill();
    rmSync(sock, { force: true });
  }
});
