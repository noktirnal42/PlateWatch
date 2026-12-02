# URGENT — Open data viewer: bug + owner requirement (2026-12-02)

From the owner, relayed by Claude. Applies to branch `feat/opendata-integrated-v2` (base `integration/2026-12-01` e0c38f3; this file lives on that branch's parent worktree
`/private/tmp/pw-integration`, read it from there).

## 1. Bug: preview fails
Open any dataset in Records & FOIA → Open data (example: Seattle "Use Of Force", domain `cos-data.seattle.gov`, id `ppi5-g2bj`, type `use_of_force`).
The detail view shows **Preview failed — AccountabilityKit.SoQLQuery.ValidationError error 5**. Case index 5 of `SoQLQuery.ValidationError` is
`unsafeWhereClause`: the default preview query built in `RecordsOpenDataViewModel.loadPreview()` is rejected by our own validator.
- Fix the query (no `$where`, or one the validator accepts) and show the exact query in a test that passes it through the validator.
- Verify live against the portal and report the first rows you actually received.

## 2. Requirement: no link-out; view and download inside the Hub
The owner does **not** want a link to a web portal as the way to see records. Build, inside the Hub:
- **In-app viewer:** a real table (column chooser, next/previous paging, sort, full-text search and simple column filters, all built through the validated `SoQLBuilder`),
  and a row-detail pane. Keep "Open in portal" only as a small secondary button.
- **Save/download:** save the current result set (all pages, capped at about 50,000 rows) as **CSV and JSON into the compressed artifact vault**
  (`ArtifactVault`/`ArtifactCodec` in `packages/AccountabilityKit/Sources/AccountabilityKit/Records/`) with dataset id, portal, query, retrieval time and a `SourceCitation`.
  Attach it to an **agency, officer file, unit or case** as an artifact (`OfficialArtifact` or a new open-data artifact kind) that opens later **without the network**.
- **Politeness and progress:** 1 request per second per host, optional app token from the Keychain item `socrata` (never printed), a progress bar, a Cancel button, resume-safe.
- **Privacy:** apply the per-record-type allowlists from `docs/SOCRATA-RECORDS-BROWSER-SPEC.md` **before saving and before displaying**. Columns not on the allowlist (victims, suspects,
  juveniles, civilian plates or VINs, home addresses, phone numbers, DOB and similar) are dropped; the viewer shows which columns were withheld and why. Never persist them.

## 3. Also fix (from the earlier note)
- Record-type labels: use-of-force datasets are shown as "Calls for service / incident reports" and Austin's as "Arrests". Most specific type must win; add regression tests with real titles.
- `OpenDataClient.fetchRows` checks status 200 before the 429 branch so rate limiting is never reported.
- Tests: Hub view-model test, MCP tests for the four `platewatch_opendata_*` tools, bridge rejects raw SoQL and URLs, attach end to end → pending Inbox item with citation → accept → audit.

## How to work
Own worktree, tests first, small commits with a Co-Authored-By line; run `swift test --package-path packages/AccountabilityKit`, `xcodegen` then `xcodebuild … test`
for the Hub (copy `apps/macos-hub/project.local.yml` from `/Volumes/Artificial_Intelligence_Machine_Learning/dev/OpenALPR/apps/macos-hub/`), and the MCP python tests (python 3.13).
Report the commit hash and exactly what you verified live.
