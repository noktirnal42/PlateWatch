# Improvement analysis — 2026-12-01

Derived from the 2026-10-23 audit, ROADMAP, IDENTITY, NEXT-STEPS and the code as of this date. Measured numbers are the
docs' own; none was re-measured here. Face matching stays gated by LEGAL-ETHICS Rule 6 and is not proposed below.

## A. Improve what exists

| Area | Observation | Improvement | Success measure |
|---|---|---|---|
| Fleet recall | 57–63 % at 100 % precision; falls to 7 % at 240 px | Crop-level fleet classifier with civilian look-alikes; per-track voting across frames (fusion exists, confirm live use) | Recall up, civilian FP stays 0 |
| Plate state | ~72 %; Minneapolis unresolved | Use camera/EXIF location as a prior and abstain otherwise; calibrate before training more | ≥95 % precision at 60 % coverage |
| Agency naming | Dark/stylised lettering unread; 5/15 fully correct | Roster/gazetteer fuzzy match using known agencies in the camera's county; ask-reviewer flow already exists | More correct, same wrongly-confident count (1) |
| `knownUnitMatch` | Plumbed, always false | Feed from cached rosters/fleet imports (non-biometric) | Unit-confirmed hits raise score |
| Live Hub | Stalls on slow HLS; analysis load repeats broad work | Sustained single-app pilot; per-track heavy-model scheduling already started — measure ID switches/CPU on saved clips | Documented FPS/CPU/stall rate |
| Release integrity | Type-model SHA mismatch; registry input description stale | Fix pinned SHA, add a CI check that hashes the published asset | CI fails on mismatch |
| Agents | Smoke-tested only | Fixture suite: task success, source attribution, prompt-injection from fetched text, budgets under load | Pass rate tracked per release |
| Moderation | Single-operator "confirm" | Persist a decision audit trail on links (single-operator project: no second reviewer is planned; `REQUIRE_SECOND_REVIEW` stays an opt-in server setting for any future deployment) | Audit entries per decision |
| CI/docs | Last visible remote run red; several stale docs | Restore green app/UI jobs; mark superseded sections in IDENTITY/NEXT-STEPS | Green main |

## B. UI / UX

- **One review inbox** *(records inbox built 2026-12-01; vehicle Review and takedowns still separate)*. Candidates, roster rows, proposed links, vehicle Review and takedowns live in different tabs. A single
  "Needs a decision" inbox with counts in the sidebar badge would cut hunting. (The new link queue is a start.)
- **Decision context inline.** Show source excerpt, citation hash, other claims on the unit, and the agency's cited records beside
  Accept/Reject, with keyboard shortcuts for batch review.
- **Undo everywhere.** Reject/revoke/unaccept exist in the model; surface a visible undo toast and a "rejected" filter.
- **Honest status language.** Replace "Live"/"success" strings with delivery vs analysis states (partly done); add a one-line
  "why is this empty" explanation per pane.
- **First-run guidance.** Show the minimum path (approve a feed → watch Live → review a hit → cite a record) as a checklist.
- **Accessibility.** VoiceOver pass, Dynamic Type, Increase Contrast variants beyond the phosphor theme, RTL/small-device audit
  on iOS.
- **Reduce cliffs on iOS.** Field haptics/thermal behaviour, landscape camera layout and clip preview are unverified on device.

## C. New features (ranked by value / risk)

1. **Source-diff watcher** *(built 2026-12-01, with opt-in daily schedule, robots check and Review flags; see ACCOUNTABILITY-DATA.md)* — re-fetch cited roster/Brady/docket pages on a schedule, hash them, and flag changed or removed
   citations (keeps provenance alive; no new data class).
2. **Agent → intake bridge** — let the research agent emit `ResearchLinkProposal`s with citations; they land in the queue only.
3. **Agency report cards with FOIA status** — join fleet size, sightings, open FOIA requests and cited records per agency key.
4. **Saved-clip benchmark harness** — replay recorded feed clips through the pipeline for regression metrics (tracking, latency).
5. **Evidence integrity** — hash and timestamp archived crops; export a verifiable bundle for journalists.
6. **Roster-based unit matching** (non-biometric) — match read unit numbers to rosters/fleet lists per agency.
7. **Coverage map** — which agencies/cameras have data, how stale, and where terms block ingest.
8. **Public read-only API/explorer** deployed with the existing k-anonymity and delay rules.
9. **Offline model health screen** — installed models, hashes, licences, and what is unavailable.

## D. Suggested order

Fix release-integrity and CI first (cheap, unblocks trust), then agent→intake with the fixture suite, source-diff watcher, the
single review inbox, and the saved-clip benchmark before further model training.
