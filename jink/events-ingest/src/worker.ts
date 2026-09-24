// Optional Cloudflare Worker wrapper around the ingest core.
//
// The default runner is GitHub Actions (.github/workflows/events-ingest.yml
// → src/cli.ts): one daily Node process with no per-invocation limits. A
// Worker on the FREE plan gets 10 ms CPU and 50 subrequests per invocation,
// which a full run (100+ page fetches and HTML parsing) exceeds; use this path
// only on Workers Paid, or with `?source=` to run a handful of sources.

import { runAll, type Env as CoreEnv } from "./core";

export interface Env extends CoreEnv {
  ADMIN_TOKEN?: string;
}

export default {
  async scheduled(_event: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(runAll(env).then((r) => console.log(JSON.stringify(r))));
  },

  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    if (url.pathname === "/health") return new Response("ok");
    if (url.pathname === "/run" && req.method === "POST") {
      const auth = req.headers.get("authorization") ?? "";
      if (!env.ADMIN_TOKEN || auth !== `Bearer ${env.ADMIN_TOKEN}`) {
        return new Response("unauthorized", { status: 401 });
      }
      const only = url.searchParams.getAll("source");
      return Response.json(await runAll(env, { only: only.length ? only : undefined }));
    }
    return new Response("not found", { status: 404 });
  },
};
