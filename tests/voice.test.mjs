import test from "node:test";
import assert from "node:assert/strict";
import { createConnection } from "node:net";
import { mkdtempSync, rmSync, existsSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// NOUS_VOICE_SOCKET must be set before the module is imported because the
// extension reads it at load time.
const dir = mkdtempSync(join(tmpdir(), "nous-voice-"));
process.env.NOUS_VOICE_SOCKET = join(dir, "voice.sock");

const { default: registerVoice, SOCKET_PATH, transcribeFile, detectRecorder } = await import("../context/voice/index.ts");

// Every rig registers a server on the same SOCKET_PATH. Track them so the
// after hook can close the listeners — otherwise the process never exits.
const rigs = [];

test.after(async () => {
  await Promise.all(rigs.map((rig) => rig.triggerShutdown()));
  rmSync(dir, { recursive: true, force: true });
});

// A fake pi: records sendUserMessage calls and registers commands/events.
function makePi() {
  const calls = [];
  const commands = {};
  const handlers = {};
  const rig = {
    calls,
    commands,
    handlers,
    fireEvent: (name, ...args) => handlers[name]?.(...args),
    triggerShutdown: () => handlers.session_shutdown?.(),
    pi: {
      sendUserMessage: (text, opts) => {
        calls.push({ text, opts });
      },
      registerCommand: (name, spec) => {
        commands[name] = spec;
      },
      on: (event, fn) => {
        handlers[event] = fn;
      },
    },
  };
  rigs.push(rig);
  return rig;
}

// The extension creates the socket on session_start (action methods are not
// callable while extensions load), so unit tests fire it explicitly.
async function startSession(rig) {
  await rig.fireEvent("session_start");
}

function sendLine(text) {
  return new Promise((resolve, reject) => {
    const conn = createConnection(SOCKET_PATH, () => {
      conn.write(text);
      conn.end();
    });
    let out = "";
    conn.on("data", (chunk) => {
      out += chunk.toString();
    });
    conn.on("end", () => resolve(out));
    conn.on("error", reject);
  });
}

test("socket receives a line and submits it as a user message", async () => {
  const rig = makePi();
  const { calls } = rig;
  registerVoice(rig.pi);
  await startSession(rig);

  const reply = await sendLine("review this diff\n");
  assert.equal(reply, "ok\n");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].text, "review this diff");
  assert.equal(calls[0].opts?.deliverAs, "followUp");
});

test("empty lines are rejected, not submitted", async () => {
  const rig = makePi();
  const { calls } = rig;
  registerVoice(rig.pi);
  await startSession(rig);

  const reply = await sendLine("   \n");
  assert.equal(reply, "empty\n");
  assert.equal(calls.length, 0);
});

test("a socket line is always queued with deliverAs followUp", async () => {
  const rig = makePi();
  const { calls } = rig;
  registerVoice(rig.pi);
  await startSession(rig);

  const reply = await sendLine("and then run the tests\n");
  assert.equal(reply, "ok\n");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].opts?.deliverAs, "followUp");
});

test("a stale socket file is replaced at startup", async () => {
  rmSync(SOCKET_PATH, { force: true });
  writeFileSync(SOCKET_PATH, "stale");
  const rig = makePi();
  const { calls } = rig;
  registerVoice(rig.pi);
  await startSession(rig);

  const reply = await sendLine("hello\n");
  assert.equal(reply, "ok\n");
});

test("session_shutdown closes the server and removes the socket", async () => {
  const rig = makePi();
  const { calls } = rig;
  registerVoice(rig.pi);
  await startSession(rig);

  assert.ok(existsSync(SOCKET_PATH));
  await rig.triggerShutdown();
  assert.equal(existsSync(SOCKET_PATH), false);
});

test("detectRecorder defaults to parec and honors NOUS_VOICE_RECORDER", () => {
  const rec = detectRecorder({});
  assert.equal(rec.cmd, "parec");
  assert.ok(rec.args.some((a) => a.startsWith("--record=")));
  const custom = detectRecorder({ NOUS_VOICE_RECORDER: "arecord -q -f S16_LE" });
  assert.equal(custom.cmd, "arecord");
  assert.deepEqual(custom.args, ["-q", "-f", "S16_LE"]);
});

async function mockSttServer(body) {
  const { createServer } = await import("node:http");
  return new Promise((resolve) => {
    const server = createServer((req, res) => {
      let data = "";
      req.on("data", (chunk) => (data += chunk));
      req.on("end", () => {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify(body));
      });
    });
    server.listen(0, "127.0.0.1", () => resolve(server));
  });
}

test("transcribeFile posts the wav to the endpoint and returns the text", async () => {
  const server = await mockSttServer({ text: "hello from stt" });
  const port = server.address().port;
  process.env.NOUS_VOICE_STT_URL = `http://127.0.0.1:${port}/audio/transcriptions`;
  try {
    writeFileSync(join(dir, "t.wav"), "fake wav bytes");
    const text = await transcribeFile(join(dir, "t.wav"));
    assert.equal(text, "hello from stt");
  } finally {
    delete process.env.NOUS_VOICE_STT_URL;
    server.close();
  }
});

test("/voice-file transcribes a wav and injects the text", async () => {
  const server = await mockSttServer({ text: "say hi" });
  const port = server.address().port;
  process.env.NOUS_VOICE_STT_URL = `http://127.0.0.1:${port}/audio/transcriptions`;
  try {
    const { pi, calls, commands } = makePi();
    registerVoice(pi);
    writeFileSync(join(dir, "f.wav"), "fake wav bytes");
    const ctx = { ui: { notify: () => {} } };
    await commands["voice-file"].handler(join(dir, "f.wav"), ctx);
    assert.equal(calls.length, 1);
    assert.equal(calls[0].text, "say hi");
  } finally {
    delete process.env.NOUS_VOICE_STT_URL;
    server.close();
  }
});

test("/voice toggles recording on and off and transcribes on stop", async () => {
  const server = await mockSttServer({ text: "toggle works" });
  const port = server.address().port;
  process.env.NOUS_VOICE_STT_URL = `http://127.0.0.1:${port}/audio/transcriptions`;
  process.env.NOUS_VOICE_RECORDER = "sleep 100";
  writeFileSync("/tmp/nous-voice-rec.wav", "fake wav bytes");
  try {
    const { pi, calls, commands } = makePi();
    registerVoice(pi);
    const ctx = { ui: { notify: () => {} } };
    await commands["voice"].handler("", ctx);
    await commands["voice"].handler("", ctx);
    assert.equal(calls.length, 1);
    assert.equal(calls[0].text, "toggle works");
  } finally {
    delete process.env.NOUS_VOICE_STT_URL;
    delete process.env.NOUS_VOICE_RECORDER;
    rmSync("/tmp/nous-voice-rec.wav", { force: true });
    server.close();
  }
});

test("a socket line starting with / is dispatched as a command (push-to-talk)", async () => {
  const rig = makePi();
  const { calls } = rig;
  registerVoice(rig.pi);
  await startSession(rig);

  const reply = await sendLine("/voice\n");
  assert.equal(reply, "command\n");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].text, "/voice");
  assert.equal(calls[0].opts?.expandPromptTemplates, true);
});

test("/voice-status reports the listening socket", async () => {
  const { pi, commands } = makePi();
  registerVoice(pi);

  const notifications = [];
  const ctx = {
    ui: {
      notify: (text) => notifications.push(text),
    },
  };
  await commands["voice-status"].handler("", ctx);
  assert.equal(notifications.length, 1);
  assert.match(notifications[0], /voice\.sock/);
});
