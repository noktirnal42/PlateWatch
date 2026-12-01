# Review — automatically created officer files (2026-12-01)

Scope: the `identify` rule in `packages/AccountabilityKit/Sources/AccountabilityKit/Records/CaseOfficers.swift`, the single
place that decides who gets an officer file automatically. **The owner's real ledger was not opened, read or modified**, so this
review says nothing about which of the ~26 live files are right or wrong; that remains a human spot-check in Hub → Records →
People. Everything below was reproduced with synthetic ledgers in `CaseOfficerTests`.

## What the rule does

For each **individual defendant** of a case (plaintiffs, organisations, lone surnames, "John Doe"/"FNU/LNU" placeholders and
obvious laboratories are excluded):

1. same first+last name as an existing official → attach the case to that file (no new file);
2. otherwise, exactly one roster entry with that name **in the court's state** → start a cited file with the roster role;
3. otherwise, the case involves a watched officer who is himself a named defendant, or a government body is a co-defendant →
   start a cited file marked "public capacity inferred from the case; confirm identity";
4. otherwise, file a proposal in the Inbox for a person to decide.

Government defendants (not plaintiffs, not placeholders, not private companies) are recorded as agencies on the case. Every
file carries the docket citation; a roster-backed file carries both citations. Nothing is published or asserted as fact.

## Defects found and fixed

Each has a regression test in `CaseOfficerTests.swift`.

1. **Roster evidence could not fire on a real docket reference.** `state(inCourt:)` only knew full state names, but
   CourtListener's search rows carry the reporter abbreviation — the repo's own fixture uses `"court":"D. Mass."` — and
   `CourtDocket.candidate` builds the reference as `"<number> (<court>)"`. So step 2 was effectively dead for
   CourtListener-sourced cases and every individual defendant in a case with a government co-defendant fell through to the
   weaker "inferred from the case" heuristic. Fixed with an abbreviation table (`D. Mass.`, `W.D. Tex.`, `S.D.N.Y.`,
   `D.N.J.`, `S.D. W. Va.`, …), matched only at the end of the court name so `Court of Federal Claims` is not Mississippi
   and `D.D.C.`/`D.P.R.` are not states.
2. **One government keyword anywhere made a business an agency.** `"County Line Towing"`, `"State Farm Insurance"` and
   `"Police Athletic League"` were recorded as government defendants, which then auto-started a file for every individual
   co-defendant. The rule now requires structure: the government word ends the name, the name contains `" of "`, or two
   government words appear. Real bodies (`City of Leon Valley, Texas`, `Bexar County Sheriff's Office`,
   `Texas Department of Public Safety`, `Metropolitan Water District`) still qualify.
3. **`"John Smith, et al."` became a person called `"et al. John Smith"`.** The party-list suffix is now stripped before the
   `"Last, First"` reorder; a real first name `Al` is untouched.
4. **The caption fallback invented `"Jones Smith"`.** `"Roe v. Smith, Jones"` is a party list, but `personName` read
   `"Smith, Jones"` as `"Last, First"`. A comma-bearing piece is now skipped, so the fallback prefers no name over a wrong
   one. (`"Roe v. John Smith, et al."` still yields `John Smith`.)
5. **`docketID` accepted look-alike hosts.** `host.hasSuffix("courtlistener.com")` also accepted
   `https://evilcourtlistener.com/docket/1/`; the host must now be exactly `courtlistener.com` or `www.courtlistener.com`.

## Weaknesses not fixed

These need an owner decision or a larger identity change; they are recorded so the next pass is deliberate.

1. **"Public capacity inferred from the case" is still a heuristic** (the known weak point from the handoff). Any individual
   defendant in a case that also names a city, county or department gets a file — including a private co-defendant (a tow-truck
   driver, a landlord, a family member), someone sued alongside their employer but not identified as an employee, or a person
   whose only connection is the caption. Recommendation: require a **second, person-level signal** before auto-starting, e.g.
   a same-state roster match, a watched officer named as co-defendant, or a docket role that says officer/chief/deputy; file a
   proposal otherwise. Not changed here because the LEGAL-ETHICS addendum of 2026-12-01 explicitly authorises the government
   co-defendant signal.
2. **Namesake collision.** Identity is first+last only: middle initials, suffix, state and agency are dropped by
   `CaseOfficerFinder.key`. A Texas defendant `John B. Smith` is attached to an existing California `John A. Smith` file, and
   `mergeDuplicateProfiles` would merge two distinct people with the same first+last name. Pinned by
   `testNamesakeLimitationAttachesTheCaseToAFileWithTheSameFirstAndLastName`. A real fix needs an identity key with state and
   agency (and a policy for genuinely ambiguous names), not a string tweak.
3. **A pending proposal and an "identified" case freeze.** `identify` skips any existing proposal regardless of status, and
   the Hub records `identifiedCases` permanently. A roster imported *after* a case was read cannot upgrade its pending proposal
   (or correct an auto-started heuristic file); only a person can. Consequence: the state-abbreviation fix above applies to
   **newly read** cases, not to the files that already exist. A dismissed proposal is correctly not re-proposed.
4. **Rosters match by name only.** A unique same-state roster name can still be a coincidence. The file says "confirm identity",
   but no numeric confidence is stored, so the UI cannot rank a weak match. Nicknames (`Joe`/`Joseph`), a roster with a middle
   initial and a docket without one, and married/maiden names do not match, so real officers often stay proposals.
5. **The party list is truncated at 50 and not paginated.** `CourtListenerClient.parties` requests `page_size=50` and ignores
   the `next` field; a large multi-defendant docket silently loses defendants (and therefore files).
6. **Only `"defendant"` roles count.** `"Respondent"` (administrative and some appellate dockets), `"Defendant-Intervenor"` is
   fine, but an officer who is a respondent in a licensing or civil-service proceeding is never considered.
7. **Federal bodies are not recognised as government defendants.** `govWords` has no `"United States"`, so a case against
   `"United States Postal Service"` records no agency and its individual co-defendants go to proposals rather than files. That
   is the safe direction, but it means federal cases rely on roster or watched-officer evidence.
8. **The court state can be guessed from a city.** A free-text court name like `"Washington, D.C."` resolves to WA. The
   abbreviations actually used by CourtListener are correct (`D.D.C.` → no state), but a manually entered reference can be
   wrong.
9. **Government detection is still a keyword rule.** `"The District"` ends in a government word and would be recorded as an
   agency. A registry of government bodies would be more precise; none is available offline.

## Verification

- `swift test --package-path packages/AccountabilityKit` — 140 tests, 3 skipped, 0 failures (6 new for this review).
- Synthetic ledgers only. No live CourtListener call was made by this review (the owner's token was not used), so the existing
  files were not re-checked against their dockets.
- Suggested human pass: for each auto-started file, confirm the person is an employee of the agency behind the government
  co-defendant (not merely a private co-defendant), then dismiss the rest. Dismissal is final for that proposal; a wrongly
  started file can be removed in the Hub. Re-running "Research now" will not re-open a dismissed proposal.
