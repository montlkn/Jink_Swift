#!/usr/bin/env node
// Appends commits new since the last recorded SHA to docs/changelog-state.json.
// Run by .github/workflows/changelog.yml on every push to master. Records raw
// commit data only (sha/date/subject) -- turning that into the plain-language
// changelog entries in docs/CHANGELOG.md and the published artifact is a
// separate, LLM-driven step (see docs/CHANGELOG.md's header).

const { execFileSync } = require("child_process");
const fs = require("fs");
const path = require("path");

const STATE_PATH = path.join(__dirname, "..", "docs", "changelog-state.json");

function readState() {
  if (!fs.existsSync(STATE_PATH)) {
    throw new Error(`Missing ${STATE_PATH}. Seed it with {"lastSha": "<sha>", "commits": []} first.`);
  }
  return JSON.parse(fs.readFileSync(STATE_PATH, "utf8"));
}

function gitLog(sinceSha) {
  const range = sinceSha ? `${sinceSha}..HEAD` : "HEAD";
  const out = execFileSync(
    "git",
    ["log", range, "--no-merges", "--date=format:%Y-%m-%d", "--pretty=format:%H%x09%ad%x09%s"],
    { encoding: "utf8" }
  ).trim();
  if (!out) return [];
  return out
    .split("\n")
    .map((line) => {
      const [sha, date, ...rest] = line.split("\t");
      return { sha, date, subject: rest.join("\t") };
    })
    .filter((c) => !c.subject.includes("[skip changelog]"))
    .reverse(); // oldest first, matches how docs/CHANGELOG.md reads
}

function currentHeadSha() {
  return execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
}

const state = readState();
const newCommits = gitLog(state.lastSha);

if (newCommits.length === 0) {
  console.log("No new commits since", state.lastSha);
  process.exit(0);
}

state.commits = [...(state.commits || []), ...newCommits];
state.lastSha = currentHeadSha();

fs.writeFileSync(STATE_PATH, JSON.stringify(state, null, 2) + "\n");
console.log(`Recorded ${newCommits.length} new commit(s). lastSha is now ${state.lastSha}.`);
