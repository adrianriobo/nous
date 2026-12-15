import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "child_process";
import { mkdtempSync, writeFileSync, mkdirSync, rmSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";
import { repoRoot, resolveRepoRoot, changedFiles, buildArgs, registerCodeReviewTool } from "../context/router/code-review.ts";

function git(cwd, args) {
  return execFileSync("git", args, {
    cwd,
    encoding: "utf8",
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: "test",
      GIT_AUTHOR_EMAIL: "test@example.com",
      GIT_COMMITTER_NAME: "test",
      GIT_COMMITTER_EMAIL: "test@example.com",
    },
  }).trim();
}

function makeRepo() {
  const dir = mkdtempSync(join(tmpdir(), "nous-code-review-"));
  git(dir, ["init", "-b", "main"]);
  writeFileSync(join(dir, "base.txt"), "base\n");
  git(dir, ["add", "."]);
  git(dir, ["commit", "-m", "base"]);
  return dir;
}

test("repoRoot resolves the top level of a git repository", () => {
  const dir = makeRepo();
  try {
    assert.equal(repoRoot(dir), dir);
    mkdirSync(join(dir, "sub", "deep"), { recursive: true });
    assert.equal(repoRoot(join(dir, "sub", "deep")), dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("repoRoot returns null outside a repository", () => {
  const dir = mkdtempSync(join(tmpdir(), "nous-not-a-repo-"));
  try {
    assert.equal(repoRoot(dir), null);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("resolveRepoRoot prefers an explicit repo and rejects a bad one", () => {
  const dir = makeRepo();
  const bad = mkdtempSync(join(tmpdir(), "nous-bad-repo-"));
  try {
    assert.equal(resolveRepoRoot("/nowhere", dir), dir);
    assert.equal(resolveRepoRoot("/nowhere", bad), null);
  } finally {
    rmSync(dir, { recursive: true, force: true });
    rmSync(bad, { recursive: true, force: true });
  }
});

test("resolveRepoRoot finds the repository from a file path", () => {
  const dir = makeRepo();
  try {
    assert.equal(resolveRepoRoot("/nowhere", undefined, ["base.txt"]), null);
    assert.equal(resolveRepoRoot("/nowhere", undefined, [join(dir, "base.txt")]), dir);
    assert.equal(resolveRepoRoot("/nowhere", undefined, ["sub/missing.txt"]), null);
    assert.equal(resolveRepoRoot(dir), dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("changedFiles lists the files the branch changed", () => {
  const dir = makeRepo();
  try {
    git(dir, ["checkout", "-b", "feature"]);
    writeFileSync(join(dir, "new.txt"), "new\n");
    writeFileSync(join(dir, "base.txt"), "changed\n");
    git(dir, ["add", "."]);
    git(dir, ["commit", "-m", "work"]);
    assert.deepEqual(changedFiles(dir, "main").sort(), ["base.txt", "new.txt"]);
    writeFileSync(join(dir, "wip.txt"), "work in progress\n");
    assert.deepEqual(changedFiles(dir, "main").sort(), ["base.txt", "new.txt", "wip.txt"]);
    assert.deepEqual(changedFiles(dir, "does-not-exist"), []);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("execute rejects leading-dash inputs before touching ocr", async () => {
  let tool;
  registerCodeReviewTool({ registerTool: (value) => { tool = value; } });
  const badFile = await tool.execute("id", { mode: "rule", files: ["--format"] });
  assert.match(badFile.content[0].text, /must not start with "-"/);
  const badFrom = await tool.execute("id", { mode: "rule", from: "--cached", files: ["x.ts"] });
  assert.match(badFrom.content[0].text, /invalid from/);
});

test("buildArgs does not pass file paths to preview and keeps them for rule", () => {
  assert.deepEqual(buildArgs("preview", "/repo", undefined, ["a.ts", "b.ts"]), ["delegate", "preview", "--repo", "/repo"]);
  assert.deepEqual(buildArgs("preview", "/repo", "main", []), ["delegate", "preview", "--repo", "/repo", "--from", "main"]);
  assert.deepEqual(buildArgs("rule", "/repo", undefined, ["a.ts"]), ["delegate", "rule", "--repo", "/repo", "a.ts"]);
  assert.deepEqual(buildArgs("rule", "/repo", "main", ["a.ts", "b.ts"]), ["delegate", "rule", "--repo", "/repo", "--from", "main", "a.ts", "b.ts"]);
});
