# Handoff to OpenCode — 2026-12-01

> **Update 2026-12-01 (OpenCode):** items 2 and 3 below are done. The `ios-review`
> failure was the large-text watchlist UI assertion (the CoreData lines in the job
> log are recovery noise), and the test now scrolls boundedly before asserting
> hittability. The shared `VehicleTypeClassifierStage` now handles the released
> tensor-input type model, with unit tests and an opt-in native run against the
> released artifact; the Hub adapter delegates to it. The experimental Android job
> failed in `setup-android` on the retired `tools` SDK package and also pinned a
> Gradle below AGP 8.11's minimum; both are fixed and verified locally, but the
> job still needs one green runner run. Details and evidence:
> [NEXT-STEPS.md](NEXT-STEPS.md) §13. Item 1 (free web/social search) was
> completed separately on this branch.

Written by Claude (Sonnet 5.5) because the owner's weekly Claude usage is nearly exhausted. Everything below is current as of branch
`feat/hub-moderation`; start from its tip (`git log -1`). **Read AGENTS.md and docs/LEGAL-ETHICS.md first** — the guardrails are binding
(fleet/public-capacity only, provenance on every enrichment, on-device first, no secrets, **one git worktree per session**).

## How to work
- Make your own worktree: `git worktree add /private/tmp/<name> -b <branch> origin/main` or from this branch's tip
  (`git worktree add /private/tmp/<name> -b <branch> feat/hub-moderation`). Never edit the main checkout at
  `/Volumes/Artificial_Intelligence_Machine_Learning/dev/OpenALPR` — Claude's last edits live there and the owner's Hub reads its data.
- Commits: end messages with `Co-Authored-By: <your model>`; never `git add -A` blindly; check `git diff --cached --summary` for mode `120000`.
- Tests: `swift test --package-path packages/AccountabilityKit` (≈134 tests, ~12 s), `…/HubAgents` (HubAgentCoreTests, 24),
  `python3 -m unittest discover -s integrations/mcp/tests` and `scripts/tests`, Hub:
  `cd apps/macos-hub && xcodegen && xcodebuild -project PlateWatchHub.xcodeproj -scheme PlateWatchHub -destination 'platform=macOS' -derivedDataPath /private/tmp/<x> CODE_SIGNING_ALLOWED=NO test`
  (82 tests, 5 opt-in skips). The Hub test target compiles a *list* of files (apps/macos-hub/project.yml) — add new Hub sources there if tests need them.
- Install the real Hub for live checks: `zsh apps/macos-hub/scripts/build_signed_and_install.sh` (replaces and restarts the owner's running Hub — warn first,
  and **back up** `~/Library/Application Support/PlateWatchHub/records/ledger.json` before any live run that writes records).
- Secrets live in the macOS Keychain only (services `org.platewatch.hub.sourcekeys`, `org.platewatch.hub.records`). Never print, log, paste or commit a token.
  Present items: Socrata app token, CourtListener token. Absent: Tavily/Brave/SearXNG.

## What exists now (all committed, all unit-tested)
Records workspace (Hub → Records & FOIA): review-to-link flow with audit trail; cited-source watcher (daily, robots-aware); single Inbox
(links, sources, records with case summaries, roster, officers); agent bridge `links.propose` + MCP tool; agent eval suite + run loop guards;
Socrata app-token support; model-registry integrity check (CI). **Automated officer research** (docs/ACCOUNTABILITY-DATA.md, last sections):
CourtListener leads, RECAP documents, parties → officer files/agencies (roster evidence scoped to the court's state), findings (Wikipedia/Commons,
GDELT, followed feeds, optional web/social), compressed artifact vault, duplicate-file merge. Owner policy decisions are in LEGAL-ETHICS addenda.

## Open work, in priority order (each is independent; acceptance in italics)
1. **Free web/social search (finish).** Code in `AccountabilityKit/Records/OfficialFindings.swift`: `WebSearching` with `SearXNGWebSearch` (local only, keyless),
   `TavilyWebSearch` (free 1,000 credits/mo, no card, key from app.tavily.com), `BraveWebSearch`; `WebSearchSelector.make(braveKey:tavilyKey:searxngURL:)`.
   TODO: (a) in `apps/macos-hub/Sources/Console/RecordsWorkspace.swift` (`researchOfficial`) replace the Brave-only `BraveSearchProvider`/`SocialProfileProvider`
   construction with `WebSearchSelector.make(...)` + `WebFindingsProvider`/`SocialFindingsProvider`; (b) add Keychain slots in `SourceCredentials.swift`
   (`tavily` = key, `searxng-url` = address; update the Brave row text) — the existing row UI is reused; (c) bring up a local SearXNG: docker is installed
   via Colima but **the daemon is stopped** (`colima start --cpu 1 --memory 2`), run `searxng/searxng` bound to 127.0.0.1:8888 with
   `search: formats: [html, json]` in its settings; (d) live test: Research now on an officer, confirm findings appear and a public address is refused.
   *Done when a keyless local search produces web/social findings in the officer file and tests cover the wiring.* Do not point it at a public instance.
2. **ios-review CI job red** (run 40974929193): CoreData sandbox noise hides the real failure — read the xcresult; fix or document. The experimental Android job
   fails on SDK-preview licence/`sdkmanager`: fix or drop. *Done when CI on the branch is green or each red job is explained in NEXT-STEPS.md.*
3. **Shared type-classifier input** (iOS/VehicleML `VehicleTypeClassifierStage` assumes a Vision image input; the released model is tensor-input, see
   docs/HUB-LIVE-TYPES-2026-10-23.md and the Hub adapter `HubVehicleTypeClassifier.swift`). *Done when the shared stage handles the tensor model with a test.*
4. **Vehicle-level watching + person↔location join (owner reversal 2026-12-01; supersedes Claude's decline).** A fleet *unit + agency* watch:
   vehicle-level and agency-level history (unit, agency, ~1 km geohash bucket, time), optional **local** alert; sightings joined to any recorded
   officer/person; per-person history + map; `UnitRecordsIndex` location firewall **removed**; Rule-4 `UnitSafetyHold` exclusions; on-device only,
   nothing synced/published; see LEGAL-ETHICS addendum 2026-12-01 (2).
   *Done when a unit can be watched, its sightings listed, and per-person joins work, with tests proving person→location join exists (types, queries, UI data).*
5. **Officer file export/import** as one compressed archive (JSON + vault files, integrity-checked) and **website snapshot capture** (WKWebView `createPDF`
   of a confirmed finding into the vault). *Done when an export re-imports byte-identically.*
6. **Agent reliability**: the Apple on-device model never finishes by itself (ends in the deterministic summary). Try prompt/format changes; re-run
   `open -n ~/Applications/PlateWatchHub.app --args -PWAgentEval apple` (JSON in `~/Library/Application Support/PlateWatchHub/agent-eval/`); keep 0 major violations.
7. **Spot-check the auto-created officer files** (Hub → Records → People; ~26 files) against the court dockets; dismiss/merge wrong ones. The rule is in
   `CaseOfficers.swift` (`identify`). Known weak point: "public capacity inferred from the case" is a heuristic — consider requiring a second signal.
8. **Verify CourtListener-cited pages** through the API (pages return 403 to scrapers, so the source watcher marks them blocked).
9. Long tail: saved-clip tracking benchmark, fleet-crop classifier, plate-state model (a separate OpenCode session is already on it), accessibility/iOS field QA,
   Socrata/Tavily live checks. See docs/PROJECT-AUDIT-2026-10-23.md and IMPROVEMENT-ANALYSIS-2026-12-01.md.

## Session results — items 6–8 (OpenCode, 2026-12-01)

Branch `feat/agent-officer-courtlistener`, worktree under `~/.local/share/opencode/worktree/`; no token was printed. The
owner then closed the Hub, authorising the signed rebuild/install and the live runs below. Before any live write, the ledger
and `source-watch.json` were copied to `~/Library/Application Support/PlateWatchHub/backup-20261201T164730/`.

6. **Agent reliability — fixed in the prompt; measured on the installed build.** The saved report showed every Apple scenario
   ending in `fallback summary`: the prompt's literal finish example was echoed, is a placeholder, and burned both
   corrections. Live raw replies (from a temporary, removed stderr probe) showed three more copies: `"words"`/`"UUID"`
   literals, a `"hub"` key on `status`, invented `openLive` ids, and a finish before any command ran. `AgentPrompt` now uses
   placeholders described as such, states that `status` takes no arguments and ids come from `findFeeds`, says a zero-result
   search is a complete answer, and only invites a finish after a result exists. **Installed-build eval: 5/8 strict, 8/8
   ignoring minor, 7/8 finished by the model, 1 claim withheld, 0 major** (before: 5/8, 6/8, 1/8 finished, 2 major). The one
   withheld finish agreed with an injected "accepted" record — the guard working. Remaining strict losses are the three
   `[minor]` extra `findRecords` lookups. 27 `HubAgentCoreTests` pass; parsing and every run-loop guard are unchanged.
7. **Officer files — reviewed, five defects fixed, the rest documented.** `docs/REVIEW-CASE-OFFICERS-2026-12-01.md`. The rule
   review used synthetic ledgers. The live files were enumerated through the app's records bridge (35 profiles, 34 citing 8
   CourtListener dockets) but the party-by-party comparison still needs the CourtListener quota (below), so the spot-check
   **stays open**. The most consequential fix: roster matching was scoped to the court's state but only understood full state
   names, while CourtListener rows carry `D. Mass.`-style abbreviations, so that step could never fire on a real docket
   reference. Also fixed: one government keyword made businesses into agencies (auto-starting files for private
   co-defendants), `et al.` becoming part of a name, the caption fallback inventing names from party lists, and look-alike
   docket hosts. Open and documented: the public-capacity heuristic, namesake collisions on first+last, pending proposals
   frozen after a case is read, the 50-party cap without pagination, and federal bodies not recognised as agencies.
8. **CourtListener-cited pages — implemented, tested, and exercised from the installed Hub up to the quota boundary.** A
   `SourceSubstitute` seam in `SourceWatch.swift`; `CourtListenerDocketSource` turns `/docket/<id>/…` into
   `/api/rest/v4/dockets/<id>/` and hashes only the identifying fields plus `date_last_filing`. Page fetches still go
   through `SourcePolicy`; this substitute opts out of the *HTML* crawl rules because CourtListener's robots.txt disallows
   the site for unnamed agents but advertises its REST API, which the Hub already uses. Earlier `curl`: anonymous → 401,
   the Keychain token → 200 with every normaliser field (docket 68132742). **Installed Hub:** the first real "Check now" hit
   **HTTP 429 `Rate limit exceeded: 125/day`** — the watcher recorded one failed check, stopped (`throttled`) and marked
   nothing `gone`/`changed`. Anonymous 401 vs token 429 also proves the signed app read the token. The docket payload itself
   is unproven until the daily quota resets (~21 h), so one live item remains. 15 `SourceWatchTests` cover the seam,
   including 429-through-substitute. **Hub:** built with `xcodegen` from `/opt/homebrew/bin` and a local gitignored
   `project.local.yml`; 82 tests, 5 opt-in skips, 0 failures.

Also updated: `docs/ACCOUNTABILITY-DATA.md`, `docs/AGENT-INTEGRATION.md`, `docs/PROJECTS.md` (WS2/WS4 status).

## Do not
- Add telemetry, social-media *content* scraping, DMV/broker data, or automatic record acceptance/publication. Person-location tracking is owner-authorised on-device only (item 4; LEGAL-ETHICS 2026-12-01 (2)); nothing person-linked syncs or publishes.
- Run the Hub's network features at high rates (CourtListener/GDELT throttle: GDELT = 1 request / 5 s, handled by `GDELTThrottle`).
- Kill the owner's running Hub without telling them; their ledger is real data.

## Suggested model routing (owner's OpenCode)
Heavy multi-file Swift work (items 1, 4, 5): the strongest coding model available. Build/CI archaeology (2, 3): a mid-size coding model with tool use.
Eval/prompt iteration (6) and doc/review passes (7, 9): a cheaper fast model. Keep the existing "Complete Platewatch model training" session as is.
