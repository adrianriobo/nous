// Voice input extension. Lets you SPEAK to nous.
//
// Two paths, one socket of contact:
//   /voice         — record from the microphone (see below), transcribe, send
//   /voice-file F  — transcribe an existing wav file, send (testing path)
// plus the unix socket listener for host-injected transcripts
// (scripts/nous-voice.sh), which works without any audio hardware in
// the container at all.
//
// Recording in the container uses the host's audio through the
// PipeWire/PulseAudio socket mounted at /run/pipewire (or /run/pulse).
// The host must run Linux with PipeWire or PulseAudio; the container
// needs matching uid (e.g. `podman run --userns=keep-id ...`).
//
// Transcription, in order of preference:
//   1. NOUS_VOICE_STT_URL — an OpenAI-compatible /audio/transcriptions
//      endpoint. The wav never leaves your network unless you point it
//      somewhere public.
//   2. whisper-cli (whisper.cpp) with the model at NOUS_VOICE_MODEL
//      (default /models/ggml-base.en.bin). Fully local.
//
// The socket listener and the recorder share one pipeline: transcribe,
// then pi.sendUserMessage(). When the agent is mid-turn, messages queue
// with deliverAs "followUp" instead of being rejected.

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { createServer, type Server } from "node:net";
import { chmodSync, existsSync, unlinkSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { execFileSync, spawn, type ChildProcess } from "node:child_process";

export const SOCKET_PATH = process.env.NOUS_VOICE_SOCKET ?? "/sandbox/.pi-voice.sock";
export const RECORD_PATH = process.env.NOUS_VOICE_RECORD_FILE ?? "/tmp/nous-voice-rec.wav";
export const MODEL_PATH = process.env.NOUS_VOICE_MODEL ?? "/models/ggml-base.en.bin";

// ── transcription ────────────────────────────────────────────────────────────

export async function transcribeFile(file: string): Promise<string> {
  const sttUrl = process.env.NOUS_VOICE_STT_URL;
  if (sttUrl) {
    const data = await readFile(file);
    const form = new FormData();
    form.append("file", new Blob([data], { type: "audio/wav" }), "voice.wav");
    form.append("model", process.env.NOUS_VOICE_STT_MODEL ?? "whisper-1");
    const headers: Record<string, string> = {};
    if (process.env.NOUS_VOICE_STT_KEY) headers.Authorization = `Bearer ${process.env.NOUS_VOICE_STT_KEY}`;
    const res = await fetch(sttUrl, { method: "POST", headers, body: form });
    if (!res.ok) throw new Error(`transcription endpoint answered ${res.status}`);
    const body = (await res.json()) as { text?: string };
    return (body.text ?? "").trim();
  }
  try {
    const out = execFileSync("whisper-cli", ["-m", MODEL_PATH, "-f", file, "-nt", "-np"], {
      encoding: "utf8",
      timeout: 120_000,
      maxBuffer: 10 * 1024 * 1024,
    });
    return out.split("\n").map((l) => l.trim()).filter(Boolean).join(" ");
  } catch {
    throw new Error(
      `no transcription available. Mount a model and install whisper-cli (set NOUS_VOICE_MODEL), ` +
        `or set NOUS_VOICE_STT_URL to an OpenAI-compatible /audio/transcriptions endpoint.`,
    );
  }
}

// ── recorder detection ───────────────────────────────────────────────────────

interface Recorder {
  cmd: string;
  args: string[];
}

export function detectRecorder(env: NodeJS.ProcessEnv = process.env): Recorder {
  const explicit = env.NOUS_VOICE_RECORDER;
  if (explicit?.trim()) {
    const [cmd, ...rest] = explicit.trim().split(/\s+/);
    return { cmd, args: rest };
  }
  // parec (pulseaudio-utils) is the most portable choice: it talks to the
  // PipeWire Pulse socket as well as to PulseAudio. --file-format=wav writes
  // a real RIFF header so the transcription step can read it.
  return { cmd: "parec", args: ["--record=" + RECORD_PATH, "--file-format=wav", "--rate=16000", "--channels=1", "--format=s16le"] };
}

// ── extension ────────────────────────────────────────────────────────────────

export default function registerVoice(pi: ExtensionAPI) {
  let server: Server | null = null;
  let recorder: ChildProcess | null = null;

  const reply = (conn: import("node:net").Socket, text: string) => {
    try {
      conn.end(text);
    } catch {
      // Gone already.
    }
  };

  const deliver = (text: string): string => {
    // A socket line that starts with "/" is dispatched as an extension
    // command (for example "/voice" from a host push-to-talk hotkey) —
    // expandPromptTemplates runs the command without an LLM turn.
    //
    // deliverAs "followUp" is always set: pi rejects sendUserMessage while
    // it is streaming ("Agent is already processing") and the bound API
    // reports failures only as extension errors, not exceptions. With
    // followUp the message starts a turn when the agent is idle and queues
    // after the current turn when it is not — the correct behavior for
    // voice input either way.
    const isCommand = text.startsWith("/");
    const options = {
      deliverAs: "followUp" as const,
      ...(isCommand ? { expandPromptTemplates: true } : {}),
    };
    try {
      pi.sendUserMessage(text, options);
      return isCommand ? "command" : "ok";
    } catch (error) {
      return `error: ${(error as Error).message}`;
    }
  };

  const transcribeAndSend = async (file: string, ctx?: { ui?: { notify?: (t: string, l?: string) => void } }) => {
    try {
      const text = await transcribeFile(file);
      if (!text) {
        ctx?.ui?.notify?.("voice: empty transcript", "warning");
        return false;
      }
      const result = deliver(text);
      ctx?.ui?.notify?.(`voice: ${text.length} chars → ${result}`, "info");
      return true;
    } catch (error) {
      ctx?.ui?.notify?.(`voice: ${(error as Error).message}`, "error");
      return false;
    }
  };

  // ── unix socket listener (host helper path) ───────────────────────────────
  // The socket is created on session_start, not at registration time: action
  // methods like sendUserMessage are rejected with "Extension runtime not
  // initialized" during extension loading, so the host helper must not be
  // able to connect before the session is ready.
  const startSocketServer = () => {
    if (server) return;
    try {
      if (existsSync(SOCKET_PATH)) unlinkSync(SOCKET_PATH);

      server = createServer((conn) => {
        let buf = "";
        conn.on("data", (chunk) => {
          buf += chunk.toString();
          if (buf.length > 1_048_576) conn.destroy();
        });
        conn.on("end", () => {
          const text = buf.trim();
          if (!text) return reply(conn, "empty\n");
          reply(conn, `${deliver(text)}\n`);
        });
        conn.on("error", () => {});
      });

      server.on("error", () => {
        server = null;
      });

      server.listen(SOCKET_PATH, () => {
        try {
          chmodSync(SOCKET_PATH, 0o600);
        } catch {
          // Best effort.
        }
      });
    } catch {
      // Socket unavailable. /voice-status reports it; /voice still works.
    }
  };

  pi.on("session_start", async () => {
    startSocketServer();
  });

  // ── /voice — toggle recording ─────────────────────────────────────────────
  pi.registerCommand("voice", {
    description: "Toggle microphone recording; transcribe and send when stopped",
    handler: async (_args, ctx) => {
      if (recorder) {
        const child = recorder;
        recorder = null;
        await new Promise<void>((resolve) => {
          child.once("exit", () => resolve());
          child.kill("SIGINT");
          // Do not wait forever for a wedged recorder.
          setTimeout(() => resolve(), 3000).unref();
        });
        await transcribeAndSend(RECORD_PATH, ctx);
        return;
      }
      const rec = detectRecorder();
      try {
        recorder = spawn(rec.cmd, rec.args, { stdio: "ignore" });
        recorder.on("error", (err) => {
          recorder = null;
          ctx.ui.notify(`voice: recorder failed: ${err.message} (is the audio socket mounted? see docs/voice.md)`, "error");
        });
        ctx.ui.notify("voice: recording… /voice again to stop", "info");
      } catch (error) {
        recorder = null;
        ctx.ui.notify(`voice: cannot start ${rec.cmd}: ${(error as Error).message}`, "error");
      }
    },
  });

  // ── /voice-file — transcribe an existing wav (testing path) ───────────────
  pi.registerCommand("voice-file", {
    description: "Transcribe a wav file and send it as a message (e.g. /voice-file /tmp/a.wav)",
    handler: async (args, ctx) => {
      const file = String(args ?? "").trim();
      if (!file) {
        ctx.ui.notify("voice-file: usage: /voice-file <path.wav>", "warning");
        return;
      }
      if (!existsSync(file)) {
        ctx.ui.notify(`voice-file: no such file: ${file}`, "error");
        return;
      }
      await transcribeAndSend(file, ctx);
    },
  });

  // ── /voice-status — show socket and recorder state ───────────────────────
  pi.registerCommand("voice-status", {
    description: "Show the voice input status",
    handler: async (_args, ctx) => {
      const socketState = server?.listening ? `socket ${SOCKET_PATH} (listening)` : `socket ${SOCKET_PATH} (not listening)`;
      const recorderState = recorder ? "recording" : "idle";
      ctx.ui.notify(`voice: ${recorderState}; ${socketState}`, "info");
    },
  });

  pi.on("session_shutdown", async () => {
    if (recorder) {
      try {
        recorder.kill("SIGINT");
      } catch {
        // Ignore.
      }
      recorder = null;
    }
    try {
      server?.close();
    } catch {
      // Ignore.
    }
    try {
      if (existsSync(SOCKET_PATH)) unlinkSync(SOCKET_PATH);
    } catch {
      // Ignore.
    }
  });
}
