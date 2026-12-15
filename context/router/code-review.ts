import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { execFileSync } from "child_process";
import { existsSync, realpathSync } from "fs";
import { dirname, resolve } from "path";

// ── code_review tool ──────────────────────────────────────────────────────────
// Runs Alibaba open-code-review (ocr) in delegate mode and returns its output.
//
// ocr requires a git repository. pi sessions run with cwd=/sandbox, which is
// not a repository, so the tool resolves the repository root itself:
//   1. the explicit `repo` parameter, when given
//   2. the directory of the first `files` entry
//   3. the process cwd
// Relative file paths resolve from the repository root. When nothing resolves
// to a repository, the tool returns an ocr error instead of failing silently.
//
// ocr is invoked with execFileSync (no shell) so file paths cannot be used
// for command injection. `preview` does not accept positional file paths —
// files are only passed to `rule`. With `from` set and no `files`, `rule`
// reviews the files that the branch changed relative to `from`.

type Spawn = (cmd: string, args: string[]) => string;

const spawn: Spawn = (cmd, args) =>
  execFileSync(cmd, args, { encoding: "utf8", maxBuffer: 10 * 1024 * 1024, timeout: 120_000 });

function git(cwd: string, args: string[]): string {
  return execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8", timeout: 10_000 }).trim();
}

// Resolve a directory to the top level of the enclosing git repository.
// Returns null when the directory is not inside a repository.
export function repoRoot(dir: string): string | null {
  try {
    return git(dir, ["rev-parse", "--show-toplevel"]);
  } catch {
    return null;
  }
}

export function resolveRepoRoot(cwd: string, repo?: string, files?: string[]): string | null {
  if (repo?.trim()) {
    const root = repoRoot(repo.trim());
    return root ? resolve(root) : null;
  }
  const firstFile = files?.find((f) => typeof f === "string" && f.trim());
  if (firstFile) {
    const abs = resolve(cwd, firstFile);
    const startDir = existsSync(abs) ? dirname(realpathSync(abs)) : dirname(abs);
    return repoRoot(startDir);
  }
  return repoRoot(cwd);
}

// Files changed relative to a base ref, like `git diff <base>` in the
// working tree: this covers the branch commits and uncommitted edits in one
// list. Untracked files are added separately (git diff does not list them).
export function changedFiles(root: string, from: string): string[] {
  try {
    const base = git(root, ["merge-base", from, "HEAD"]);
    const tracked = git(root, ["diff", "--name-only", base]);
    const untracked = git(root, ["ls-files", "--others", "--exclude-standard"]);
    const seen = new Set<string>();
    const out: string[] = [];
    for (const line of [...tracked.split("\n"), ...untracked.split("\n")]) {
      const file = line.trim();
      if (file && !seen.has(file)) {
        seen.add(file);
        out.push(file);
      }
    }
    return out;
  } catch {
    return [];
  }
}

export function buildArgs(mode: "rule" | "preview", root: string, from: string | undefined, files: string[]): string[] {
  const args = ["delegate", mode, "--repo", root];
  if (from?.trim()) args.push("--from", from.trim());
  if (mode === "rule") args.push(...files);
  return args;
}

function fail(text: string) {
  return { content: [{ type: "text" as const, text }], details: undefined };
}

export function registerCodeReviewTool(pi: ExtensionAPI) {
  pi.registerTool({
    name: "code_review",
    label: "Code Review",
    description: `Run Alibaba open-code-review (ocr) in delegate mode.
ocr analyses the target files with its rule engine and emits structured review
instructions for you to act on. After this tool returns, read the instructions
and perform the review using your other tools (read, bash, etc.).
The tool finds the git repository automatically (the directory of the first file,
or the process cwd); pass \`repo\` when pi runs outside the repository (for example /sandbox).
\`preview\` shows which files ocr would select; pass \`from\` (for example "main") to diff a branch.
With \`mode\` "rule", no files, and \`from\` set, the tool reviews the files the branch changed.`,
    parameters: {
      type: "object",
      properties: {
        files: {
          type: "array",
          items: { type: "string" },
          description: "File paths to review. Paths resolve from the repository root. Leave empty with 'from' set to review the files the branch changed.",
        },
        mode: {
          type: "string",
          enum: ["rule", "preview"],
          description: "'rule' performs the full review (default). 'preview' shows which files ocr would select without running the review.",
          default: "rule",
        },
        from: {
          type: "string",
          description: "Base ref for a branch diff, for example \"main\". Passed to ocr as --from.",
        },
        repo: {
          type: "string",
          description: "Absolute path to the git repository root. Use when pi runs outside the repository, for example /sandbox.",
        },
      },
      required: [],
    } as any,
    async execute(_id: string, params: any) {
      const files: string[] = (params.files ?? []).filter((f: unknown) => typeof f === "string" && f.trim());
      const mode: "rule" | "preview" = params.mode === "preview" ? "preview" : "rule";
      const from: string | undefined = typeof params.from === "string" && params.from.trim() ? params.from : undefined;
      // A leading dash makes git/ocr parse the value as a flag, not as data.
      if (from?.startsWith("-")) {
        return fail("ocr error:\ninvalid from: it must not start with \"-\".");
      }
      const bad = files.find((f) => f.startsWith("-"));
      if (bad) {
        return fail(`ocr error:\ninvalid file path "${bad}": file paths must not start with "-".`);
      }
      const cwd = process.cwd();
      const root = resolveRepoRoot(cwd, typeof params.repo === "string" ? params.repo : undefined, files);
      if (!root) {
        return fail("ocr error:\nno git repository found. Run pi from a git repository, pass repo (for example /workspace/<repo>), or pass files from inside one.");
      }
      let paths = files;
      if (mode === "rule" && paths.length === 0) {
        paths = from ? changedFiles(root, from) : [];
        if (paths.length === 0) {
          return fail(from
            ? `ocr error:\nno files changed between ${from} and HEAD.`
            : "ocr error:\nrule mode needs files. Call code_review with mode \"preview\" to see which files ocr would select, or pass files.");
        }
      }
      const args = buildArgs(mode, root, from, paths);
      try {
        const out = spawn("ocr", args);
        return { content: [{ type: "text" as const, text: String(out) }], details: undefined };
      } catch (err: any) {
        const msg = ((err.stdout ?? "") + (err.stderr ?? "")).trim() || err.message;
        return { content: [{ type: "text" as const, text: `ocr error:\n${msg}` }], details: undefined };
      }
    },
  } as any);
}
