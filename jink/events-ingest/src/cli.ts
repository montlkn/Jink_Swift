// Daily ingest runner (GitHub Actions default; also runs locally).
//
//   SUPABASE_URL=… SUPABASE_SERVICE_ROLE_KEY=… npx tsx src/cli.ts [flags]
//
//   --seed            upsert seed/venues.json + seed/sources.json first
//   --dry-run         fetch and parse, write nothing
//   --source <id>     only this source (repeatable)
//   --concurrency <n> parallel sources (default 6; hosts stay serialized)
//
// Exits non-zero only when the run itself fails (no DB, bad secrets). A
// single broken venue page is reported in event_sources.last_status and the
// summary, not as a failed job: one gallery redesign must not page anyone.

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { runAll, seed, type Env } from "./core";

const argv = process.argv.slice(2);
const flag = (name: string) => argv.includes(name);
const values = (name: string) => argv.flatMap((a, i) => (a === name && argv[i + 1] ? [argv[i + 1]] : []));

const env: Env = {
  SUPABASE_URL: process.env.SUPABASE_URL ?? "",
  SUPABASE_SERVICE_ROLE_KEY: process.env.SUPABASE_SERVICE_ROLE_KEY ?? "",
};
if (!env.SUPABASE_URL || !env.SUPABASE_SERVICE_ROLE_KEY) {
  console.error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set");
  process.exit(2);
}

const root = join(dirname(fileURLToPath(import.meta.url)), "..");

async function main() {
  const t0 = Date.now();
  if (flag("--seed")) {
    const venues = JSON.parse(readFileSync(join(root, "seed/venues.json"), "utf8"));
    const sources = JSON.parse(readFileSync(join(root, "seed/sources.json"), "utf8"));
    console.log("seed:", JSON.stringify(await seed(env, venues, sources)));
  }
  const only = values("--source");
  const reports = await runAll(env, {
    only: only.length ? only : undefined,
    dryRun: flag("--dry-run"),
    concurrency: Number(values("--concurrency")[0] ?? 6),
    log: (line) => console.log(line),
  });
  const ok = reports.filter((r) => r.status === "ok");
  const rows = ok.reduce((n, r) => n + r.count, 0);
  const failed = reports.filter((r) => r.status !== "ok");
  console.log(`\n${ok.length}/${reports.length} sources ok, ${rows} rows, ${((Date.now() - t0) / 1000).toFixed(0)}s`);
  if (failed.length) {
    console.log("failed:");
    for (const f of failed) console.log(`  ${f.id}: ${f.status}`);
  }
  // GitHub job summary, when running in Actions.
  const summary = process.env.GITHUB_STEP_SUMMARY;
  if (summary) {
    const { appendFileSync } = await import("node:fs");
    appendFileSync(summary, [
      `### Events ingest`, ``, `${ok.length}/${reports.length} sources ok, ${rows} rows`, ``,
      `| source | status | rows |`, `|---|---|---|`,
      ...reports.map((r) => `| ${r.id} | ${r.status.replace(/\|/g, "/").slice(0, 120)} | ${r.count} |`),
      ``,
    ].join("\n"));
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
