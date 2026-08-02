# Phase 4.1 — Fragment Cards (Passages rebuild)

Rebuild `SavedConversationsView` so the user's saved conversations read as Benjaminian fragments — each card carrying one pulled quote, the building name, neighborhood, date — stitched into sections by neighborhood. Replaces the current flat list-row UI.

This is the next workstream after Phase 4.3 orb memory shipped. Pick up here in a new session.

---

## Context — what's already live (do not re-do)

- `saved_conversations` table on **main** DB now carries a `bin text` column + `idx_saved_conversations_user_bin` partial index (Phase 4.3, `supabase/main_saved_conversations_bin.sql` already applied).
- New saves go through `AskMoreSheet.saveConversation(upTo:)` (line ~402) which writes `bin` when `context.bin` is non-nil (only `.fullBuilding` carries one).
- `SavedConversation` model has `bin: String?` field decoded from the row.
- Phase 4.3 orb memory uses `GrokContext.priorConversations(forBin:userId:)` to read recent saves and inject them as a system prompt. Don't break this — the memory reader keys on `bin`.

---

## Decisions locked

- **Pull-quote** generated **on save**, cached in a new `pull_quote text` column. One Grok call per save action (~80 tokens). Card renders instantly afterward.
- **Neighborhood** reverse-geocoded **on save**, cached in a new `neighborhood text` column. Reuses `GrokContext.reverseGeocodeNeighborhood(lat:lng:)`.
- **Backfill all legacy rows** on next launch — for every row where `pull_quote IS NULL`, generate quote + geocode neighborhood, then write back. Background-priority `Task`, throttled.

---

## Workstream

### A1. SQL migration

**File:** `supabase/main_saved_conversations_fragments.sql` (new)

```sql
ALTER TABLE saved_conversations
  ADD COLUMN IF NOT EXISTS pull_quote text,
  ADD COLUMN IF NOT EXISTS neighborhood text;
```

Run on **main** DB. Idempotent. Existing rows = NULL on both, backfill handles them.

### A2. Model field updates

**File:** `jink/JinkApp/Models/SavedConversation.swift`

Add:
```swift
let pullQuote: String?
let neighborhood: String?
```

And to `CodingKeys`:
```swift
case pullQuote = "pull_quote"
case neighborhood
```

### A3. On-save pull-quote generator

**File:** `jink/JinkApp/Services/PullQuoteService.swift` (new, ~60 lines)

```swift
enum PullQuoteService {
    /// Extract a single evocative line from an assistant answer for use as
    /// a fragment-card pull quote. Uses GrokService.generate with a tight
    /// system prompt. Returns nil on failure — callers fall back to a
    /// heuristic excerpt of the first sentence.
    static func extract(from answer: String) async -> String? {
        let prompt = """
        From the following architectural lore answer, pull a SINGLE evocative \
        line — verbatim or near-verbatim — that would work as a pull quote on \
        a card. Maximum 120 characters. Prefer concrete imagery, named people, \
        or a striking turn of phrase over generic summary. No quotation marks \
        in your reply. Just the line itself.

        Answer:
        \(answer.prefix(1500))
        """
        guard let raw = await GrokService.generate(
            prompt: prompt, maxTokens: 60, temperature: 0.3
        ) else { return nil }
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'""''"))
        guard cleaned.count >= 20, cleaned.count <= 200 else { return nil }
        return cleaned
    }

    /// Heuristic fallback when the LLM call fails — first sentence of the
    /// answer, capped at 140 chars.
    static func heuristic(from answer: String) -> String? {
        let stripped = answer.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
        let firstSentence = stripped.split(separator: ".").first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let s = firstSentence, s.count >= 20 else { return nil }
        return String(s.prefix(140))
    }
}
```

### A4. Hook into save path

**File:** `jink/JinkApp/DesignSystem/AskMoreSheet.swift` (around line 402, `saveConversation(upTo:)`)

Currently:
```swift
let row = SavedConversationRow(
    user_id: userId,
    context_title: context.title,
    context_subtitle: context.subtitle,
    context_type: context.contextType,
    bin: context.bin,
    messages: msgs
)
```

After: extract the most recent assistant message, generate pull-quote + neighborhood in parallel before the insert.

```swift
let assistantAnswer = segment.last(where: { $0.role == .assistant })?.text ?? ""
Task {
    async let quoteTask = PullQuoteService.extract(from: assistantAnswer)
    async let neighborhoodTask: String? = {
        if case .fullBuilding(let building, _) = context,
           let lat = building.latitude, let lng = building.longitude {
            return await GrokContext.reverseGeocodeNeighborhood(lat: lat, lng: lng)
        }
        return nil
    }()
    let pullQuote = await quoteTask ?? PullQuoteService.heuristic(from: assistantAnswer)
    let neighborhood = await neighborhoodTask

    let row = SavedConversationRow(
        user_id: userId,
        context_title: context.title,
        context_subtitle: context.subtitle,
        context_type: context.contextType,
        bin: context.bin,
        pull_quote: pullQuote,
        neighborhood: neighborhood,
        messages: msgs
    )
    try? await SupabaseService.shared.client
        .from("saved_conversations")
        .insert(row)
        .execute()
}
```

Update `SavedConversationRow` struct accordingly.

### A5. Backfill on launch

**File:** `jink/JinkApp/Services/SavedConversationBackfillService.swift` (new, ~50 lines)

```swift
enum SavedConversationBackfillService {
    /// Run once per cold launch for the logged-in user. Cheap when there are
    /// no rows to fill (single SELECT).
    static func run(userId: String) async {
        struct LegacyRow: Decodable {
            let id: UUID
            let bin: String?
            let messages: [[String: String]]
        }
        let rows: [LegacyRow]?
        do {
            rows = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select("id, bin, messages")
                .eq("user_id", value: userId)
                .is("pull_quote", value: nil)
                .limit(50)
                .execute().value
        } catch { return }
        guard let rows, !rows.isEmpty else { return }

        for row in rows {
            let lastAssistant = row.messages.reversed().first(where: { $0["role"] == "assistant" })?["content"] ?? ""
            guard !lastAssistant.isEmpty else { continue }
            let quote = await PullQuoteService.extract(from: lastAssistant)
                ?? PullQuoteService.heuristic(from: lastAssistant)

            // Neighborhood lookup needs lat/lng. The legacy row doesn't carry
            // them — fetch from buildings DB by BIN if we have one.
            var neighborhood: String? = nil
            if let bin = row.bin {
                if let coord = await fetchCoord(forBin: bin) {
                    neighborhood = await GrokContext.reverseGeocodeNeighborhood(
                        lat: coord.lat, lng: coord.lng
                    )
                }
            }

            struct Update: Encodable {
                let pull_quote: String?
                let neighborhood: String?
            }
            _ = try? await SupabaseService.shared.client
                .from("saved_conversations")
                .update(Update(pull_quote: quote, neighborhood: neighborhood))
                .eq("id", value: row.id)
                .execute()

            // Light throttle so we don't fan out 50 Grok calls in parallel.
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private static func fetchCoord(forBin bin: String) async -> (lat: Double, lng: Double)? {
        struct Row: Decodable { let geocoded_lat: String?; let geocoded_lng: String? }
        let rows: [Row]? = try? await SupabaseService.shared.buildingsClient
            .from("buildings_full_merge_scanning")
            .select("geocoded_lat, geocoded_lng")
            .eq("bin", value: bin)
            .limit(1)
            .execute().value
        guard let r = rows?.first, let lat = Double(r.geocoded_lat ?? ""), let lng = Double(r.geocoded_lng ?? "") else { return nil }
        return (lat, lng)
    }
}
```

Trigger from `JinkApp.swift` or `AppState.listenForAuthChanges` after `isLoggedIn` flips true:
```swift
if let userId = currentUser?.id.uuidString {
    Task.detached(priority: .background) {
        await SavedConversationBackfillService.run(userId: userId)
    }
}
```

### A6. Fragment card view

**File:** `jink/JinkApp/Features/Passport/SavedConversationsView.swift` (rewrite, ~150 lines)

Replace the `List`-of-`NavigationLink`-rows with a vertically scrolled `LazyVStack` grouped by neighborhood.

**Section grouping:**
```swift
private var grouped: [(neighborhood: String, conversations: [SavedConversation])] {
    let byNeighborhood = Dictionary(grouping: conversations) {
        $0.neighborhood?.isEmpty == false ? $0.neighborhood! : "Other"
    }
    return byNeighborhood
        .sorted { $0.value.first?.createdAt ?? .distantPast > $1.value.first?.createdAt ?? .distantPast }
        .map { ($0.key, $0.value) }
}
```

**Section header:** `"Your \(neighborhood) fragments"` in `.appCaptionBold`, uppercase, secondary tint.

**Fragment card layout** (one struct, ~60 lines):
```
┌────────────────────────────────────────┐
│ ❝ pull quote runs here, two lines max  │
│   trailing the italic mark            │
│                                        │
│ ST MARK'S CHURCH                       │
│ East Village · Mar 12                  │
└────────────────────────────────────────┘
```

- Card background: `.regularMaterial`, 14pt corner radius, 0.5pt primary-opacity-0.08 stroke.
- Pull quote: `.appBody.italic()`, primary color, line limit 3.
- Building name: `.appCaptionBold`, uppercase, accent color.
- Meta line: `.appMonospacedCaption(size: 10)`, secondary, format `"\(neighborhood) · \(date short)"`.
- Tap → navigates to existing `SavedConversationDetailView(conversation:)`.
- Long-press → context menu with Delete (replaces swipe-to-delete since we're off List).

**Fallback for legacy rows pre-backfill:**
- `pullQuote == nil` → render `PullQuoteService.heuristic` from the last assistant message inline (computed in view, no LLM call)
- `neighborhood == nil` → grouped under "Other"

### A7. PassportView entry point

No change needed — the `SavedConversationsView` is already wired into `PassportView`'s "Passages" section. The header label might want a small tweak to call them "Passages" everywhere if it's not already (notes mention the rename). Audit and fix.

### A8. Verify

1. Run `supabase/main_saved_conversations_fragments.sql` on **main** DB.
2. Build: `xcodebuild -project jink/jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`
3. Open a building you've never chatted about. Ask Kit a question. Tap Save on the answer. Confirm:
   - DB row has non-null `pull_quote` and `neighborhood` within ~3s.
   - Passport → Passages shows the new card under "Your <neighborhood> fragments".
4. Re-launch the app. Backfill runs in background. Older saved conversations (the legacy ones) gradually fill in their quote + neighborhood. Pull-to-refresh the Passages view to see them resort.
5. Long-press a card → Delete works.
6. Tap a card → SavedConversationDetailView opens with the full chat thread.

---

## Critical files

**New:**
- `supabase/main_saved_conversations_fragments.sql` — schema
- `jink/JinkApp/Services/PullQuoteService.swift` — quote extractor
- `jink/JinkApp/Services/SavedConversationBackfillService.swift` — legacy filler

**Modified:**
- `jink/JinkApp/Models/SavedConversation.swift` — add `pullQuote`, `neighborhood`
- `jink/JinkApp/DesignSystem/AskMoreSheet.swift` — `saveConversation`, `SavedConversationRow` struct (around line 402, ~440)
- `jink/JinkApp/Features/Passport/SavedConversationsView.swift` — full rewrite
- `jink/JinkApp/App/AppState.swift` or `JinkApp.swift` — backfill trigger after login

## Existing utilities to reuse

- `GrokService.generate(prompt:, maxTokens:, temperature:)` — for the quote extractor
- `GrokContext.reverseGeocodeNeighborhood(lat:lng:)` — for the neighborhood field
- `SupabaseService.shared.client` (main) for saved_conversations
- `SupabaseService.shared.buildingsClient` for the BIN → lat/lng lookup in backfill
- `SavedConversationDetailView` — keep as-is; cards navigate into it unchanged
- `TerminalHeader` for screen chrome

## Ops to ship

1. Run `supabase/main_saved_conversations_fragments.sql` on **main** DB. (Idempotent.)
2. No other migrations.

## Risks / gotchas

- **Grok quote-extractor latency.** Save action UX must not block on the LLM call — fire-and-forget. The DB insert happens after the quote returns but the AskMoreSheet shows "Saved" immediately on tap; the row appears in Passages on next view.
- **Backfill cost.** 50 rows × ~$0.0001/call = ~$0.005. Capped at 50/launch to bound cost — if the user has >50 legacy rows, two launches will finish them.
- **Heuristic fallback prose.** If Grok refuses or times out, the heuristic returns the first sentence. Not as evocative but never empty.
- **Neighborhood == nil grouping.** Map-pin and non-building chats won't have a neighborhood — bucket them under "Other" rather than dropping them.
- **`saved_conversations.bin` column already exists** (Phase 4.3). Don't re-add.
- **Don't break orb memory.** `GrokContext.priorConversations` reads `messages` from the same table — it doesn't touch `pull_quote` or `neighborhood`. Safe.

## Out of scope (defer to later phases)

- **Phase 4.2 map margin-notes** — buildings with saved conversations get a dog-ear at block zoom. Separate workstream; this plan doesn't touch MapView.
- **Phase 5 voice pass** — section header copy ("Your X fragments") is placeholder; final voice tuning is Phase 5.
- **Export to print book** — Benjaminian artifact monetization. v2/v3.
