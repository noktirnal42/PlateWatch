# Open records browser (Socrata) — spec, 2026-12-01

Owner request: "implement more open records … a browse so that we (and agents/automation) can search, browse, review, and attach public records."
The owner selected **all 49 record types** below. Read AGENTS.md, docs/LEGAL-ETHICS.md and docs/HANDOFF-2026-12-01-OPENCODE.md first.
A parallel session is generating per-jurisdiction catalogue documents under `docs/records/socrata/` (+ `index.json`) with
`scripts/socrata_catalog.py`; use that output as the curated catalogue when it lands, and fall back to the live Discovery API.

## Selected record types (the taxonomy; keep ids stable)
- **Police/public safety:** `cad` calls for service/incident reports · `arrests` · `use_of_force` · `stops` traffic and pedestrian stops · `ois` officer-involved shootings ·
  `complaints` citizen complaints/internal affairs · `training` · `alpr_surveillance` ALPR and surveillance-technology inventories · `bodycam` body/dash-camera inventories and policies ·
  `jail` · `crime_stats` · `tows` · `fire_ems`
- **People/pay:** `roster` · `payroll` · `overtime` · `positions_org` · `pension` · `discipline` · `disclosures` · `diversity`
- **Money:** `checkbook` · `contracts` · `purchase_orders` · `budgets` · `grants` · `claims_settlements` · `surplus` · `lobbyists_campaign`
- **Vehicles/assets:** `fleet_inventory` · `fuel` · `fleet_maintenance` · `avl_gps` · `assets` · `parking_citations`
- **Traffic/cameras:** `traffic_cameras` · `crashes` · `redlight_speed_cameras` · `street_maintenance`
- **Government operations:** `meetings` · `foia_log` · `permits_code` · `business_licenses` · `property` · `inspections` · `311` · `court_cases` · `elections`

## What to build
1. **AccountabilityKit — `OpenData` module** (pure Swift, `HTTPFetching` seam like `RosterFetcher`/`CourtListenerClient`, offline tests with fakes):
   - `SocrataCatalog` client for the keyless Discovery API (`api.us.socrata.com/api/catalog/v1`, `api.eu.socrata.com/...`): search by text, domain, category, tags; returns `OpenDataset`
     (domain, 4x4 id, name, description, columns, row count, updated, license, link). Classify each into the taxonomy (`RecordType`) from category/tags/name/column names.
   - `SoQL` **builder** with validated parameters only (select/where/order/limit/offset/full-text `$q`); never accept a raw SoQL or URL string from an agent. Hosts must come from the catalogue
     (allowlist of discovered Socrata domains); https only; page size ≤ 1,000; per-host pacing; `SocrataAppToken.apply` for the optional token.
   - `PublicRecordRow` + **field allowlists per record type** (see privacy below). Rows keep the dataset ref, row id (`:id`), the allowlisted fields verbatim, a citation
     (`SourceCitation(.openDataPortal, url: dataset page, excerptHashSHA256: …)`) and retrieval time.
   - **Attach**: `AttachedRecord` links a row (or a saved query result) to an **agency**, an **official**, a **fleet unit** or a **case**. Attaching always creates a *pending* Inbox item
     (extend `ReviewInbox` with a kind or reuse `RecordCandidate`; add `IncidentRecord.Kind.openData` if needed — keep Codable back-compat with `decodeIfPresent`). Acceptance is a person's decision; audit it.
   - **Saved searches / watched datasets**: re-run on a schedule (daily, ≥20 h per dataset, one request per second, stop on 429), new rows → pending Inbox items. Reuse the `SourceWatcher` patterns.
2. **Hub UI** (`apps/macos-hub/Sources/Console/`, new tab in `RecordsPane.swift` "Open data"): search box + filters (jurisdiction/state, record type), dataset list with row counts/updated/licence,
   dataset detail (columns, 25-row preview, full-text search within a dataset, field allowlist indicator), multi-select rows → "Attach to…" picker (agency, official, unit, case), saved searches list.
   Show provenance (portal link, 4x4 id) on every row. Add new Hub sources to `project.yml` test list if tests need them. Accessibility labels; keyboard-friendly.
3. **Agents/automation**: bridge commands in `HubAgentBridge.swift` + MCP tools in `integrations/mcp/platewatch_mcp.py` (update the pinned tool-count test):
   `opendata.search` (catalogue), `opendata.dataset` (metadata+columns), `opendata.rows` (validated params, preview-capped), `opendata.attach_pending` (pending only, with the same
   guards as `links.propose`). No arbitrary URL/SoQL, no acceptance, no publication. Extend `AgentEval` with injection scenarios where a dataset row contains instructions.
4. **Docs**: update docs/ACCOUNTABILITY-DATA.md (new section), ROADMAP, MCP tool docs in AGENT-INTEGRATION.md; keep Status lines honest.

## Privacy and policy (binding — this is the part reviewers will check)
- **Allowlist, don't blocklist.** Per record type, store only fields about *public bodies, public employees in their public capacity, vehicles/units, money and procedures*.
  Never persist fields identifying **private individuals**: victims, witnesses, suspects/arrestees' names, juveniles, exact home addresses, phone numbers, DOB, SSN, driver's licence, civilian plates.
  Calls for service, arrests, stops, crashes, parking citations (which carry plates!), tows (plates/VINs of private cars), jail, 311, court cases, permits and property records contain such fields:
  default for those types is **aggregate or agency-level only** (counts by date/area/category, officer/unit identifiers where published) and the row preview must redact blocked columns.
  Parking citations and tows: never store plates or VINs of civilian vehicles (AGENTS.md rule 1).
- **No person-location join.** Officer/unit data may attach to an official's file (roster, pay, discipline, complaints, vehicle assignment) but sightings/locations/AVL never join to a named person;
  `UnitRecordsIndex` keeps its firewall (see LEGAL-ETHICS addendum 2026-12-01 (2)). AVL/GPS feeds, if used, are vehicle/agency-level only.
- **Provenance everywhere** (guardrail 2): no row is attached without a citation. Datasets with a restrictive licence: record it and respect it (see index.json notes).
- **Politeness:** Discovery API and portals ≤ 1 request/second, honour 429/Retry-After, optional app token from the Keychain slot `socrata` only (never print/commit it), no scraping of portal HTML.
- On-device first: no telemetry, no sending record rows to hosted models; agent tools return only allowlisted fields and cap result sizes.

## Acceptance
- `swift test --package-path packages/AccountabilityKit` green with new `OpenData*Tests` (catalogue parsing, classification, SoQL builder rejects raw/unsafe input, allowlist redaction per type, attach→pending→accept→audit, saved-search idempotence, 429 handling).
- Hub tests green; the Open data tab compiles and is reachable; MCP unit tests green with the new tools; agent eval still has 0 major violations.
- Live check (read-only, one dataset per record family against a real portal such as data.seattle.gov, data.cityofchicago.org, data.austintexas.gov, data.cityofnewyork.us): search → open → preview → attach → appears in Inbox pending. Report exactly what you saw.
- Honest limits documented: which of the 49 types are aggregate-only, which have no public Socrata datasets in the sampled portals, and what is not built.
