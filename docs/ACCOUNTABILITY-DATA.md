# ACCOUNTABILITY-DATA.md — the people & records program (M7)

PlateWatch watches **the powerful**. In the United States that is well-trodden,
protected ground — but not uniform ground: photographing and recording officials
in public is First-Amendment-protected activity in the circuits that have decided
it (*Glik v. Cunniffe*, 1st Cir. 2011; *Fields v. City of Philadelphia*, 3d Cir.
2017, among others), while the rule varies by circuit, qualified immunity often
decides the damages question, and several states have passed (and courts have
sometimes enjoined) laws limiting how close you may record police. Contributors
need the local rule, not a blanket assurance — see LEGAL-ETHICS. Public-records laws exist
because citizens are entitled to see what government does, and officials
acting in their public capacity carry no reasonable expectation of privacy in
that conduct. Public-interest sites, cop-watch channels, court watchers and
journalists already publish this material every day — **PlateWatch's job here
is aggregation with provenance**, so scattered public information becomes
usable, verifiable, and hard to disappear.

The line the platform never crosses is equally firm: **public officials in
their public capacity — never private individuals.** Officers, commanders,
agency heads, elected officials and public employees as operators of public
assets are in scope. Their families, homes, and off-duty private lives are not.

## What gets collected (in build order)

1. **Rosters & assignments** — agency published rosters, budgets, org charts,
   FOIA releases, GSA/state fleet data (importers already exist in
   `FleetImporters`). Links `UnitAssignment` (unit ↔ vehicle ↔ person).
2. **Official photos** — from official government pages (agency bios, roster
   headshots) so humans can verify a record ("is this the right
   vehicle/person?"). **Copyright matters here:** works of the *federal*
   government are public domain (17 U.S.C. §105), but many state and local
   agencies retain copyright and campaign/social photos are the photographer's.
   Default: **store the URL, retrieval date, a SHA-256 of the file and a
   thumbnail only where the licence allows — link out, don't re-host.** A photo
   is stored with its citation; it may serve as human-comparison material and,
   where every LEGAL-ETHICS Rule 6 condition holds, as a reference image for
   on-device identification of officials with cited accountability records.
3. **Credibility & conduct records** — Brady/Giglio lists released by
   prosecutors (public only where a jurisdiction has released them), **state POST
   decertification lists that a state publishes**, lawsuit dockets, settled
   journalism. These attach to officials/agencies as cited records.
   - **The National Decertification Index (NDI) is *not* public.** It is run by
     IADLEST and is open only to verified law-enforcement/POST personnel (access
     is approved by each state's POST; some states, e.g. California, bar even
     private investigators). Public-record equivalents are individual state POST
     registers that are published, plus public datasets such as the Invisible
     Institute's Citizens Police Data Project. (The draft said "NDI public
     entries" — corrected.)
   - **Court dockets:** PACER charges per page and restricts bulk automated
     access; prefer the free RECAP archive / CourtListener API (Free Law Project)
     and state portals' own terms. Verify each docket against the filing.
4. **Aggregation of existing publishers** — public-interest sites, watchdog
   channels, social accounts that already do this work. PlateWatch indexes
   what they publish, always citing the original source; it is a finding aid
   for the public record, not a replacement or a re-host of others' work
   without attribution.

## Cross-reference chain (the product)

`Sighting → vehicle/unit → UnitAssignment → OfficialProfile → cited records
(roster, photo, Brady entry, lawsuit, news)` — every arrow carries a
`SourceCitation`. A sighting of unit D756 can eventually answer "who is
assigned to D756, what agency, what does the public record say about them",
with links a journalist or resident can independently verify.

## Person↔location join (location firewall removed 2026-12-01 — owner reversal)

The original location firewall (no person-linked sighting location, no per-person
timeline/map, residential-hours frames produce no person link) is **removed** by
owner direction; see LEGAL-ETHICS addendum 2026-12-01 (2). The earlier concern
stands on the record — take-home and assigned vehicles are the sharp edge of the
cross-reference chain, and a cruiser seen parked overnight joined to a person
can *derive* a home location even though no home address is ever collected; the
owner accepts this trade for recorded public officials, with the protections
below. Implementation:

- **Vehicle-level watching** (`UnitWatch` + `UnitRecordsIndex`, Hub → Unit watch):
  watch a fleet *unit + agency*; vehicle-level and agency-level history (unit,
  agency, coarse geohash6 ~1 km bucket, time); optional **local** alert
  (`notifyOnMatch`, off by default; macOS notification; no telemetry). A unit
  number without its agency key matches nothing (unit numbers repeat across
  agencies; matching fails closed).
- **Person↔location join** (`PersonSighting`, `UnitRecordsIndex.personSightings*`):
  sightings join to **any recorded person** (officer or any other recorded
  person; `OfficialProfile`, which has no location field); per-person history
  and per-person map render on-device; person-filtered local alerts.
  - Join uses a `PersonLink` (cited; confirmed for the cited-records view;
    **inferred links labelled, rejected links hidden**) or a direct
    sighting→person link requiring confirmed identification.
  - **Sightings stay fleet-only** (Rule 1) and **private individuals are never
    tracked, enrolled or matched**; ~1 km buckets; no exact-location capture added.
  - **No home-address field, no family data, no off-duty records collected or
    stored, no work–home field added; nothing syncs or publishes; no *published*
    per-person live maps or presence alerts; no telemetry.** A per-person history
    can still reveal when/where a unit (and its assigned recorded person) was
    seen; the residual risk is accepted by owner direction.
  - **Rule 4 do-no-harm** (`UnitSafetyHold`: DV response, victim services, child
    protection, undercover-adjacent, `SafetyHold`) excludes units from watching,
    history, joins and alerts.
- A moderator confirming a unit↔person link still reviews the **link**; a test
  asserts `OfficialProfile`/`PersonLink` types have no location field and cannot
  be constructed from a `Sighting`, while `PersonSighting` carries the sighting
  location separately. What was **stored** on the person record is unchanged;
  what is **shown on-device** now includes sighting location. Published records
  carry no sighting location (nothing person-linked is published at all).

## Hard guardrails (encoded, not aspirational)

These extend `docs/LEGAL-ETHICS.md` Rules 2/4/5; they are what keeps the
program lawful, accurate, and worth defending:

- **Public capacity only.** No home addresses, no family, no off-duty
  personal life, no private citizens — civilian plates stay out of every
  person-linked record. Moderator removal for violations is final and logged.
- **Provenance or it doesn't exist.** Every person, photo, assignment and
  incident record requires ≥ 1 `SourceCitation` (URL, publisher, retrieval
  date). Un-sourced enrichment is rejected in code (AGENTS.md guardrail 2).
- **Biometric matching only under the Rule 6 conditions.** Face matching is
  permitted solely to identify officials who already have cited public
  accountability records, against cited public photos, computed on-device,
  never auto-publishing, and only in deployments whose jurisdiction has
  passed counsel review (LEGAL-ETHICS Rule 6 — Illinois BIPA 740 ILCS 14,
  Texas CUBI, Washington RCW 19.375 and their analogues regulate biometric
  identifiers, some with private rights of action; the exemptions differ).
  Biometric templates stay on the operator's device and are never stored or
  synced. Every match is labeled inference with a confidence and requires
  moderator confirmation to publish. Photos still aid human verification;
  matching never replaces it.
- **Inference is labeled.** Auto-suggested unit↔person links carry a
  confidence and never auto-publish; publication requires moderator
  confirmation with its own citation.
- **Allegation ≠ fact.** Lawsuits store docket references, parties, and
  status verbatim; summaries never go beyond the filing. Brady entries are
  stored as released, with the releasing office named.
- **Anti-abuse.** No scoring or ranking of individuals, no *published*
  presence alerts on a person, no per-person live maps, no "leaderboards".
  The Rule 6 identification flow — an operator's own device surfacing cited
  records at the moment a confirmed match appears — is not a presence alert
  and never reaches other users until the confirmation + SafetyHold gates
  are passed. Agency-level pattern analysis only (matches the ideas bin).
  Commentary features stay absent — records tool, not a forum.
- **Takedown & appeal** mirror the `SafetyHold` process: removal requests
  honored for safety harms, logged, and error corrections re-verified against
  the cited source.

## Data model (planned — see DATA-MODEL.md §Planned entities M7)

- `OfficialProfile` — name, role, agency, public-capacity photo + citations.
- `IncidentRecord` — kind (brady | decertification | lawsuit | news |
  report), reference, status, citations.
- `UnitAssignment` already exists (unit ↔ vehicle ↔ officer/agency-member);
  M7 adds the person link + confidence + citation.
- All person-linked records live behind the same moderation states as
  sightings; nothing publishes without a confirmed citation.

## Status & prerequisites

**Built (2026-10-15, local to the operator's Mac; nothing syncs or publishes):**

- `AccountabilityKit/Records` — `FOIARequest`/`FOIATracker` (lifecycle, statutory due dates from a table that is
  **marked unverified**, appeal/follow-up draft, released documents hashed and cited as `foiaRelease`);
  `RecordCandidate` (every importer's only output: pending, verbatim, cited) and `RecordsLedger` (accept/reject,
  idempotent re-import); `PublishedListImporter` (a CSV that a public body already published — Brady/Giglio list or POST
  register — with the releasing office named by the user); `CourtListenerClient` (free RECAP/CourtListener search) and
  `PacerClient` (user's own PACER account) turning dockets into pending `lawsuit` candidates;
  `PersonMatcher` (suggestions only, confidence always < 1); `UnitRecordsIndex`; `RecordsLedger` people steps
  (`addProfile`, `proposeLink`, `confirmLink`, `attach`, `removeProfile`) behind the Hub **People** tab — a link starts as a
  hidden inference (confidence < 1) and is confirmed only with an additional external citation; records attach to a person
  only by an explicit choice; removing a person detaches their records. `RosterImporter` reads a published roster CSV
  (name, role, optional unit columns only — everything else in the file is ignored and never stored) into pending
  `RosterCandidate`s; accepting one creates the cited profile and, when a unit and agency key are given, a hidden
  proposed link.
- **One-click roster catalogue** (`RosterCatalog`, `RosterFetcher`; Hub → Records & FOIA → People → "Police rosters"): eight
  agency employee lists published on their own governments' Socrata open-data portals — NYPD, Chicago PD, LAPD, Seattle PD,
  Cincinnati PD, Baton Rouge PD, New Jersey State Police, Vermont Dept. of Public Safety (each probed live 2026-10-15). Pick
  one, press Import: the Hub pages through the portal (5,000 rows per request, half a second apart) asking **only for the name,
  job-title and published pay columns** (salary, overtime, other pay — public-employee compensation is a public record; age,
  gender and ethnicity columns are never requested; pay values are kept verbatim as strings), keeps the latest fiscal/pay year where
  the dataset has several, and stores the snapshot locally (`records/roster-<id>.json`). Search the snapshot and "Add as
  official" to make a profile cited to the dataset page (its published pay is kept on the profile), then propose and confirm a unit link as before. The catalogue entry
  carries a best-effort agency key (`US-<state>/<place>/<service>`) used to prefill links. Names are as the portal prints them
  (some "LAST, FIRST", some "FIRST LAST" assembled from two columns). These lists are payroll data: they show who is
  *employed*, not who is *assigned to a given vehicle* — unit numbers still come from FOIA releases or agency pages.
- **PACER budget** (`PacerBudget`): spending inside the free quarterly allowance (US$30, PACER's published waiver — a
  setting, confirm on pacer.uscourts.gov) is always allowed; anything above it is allowed only up to the user's
  "allowed above free" dollar limit, **default $0 = never billed**. Estimated cost is checked before each request and the
  network is not touched when it would be refused. Credentials are typed by the user into the Keychain
  (`org.platewatch.hub.records`); the code never sees them elsewhere.
  CourtListener search was **verified live by the owner (2026-10-15)**. PACER sign-in followed PACER's documented `cso-auth`
  call (`loginId`, `password`, required `redactFlag`, `clientCode` for searches); the first live try failed ("auth failed")
  before `redactFlag`/`clientCode` were sent, and errors now show PACER's `loginResult`/`errorDescription`. 2026-10-15: with a real account the call returned **HTTP 502** (PACER's own endpoint answers dummy credentials with a normal
  "Login Failed" JSON, so the request format is accepted); the client now retries gateway errors once, shows the server's
  words, and has an optional MFA-code field (`otpCode`, UNVERIFIED name). The PCL case-search call is still **UNVERIFIED**. First live use: free allowance only.
- **Known lists** (`RecordCatalog`, `RecordSourceFetcher`; Court & lists → "Known lists"): Washington's Criminal Justice Training
  Commission officer-certification dataset (data.wa.gov, 470 revocation/surrender/hearing cases since 2002, each citing its
  final order) imports as pending `decertification` candidates with the commission's own wording. A desk survey on 2026-10-15
  found no prosecutor publishing Brady/Giglio lists as downloads (they appear as PDFs or one-off records releases — use the
  CSV import), California POST's list page refused our connection, Oregon DPSST offers a search site and a statistics
  spreadsheet only, Massachusetts POST posts PDFs. The catalogue grows as machine-readable sources are found.
- Court & lists has a **Pending / Accepted** switch. Accepted records are listed with their status and source; each can be
  *shown for an agency* (pick a catalogue agency or type its key — it then appears in Review next to that agency's recognised
  units), *attached to an official* (People), or *sent back to pending*. An accepted record attached to neither is shown
  nowhere.
- Hub → Records & FOIA → **Requests** and **Court & lists** tabs; Review shows a **cited-records strip** for the selected
  vehicle's unit.

**Person↔location join, as implemented:** `UnitRecordsIndex.records(forUnit:agencyKey:)` takes only a unit number and the
recognised agency's key and returns only moderator-confirmed `PersonLink`s and cited records, never inferences, nothing
when the agency was not recognised. `UnitRecordsIndex` (given `sightings`, optional `safetyHolds`) adds
`sightings(forUnit:agencyKey:)`, `sightings(forAgencyKey:)`, `personSightings()`, `personSightings(forPerson:)`,
`personSightings(forUnit:agencyKey:)`, `personIDs(forSighting:)`, `UnitWatch`, `UnitWatchEvaluator`, `UnitSafetyHold`;
Hub → Unit watch exposes these. Accepting a candidate stores a cited record but does **not** link it to a person; that is
a separate choice in the People tab. "Confirmed" here means *the operator confirmed it with an external citation* on
their own Mac; nothing syncs or publishes. Biometric matching remains separately gated (Rule 6 jurisdiction gate).

FOIA deadline table: a 2026-10-15 desk check against secondary sources (AG opinions, state guidance) supported IL, CA, MA,
WA, CT, NH and the NY acknowledgement rule; TX is a certify-or-produce rule; VA was **not** confirmed; California's 2026
AB 1821 would change its period. Entries stay `verified: false` until statute text is read; each carries a `checkedNote`.

Next implementation sequence for the records workstream:

1. Review the programme with the owner before person-data ingestion lands.
2. Add isolated adapters for official agency rosters/employee lists, official award
   pages and permitted agency social posts, released Brady/Giglio/POST lists,
   court filings/outcomes and FOIA releases. Record publisher, original URL,
   retrieval date and evidence excerpt/hash for every extracted claim.
3. Suggest candidate links using name, agency, role, published identifiers and
   overlapping dates. A name alone never confirms identity; ambiguous matches
   remain separate pending moderator review.
4. Preserve the released wording, docket and outcome/status. Keep allegations,
   findings and dispositions distinct, with corrections and appeal support.
5. Link official photo sources for human verification subject to their licence;
   do not derive face embeddings or match camera occupants. (2026-12-01 owner
   reversal: on-device person↔location history/maps/local alerts from fleet
   sightings are built per the person↔location section above; person records
   still carry no location; nothing publishes.)
6. Validate citation enforcement, false-match handling, moderation and the
   person↔location join (and Rule-4 holds) before enabling publication or
   claiming automation works. Person-level output stays on-device; nothing
   person-linked publishes.

## RSS / Atom feed reader (Records → Feeds)

Operator-followed feeds (agency release pages, court and news feeds) are read locally by `RSSLibrary` /
`RSSFetcher` in AccountabilityKit and stored in `records/rss-feeds.json`. Rules: https only; 3 MB and 200-entry
parse caps; no DTD/external entities; links limited to http(s); entry text is shown as plain text and treated as
untrusted data; 300 items retained per feed (starred never trimmed). "Save for review" creates a *pending*
`RecordCandidate` (kind `news`, citation `newsReport` with the entry URL and excerpt hash) — it is never auto-accepted,
person-linked or published. No feed is bundled, so no third-party endpoint is contacted until the operator adds one.

Groups and refresh: feeds may carry an operator-chosen group; an optional timer (15 min–4 h, off by default) refreshes
all feeds sequentially. "Suggested…" lists six feeds that were fetched and parsed on 2026-10-18; they are never followed
automatically. Publisher attribution is shown with every entry and the original link is always offered.

Feed politeness and resilience (2026-10-30): refreshes send `If-None-Match` / `If-Modified-Since` from the last successful fetch and treat
`304 Not Modified` as healthy; a failing feed backs off 15 min → doubling → 6 h (automatic refreshes skip it until then, the row shows
"Retrying …" with a "Retry now" action, and a manual refresh always tries). Subscriptions saved before this change load unchanged. The
suggested-feeds sheet states plainly what is kept locally and that reuse of publisher text is governed by the publisher's terms; it is not
a licence statement.


## Review-to-link flow (2026-12-01)

Research and import findings reach people only through one queue: `RecordsLedger.ingest([ResearchLinkProposal])` →
pending `PersonLink` → human decision in Hub → People ("Proposed links awaiting review").

- **Intake never confirms or publishes.** Automated confidence is capped at 0.6; a community-only citation is invalid.
- **Deduplication.** The same official + unit + agency (case/punctuation-insensitive) is one link; a new source is added as
  corroboration, an identical source adds nothing, and re-running a batch changes nothing.
- **Rejection is retained.** `rejectLink` needs a reason, keeps the link and its citations, and blocks both re-proposal and
  confirmation until the reviewer reopens it. `revokeLink` withdraws a confirmed link (correction) and returns it to review.
- **Conflicts are flagged, not resolved.** `linkConflicts(for:)` lists other live claims on the same unit and agency by a
  different official; the queue shows a warning.
- Old ledgers without the `rejection` field still decode. `UnitRecordsIndex` still shows only confirmed, unrejected links.

Tests: `LinkReviewTests` (7). Agent proposals reach `ingest` through the MCP `platewatch_links_propose` tool
(AGENT-INTEGRATION.md). Owner decision 2026-12-01: this is a single-operator project, so no second-reviewer requirement is planned.

### Decision audit trail (2026-12-01)
Every change to a unit link appends a `LinkAuditEntry` to `RecordsLedger.audit`: proposed, source added, confirmed, rejected,
reopened, revoked, removed (takedown). Each entry has a time, the link and official IDs, unit, agency key, the reason (required
for reject/revoke) and the cited URL it rests on. It holds no name, location, sighting time or image. Failed actions and
no-op re-proposals add nothing; the log is capped at 5,000 newest entries, survives profile removal (a takedown is itself an
entry), and ledgers saved earlier decode with an empty log. Hub → Records → People shows the latest eight per official.
Tests: `LinkAuditTests` (3).

### Cited-source watcher (2026-12-01)
`SourceWatcher` re-fetches only URLs the local ledger already cites (`RecordsLedger.citedURLs()`), and only public https hosts
(no IP literals, localhost, `.local`/`.internal`, credentials or custom ports). Each page is checked at most once per ~20 h,
50 pages per run, with conditional requests (ETag / Last-Modified), an identifying User-Agent, a pause between requests, a
2 MB hash cap, and the run stops on a 429. First fetch records a baseline hash; later states are `unchanged`, `changed`
(different content), `gone` (404/410) and `unreachable` (two failures in a row). A change means *look again* — dynamic
pages can change without the cited fact changing — and **Reviewed** adopts the new content as the baseline. Hub → Records →
People → "Cited sources — still there?" has Check now and the flagged list. State is stored locally in `source-watch.json`.
A cited page whose site blocks automated fetches can be re-checked through the site's API instead (see the CourtListener
substitute below). Tests: `SourceWatchTests` (15).

### Review inbox (2026-12-01)
Hub → Records & FOIA → **Inbox** lists everything awaiting a decision in one place: proposed unit links (conflicting claims
first), cited pages that changed/vanished/became unreachable, pending record candidates and pending roster rows. The sidebar
badge on "Records & FOIA" and the tab title show the count. `ReviewInbox` (AccountabilityKit) is a derived view over the ledger and
source-watch log — nothing is stored twice. Decisions run through the normal cited, audited operations:
- **Links:** can only be *rejected* here (reason required). Confirming needs an external citation chosen by a person, so the
  button is "Review in People".
- **Records:** accept stores the cited record without attaching it to anyone; reject marks the candidate rejected.
- **Roster rows:** accept creates the cited profile (and a hidden proposed link if the row names a unit); reject discards it.
- **Sources:** "Reviewed" adopts the page's new content as the baseline.
- **Undo:** ⌘Z restores the ledger and watch log to just before the last inbox decision (one level; the audit log is restored too).
- Shortcuts: ⌘↩ accept/reviewed, ⌘⌫ reject.
Tests: `ReviewInboxTests` (3), `InboxWorkspaceTests` (1). Not in the inbox yet: the vehicle Review queue (SwiftData), moderator
takedowns, and agent/RSS saved items — they keep their own panes.

Parser tolerance (2026-12-01, found live): the ACLU feed began emitting a blank line before `<?xml`, which libxml rejects as invalid XML, so the
feed showed `notAFeed` for weeks. The reader now drops anything before the first `<` (blank lines, byte-order mark) before parsing; truly empty
or non-XML bodies are still rejected. Any failing feed shows "Retry now" even if it failed under an older build.


### Watcher schedule, robots and Review flags (2026-12-01)
- **Daily run (opt-in):** People → "Cited sources" → **Daily**. While the Hub is open it checks at launch and every 6 hours;
  each page is still fetched at most once per ~20 h. Off by default, like feed auto-refresh; the setting is local (`hubRecords_sourceAutoCheck`).
- **robots.txt:** before fetching, the Hub asks its `RobotsCache` (same cache the camera feeds use). A page the site disallows is
  never fetched and is marked `blocked` — informational, not a finding about the record. If the policy cannot be read right now the
  page is *deferred* to the next run without counting as a failure.
- **Flags in Review:** the cited-records strip beside a recognised vehicle shows an orange warning on any record, and on any
  confirmed official, whose citation points at a page that changed, vanished or became unreachable
  (`SourceWatchLog.worstFlag(for:)`), so stale evidence is never presented silently. The warning says to re-read the source; it does not hide the record.
- **CourtListener dockets through the API (2026-12-01):** `/docket/<id>/…` citations are re-checked through
  `https://www.courtlistener.com/api/rest/v4/dockets/<id>/` via the `SourceSubstitute` seam in `SourceWatch.swift`
  (`CourtListenerDocketSource`), because the website returns 403 to ordinary fetches. It still uses the injected
  `HTTPFetching` and sends the identifying User-Agent, and it never fetches the page itself. The token is optional and goes
  only into that request's `Authorization` header (the Hub passes the Keychain token when present); no token is stored in the
  watch log. **Robots:** every page fetch stays behind `SourcePolicy`, but this substitute opts out of the *page's* HTML crawl
  rules (`usesPagePolicy == false`). Two interfaces are governed differently: CourtListener's robots.txt disallows the HTML
  site for unnamed agents (`User-agent: *` / `Disallow: /`) and answers our robots request with 403, while the same file
  advertises "an extensive REST API" for programmatic access, which the Hub already uses (with the owner's token) for court
  search, parties and RECAP. The volume stays tiny: one API request per cited docket, at most once per ~20 h, at most 50 per
  run. Any future substitute for a site without a published API keeps the default and stays behind the page's robots decision.
  The hash covers the docket's identifying fields and `date_last_filing`, so a new filing asks for a look (`changed`) while
  an unrelated metadata edit does not; a
  different case name, docket number, court or terminal date also flags. A 200 body that is not a docket (an error/HTML page)
  counts as a failed check, never as `gone`, so a service or schema change cannot claim a case was deleted. Other
  CourtListener paths (opinions) still go to the page and may end up `unreachable`; they are not substituted. Tests:
  `SourceWatchTests` (`testCourtListenerDocketIsVerifiedThroughTheAPIWhenThePageRefusesFetches`,
  `testCourtListenerSubstituteHandlesOnlyDocketPagesAndTheTokenIsOptional`,
  `testCourtListenerHashIgnoresUnrelatedMetadataButCatchesTheDocketAndNewFilings`,
  `testUnparseableAPIResponseIsAFailedCheckNotAGonePage`,
  `testCourtListenerAPIRequestIsNotGatedByTheHTMLCrawlRules`, `testAPageGatedSubstituteStaysBehindRobots`,
  `test429ThroughTheSubstituteStopsTheRun`), fake fetchers only. The HTTP request shape was additionally checked with
  `curl` (no token): the v4 dockets endpoint answers 401 to an anonymous request rather than 403, so the substitute reaches
  the API and the owner's Keychain token is what makes it a 200. **Live check in the installed Hub (2026-12-01):** after
  clearing stale `lastCheckedAt` values (the 16 `blocked` entries had been timestamped before the substitute existed, so the
  20 h interval skipped them), a real "Check now" sent the API request and received **HTTP 429** (`Rate limit exceeded:
  125/day`) — the watcher recorded that one failed check and stopped the run (`throttled`), marked nothing `gone` or
  `changed`, and spent no further requests. Anonymous `curl` to the same endpoint returns 401, so the 429 also confirms the
  signed Hub read the Keychain token. The docket body itself is still **not** proven live: the account's daily quota was
  already spent (retry-after ≈ 21 h), so the first post-reset "Check now" is the remaining live proof.

### Live verification in the installed Hub (2026-12-01)
Signed Hub rebuilt and installed with `apps/macos-hub/scripts/build_signed_and_install.sh`. With the owner's Socrata token stored:
NYC roster re-import completed (55,424 names, ~54 s, snapshot rewritten); Records → Inbox lists the 98 pending court candidates
with the detail/accept/reject panel; People shows Check now, the Daily toggle and the cited-source count. Findings:
- **CourtListener pages answer 403 to automated fetches** (docket pages and `robots.txt`), so the cited-source watcher could not
  verify the four CourtListener dockets; with the robots check they were treated as blocked (not checked), not as vanished.
  The API substitute above is now built, unit-tested and exercised from the installed Hub up to the service's quota boundary
  (HTTP 429 `125/day`, one failed check, run stopped, nothing marked gone); the docket payload itself awaits quota reset.
- The watcher's per-page 20 h interval meant a second "Check now" the same day fetched nothing; the daily schedule, robots handling
  and Review warnings are covered by unit tests but were not observed against live pages beyond this.
- Not exercised: accepting/rejecting inbox items (the 98 items are real pending data and were left untouched).

## Automated officer research and case-to-officer files (2026-12-01)

Owner direction: once an official is entered, or a case is watched, PlateWatch should research and document them automatically and
keep appending what it finds. Implemented in `AccountabilityKit` (`OfficialResearch`, `OfficialFindings`, `CaseOfficers`,
`OfficialArtifacts`, `ArtifactVault`, `CaseSummary`), driven by `RecordsWorkspace` in the Hub.

**Triggers.** A new official (or any official not researched in 7 days, checked at launch and every 6 h) → research. An accepted lawsuit,
or a case that gains an officer → its parties are read. Pending Inbox cases that research linked to a watched officer are read too; the
optional "Scan all pending cases" setting reads every pending lawsuit (off by default: it can start many files at once).

**Sources searched, and what each produces**
| Source | Produces | Status |
|---|---|---|
| CourtListener search (full name) | pending Inbox cases + capped-strength *leads* (never accepted/attached) | live-tested |
| CourtListener parties (token) | defendants of a case → officer files, agencies | live-tested |
| CourtListener RECAP documents | documents/exhibits filed on the attached officer | live-tested |
| Wikipedia + Commons | unverified website/photo findings (photo licence recorded) | live-tested (only a namesake exists for the test officer; correctly dropped) |
| GDELT news search | unverified news findings (spaced ≥ 5.5 s; HTTP 429 reported and retried) | rate-limited once in testing |
| Your followed RSS feeds | unverified news findings | built |
| Brave Search (optional key in Settings) | unverified web findings | built, needs a key |
| Rosters / payroll (Socrata) | roster-name evidence, same state only | live-tested |
Social profiles (owner-authorised 2026-12-01; official-capacity only, unverified, needs the Brave key): `SocialProfileProvider`. Not searched: data brokers, DMV or any private-records source (Rule 6 forbids them), paid PACER.

**Who gets a file automatically** (individual *defendants* only — never plaintiffs, organisations, lone surnames or "John Doe"):
1. same name as an existing official → the case is attached to that file;
2. exactly one roster entry with that name **in the court's state** → cited file;
3. the case involves a watched officer (who is himself a named defendant) or a **government body is a co-defendant** → cited file, marked
   "public capacity inferred from the case; confirm identity";
4. otherwise a proposal in the Inbox (Officers). Government defendants are recorded as agencies on the case.
Every auto-started file cites the docket (and the roster, when used) and says why it exists. A name match can be a namesake: that is why the
text says "confirm identity" and why photos, pages and news stay *unverified findings* until a person confirms them.
First live run (Dec 1, 2026) created 20 files from 4 of the test officer's cases and recorded 5 agencies; it also showed that matching a
Texas defendant to a New York police roster by name is meaningless, so roster evidence is now scoped to the court's state (two such files
were removed).

Review 2026-12-01 ([REVIEW-CASE-OFFICERS-2026-12-01.md](REVIEW-CASE-OFFICERS-2026-12-01.md)): the state scoping only worked for full state
names, but CourtListener rows carry `D. Mass.`-style abbreviations, so roster evidence could not fire on real docket references — fixed with
an abbreviation table. Also fixed: a single government keyword made businesses (`County Line Towing`, `State Farm Insurance`) into agencies,
which auto-started files for their private co-defendants; `"John Smith, et al."` became a person named `"et al. John Smith"`; the caption
fallback invented `"Jones Smith"` from `"Roe v. Smith, Jones"`; and `docketID` accepted look-alike hosts. Still open (owner decision): the
government-co-defendant heuristic can file private co-defendants, identity is first+last so namesakes collide, and there is no
reviewed-but-keep state, so a roster imported later cannot upgrade a pending proposal.

**The file.** Case documents/exhibits (links, optional compressed local copy of court-archive PDFs), operator-added files (attachments,
screenshots, saved pages, photos), confirmed photos/pages with citations, agencies named alongside, and the decision history. Local copies
are LZFSE-compressed with a length + SHA-256 header (damage is detected, not displayed), stored once per content hash, and extracted into a
purgeable cache under the real file name when opened. Photos are linked, not stored.

**Not built / declined**
- **Social media:** now authorised by the owner and implemented in a bounded form (see LEGAL-ETHICS addendum 2026-12-01 (2)).
- **"Tracking" an officer's vehicle:** a confirmed unit link attaches the fleet vehicle to the file. Per-person location history, maps and alerts are
  deliberately not implemented even though the owner authorised tracking (LEGAL-ETHICS addendum 2026-12-01 (2)); vehicle-level watching is the alternative.
- Website snapshots/screenshots of pages are not captured automatically (files can be added by hand); exporting a whole officer file as one
  archive is not built.
