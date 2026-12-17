// Self-review helpers. The extension asks for one code review when a run
// changes a file in a repository where we create pull requests. These
// functions hold no pi state, so the tests call them directly. The Git
// snapshot is the truth for a change. A tool call is a second signal,
// because edit and write also work outside a repository.

import { execFileSync } from "child_process";
import { existsSync } from "fs";
import { join } from "path";

export const MODE_VARIABLE = "NOUS_SELF_REVIEW";
export const PR_REPO_MARKER = ".nous-self-review";
export const REMINDER_TYPE = "nous-self-review";

export const REMINDER_TEXT = [
  "The run changed files in a pull request repository and no review ran.",
  "Run the self-review now.",
  "Use repo-relative paths.",
  "Fix the blocking findings.",
  "Then answer.",
].join(" ");

/** Git state at one moment. `head` is empty in a repository with no commit. */
export interface Snapshot {
  head: string;
  status: string;
}

/** State of one run: the baseline, the change signals, and the review. */
export interface RunState {
  baseline: Snapshot | null;
  changed: boolean;
  reviewed: boolean;
  reminded: boolean;
}

/**
 * Review scope from the environment.
 * - `off`: no reminder, not even in a pull request repository.
 * - `always`: reminder in every directory (the old behavior).
 * - `auto` (default): reminder only in a git repository that carries the
 *   PR_REPO_MARKER file at its top level. That file marks a repository in
 *   which we create pull requests. Add it to `.git/info/exclude` to keep it
 *   out of the pull request diff.
 */
export function reviewMode(env: Record<string, string | undefined> = process.env): string {
  const value = String(env?.[MODE_VARIABLE] ?? "").trim().toLowerCase();
  if (value === "off" || value === "always") return value;
  return "auto";
}

/** Top level of the git working tree that contains `cwd`, or null outside a repository. */
export function repoToplevel(cwd: string): string | null {
  try {
    return execFileSync("git", ["rev-parse", "--show-toplevel"], {
      cwd,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
      timeout: 5000,
    }).trim();
  } catch {
    return null;
  }
}

/** True when `cwd` is in a git repository marked for pull request review. */
export function isPrReviewRepo(cwd: string): boolean {
  const top = repoToplevel(cwd);
  if (!top) return false;
  return existsSync(join(top, PR_REPO_MARKER));
}

/** True when a review applies to the current directory. */
export function reviewEnabled(
  env: Record<string, string | undefined> = process.env,
  cwd: string = process.cwd(),
): boolean {
  const mode = reviewMode(env);
  if (mode === "off") return false;
  if (mode === "always") return true;
  return isPrReviewRepo(cwd);
}

/** Read HEAD and the working tree. Return null outside a Git repository. */
export function readSnapshot(cwd: string): Snapshot | null {
  const run = (args: string[]) =>
    execFileSync("git", args, {
      cwd,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
      timeout: 5000,
    }).trim();
  try {
    const status = run(["status", "--porcelain"]);
    let head = "";
    try {
      head = run(["rev-parse", "HEAD"]);
    } catch {
      head = "";
    }
    return { head, status };
  } catch {
    return null;
  }
}

/** Start a run with the baseline that the `input` hook recorded. */
export function startRun(baseline: Snapshot | null): RunState {
  return { baseline, changed: false, reviewed: false, reminded: false };
}

export function recordChange(state: RunState): RunState {
  return state.changed ? state : { ...state, changed: true };
}

export function recordReview(state: RunState): RunState {
  return state.reviewed ? state : { ...state, reviewed: true };
}

export function markReminded(state: RunState): RunState {
  return state.reminded ? state : { ...state, reminded: true };
}

/** True when HEAD or the working tree moved since the run started. */
export function snapshotChanged(baseline: Snapshot | null, current: Snapshot | null): boolean {
  if (!baseline || !current) return false;
  return baseline.head !== current.head || baseline.status !== current.status;
}

/** True when the run stopped changing files. A dirty baseline is not a change. */
export function needsReminder(state: RunState, current: Snapshot | null): boolean {
  if (state.reminded || state.reviewed) return false;
  return state.changed || snapshotChanged(state.baseline, current);
}

// A shell command that changes a file. This is a hint only: `git status` is
// the truth inside a repository. The list stays short to limit false alarms.
const MUTATING_COMMANDS: RegExp[] = [
  /\bsed\s+-i/,
  /\bperl\s+-i/,
  /\btee\s/,
  /\btruncate\s/,
  /\bdd\s/,
  /\bpatch\s/,
  /\binstall\s/,
  /\bchmod\s/,
  /\bchown\s/,
  /\brm\s/,
  /\bmv\s/,
  /\bcp\s/,
  /\bmkdir\s/,
  /\btouch\s/,
  /\bln\s/,
  /\bgit\s+(?:apply|am|commit|checkout|restore|reset|merge|rebase|stash|cherry-pick)\b/,
];

export function looksMutating(command: unknown): boolean {
  const text = String(command ?? "");
  return MUTATING_COMMANDS.some((pattern) => pattern.test(text));
}
