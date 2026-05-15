# Plan: Full 3-call Grok disambig (Phase 14 — telemetry-gated)

## Required reading (open these before starting)

1. **Master plan (full context, all phases):**
   `/Users/lucienmount/.claude/plans/memoized-cuddling-abelson.md`
2. **Strategy doc (the why behind the rebuild):**
   `/Users/lucienmount/coding/Jink_Swift/docs/scanning_strategy_2026-05-15.md`
   — see "Near-term … 4. VLM as the disambig hero"
3. **Earlier handoff (prior state of the pipeline):**
   `/Users/lucienmount/coding/Jink_Swift/docs/scanning_pipeline_handoff.md`
4. **What's already shipped (do NOT redo):**
   `./session_summary.md`
5. **Conflict matrix + sibling docs:**
   `./README.md`

## Context

Strategy doc item 4 proposes splitting the current single Grok call into
three: structured JSON extraction + free-form scene description + a judge
call that picks from cone candidates. This triples Grok cost. We deferred
it because the **textual-evidence gate** (shipped in Phase 5 of the master
plan, `pipeline/match.py:_has_textual_evidence`) already handles the
high-value failure mode — "generic facade → confidently wrong" — by
downgrading picks whose reason doesn't cite readable marks to UNSURE.

**Only ship this phase if telemetry shows the gate is failing.**

## Trigger condition

Add a PostHog dashboard query for `grok_pick` distribution over the
**next 200 ambiguous scans** (any scan where the Grok trigger fired —
cluster within 15m OR bail OR show_picker). The distribution should
include: `null`, `UNSURE`, `A`/`B`/`C`, `GATED_GENERIC`, `DISABLED`.

**Ship Phase 14 when** `GATED_GENERIC` ratio exceeds ~30% of triggered
scans. That means the single-call Grok is articulating real evidence in
some cases but not all, and the gate is throwing away picks that more
structured prompting could have rescued.

If `UNSURE` dominates and `GATED_GENERIC` is rare, Phase 14 does NOT
help — Grok itself just can't see useful signal in those photos. Look
at `tap-to-pick.md` (Phase 13) instead.

## Architecture (if greenlit)

Replace the single `grok_vision_pick` call in `_try_grok_disambig`
(`backend/pipeline/match.py:340`) with three parallel calls + a judge:

```python
async def disambig_v2(photo, candidates):
    structured, semantic = await asyncio.gather(
        grok_extract_structured(photo),   # JSON: {address_visible, sign_text, ...}
        grok_describe_scene(photo),        # free-form 1-sentence description
    )
    return await grok_judge(
        photo=photo,
        candidates=candidates,
        structured=structured,
        semantic=semantic,
    )
```

**Files:**
- `backend/services/grok.py` — add `grok_extract_structured` and
  `grok_describe_scene` and `grok_judge`. Keep `grok_vision_pick` for
  rollback.
- `backend/pipeline/match.py` — replace `_try_grok_disambig` body with
  the 3-call flow. Wire `_has_textual_evidence` to read the `structured`
  payload directly (more reliable than parsing prose).
- Add env flag `PIPELINE_GROK_3CALL=true` so we can roll back without
  redeploying.

## Cost

Roughly 3× the current per-disambig Grok cost. Current is ~$0.005 per
ambiguous scan (input + output for `grok-4-1-fast-non-reasoning`). New
would be ~$0.015. If ambiguous scans are 30% of total and we do 1k
scans/day, that's $4.50/day vs $1.50/day. Justifiable only if accuracy
gain is real.

## Verification

1. Backend unit test for each new call: feed Consulate / 555 / 171
   photos to `grok_extract_structured` and assert that:
   - Consulate returns `{address_visible: "121", flags: ["BG","EU"], ...}`
   - 171 E 62 returns `{plaque_text: "One Seventy One", ...}`
   - 555 Park returns mostly nulls
2. Integration test on deployed endpoint with all three smoke photos.
   Compare to baseline accuracy.
3. A/B in production behind `PIPELINE_GROK_3CALL` env flag — measure
   `was_correct` rate from `confirmed_scans` flywheel over 2 weeks.

## Out of scope

- Switching Grok models (still `grok-4-1-fast-non-reasoning`).
- Replacing Grok with another VLM.
- Touching the lore-generation path (separate Grok call, leave it).
