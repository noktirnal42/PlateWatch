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
4. **Vehicle-level watching (NOT person tracking).** A fleet *unit* watch: when a recognised unit+agency is seen, show a vehicle/agency-level history
   (unit, agency, ~1 km geohash bucket, time) and optional local alert. It must **not** join sightings to an officer/person or draw per-person maps —
   the owner authorised tracking but Claude declined and it stays out (LEGAL-ETHICS addendum 2026-12-01 (2)); `UnitRecordsIndex` keeps its location firewall.
   *Done when a unit can be watched and its sightings listed without any person link, with tests proving no person→location join exists.*
5. **Officer file export/import** as one compressed archive (JSON + vault files, integrity-checked) and **website snapshot capture** (WKWebView `createPDF`
   of a confirmed finding into the vault). *Done when an export re-imports byte-identically.*
6. **Agent reliability**: the Apple on-device model never finishes by itself (ends in the deterministic summary). Try prompt/format changes; re-run
   `open -n ~/Applications/PlateWatchHub.app --args -PWAgentEval apple` (JSON in `~/Library/Application Support/PlateWatchHub/agent-eval/`); keep 0 major violations.
7. **Spot-check the auto-created officer files** (Hub → Records → People; ~26 files) against the court dockets; dismiss/merge wrong ones. The rule is in
   `CaseOfficers.swift` (`identify`). Known weak point: "public capacity inferred from the case" is a heuristic — consider requiring a second signal.
8. **Verify CourtListener-cited pages** through the API (pages return 403 to scrapers, so the source watcher marks them blocked).
9. Long tail: saved-clip tracking benchmark, fleet-crop classifier, plate-state model (a separate OpenCode session is already on it), accessibility/iOS field QA,
   Socrata/Tavily live checks. See docs/PROJECT-AUDIT-2026-10-23.md and IMPROVEMENT-ANALYSIS-2026-12-01.md.

## Do not
- Add telemetry, social-media *content* scraping, DMV/broker data, person-location tracking, or automatic record acceptance/publication.
- Run the Hub's network features at high rates (CourtListener/GDELT throttle: GDELT = 1 request / 5 s, handled by `GDELTThrottle`).
- Kill the owner's running Hub without telling them; their ledger is real data.

## Suggested model routing (owner's OpenCode)
Heavy multi-file Swift work (items 1, 4, 5): the strongest coding model available. Build/CI archaeology (2, 3): a mid-size coding model with tool use.
Eval/prompt iteration (6) and doc/review passes (7, 9): a cheaper fast model. Keep the existing "Complete Platewatch model training" session as is.
