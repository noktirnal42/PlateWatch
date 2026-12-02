# PlateWatch — Socrata (Tyler Data and Insights) open-data catalog

_Generated 2026-12-02T01:26:58Z by `scripts/socrata_catalog.py`. This document is regenerated on each run; do not edit by hand._

PlateWatch (`docs/LEGAL-ETHICS.md`) only ingests **public, citable, fleet-relevant** data with provenance. This catalog maps **every jurisdiction that publishes open data on a Socrata "Tyler Data and Insights" portal** and records, per jurisdiction, which datasets match PlateWatch's public-records **record-type taxonomy**. It catalogs dataset *metadata* only — it never downloads dataset contents, never scrapes records, never stores any PII.

**This committed snapshot is a representative subset run** (12 verified Socrata domains across US states, cities, a county-region agency, and federal). The script produces complete output when run full; see How to refresh.

## Method

1. **Enumerate domains.** `GET {base}/api/catalog/v1/domains`. Both catalog cells are queried: US `https://api.us.socrata.com/api/catalog/v1` and EU `https://api.eu.socrata.com/api/catalog/v1`.
   * Fallback (used automatically when `/domains` answers 404): derive the domain list by paging `GET {base}?only=dataset&limit=100&offset=N&order=name`, collecting `metadata.domain`. This fallback is capped by the API's global 10 000-result window — see **Limits**.
2. **Inventory datasets.** For each domain, `GET {base}?domains=<domain>&only=dataset&limit=100&offset=N&order=name`, paged. (`only=dataset` excludes maps, stories, charts, filtered views, files.) **Number of datasets** = count of distinct `resource.id`.
3. **Targeted search.** `--strategy search|hybrid`. `hybrid` (default) also issues `GET {base}?domains=<domain>&only=dataset&q=<term>&categories=<Socrata category>` for each record type, to fill gaps the local keyword classifier missed. `categories` values are Socrata category names (e.g. `Public Safety`, `Transportation`, `Finance`, `Government`).
4. **Classify.** Transparent keyword scoring over dataset name (×5), description (×1.5), categories/tags (×2), and column names (×1.5), plus Socrata-category bonus (+3), minus negative-keyword penalties (−4). Score ≥ 3.0 → match. Best 3 datasets per record type kept. **`index.json` keeps the single best dataset id per record type.**
5. **Row counts.** The Discovery API does not expose row counts; for each *listed* dataset the script asks SODA `GET https://<domain>/resource/<id>.json?$select=count(*)` (still ≤1 req/s, cached; `null` when the portal declines). `--counts off` skips.
6. **Last updated** = `resource.updatedAt`. **Update frequency** = `classification.domain_metadata` `Metadata_Frequency` when present. **License** = `metadata.license`. All passed through verbatim; `n/a` when the API omits them. Every row links to the original dataset (`link`/`permalink`).

**PlateWatch guardrails.** Nothing here persists private-citizen plates or DMV-derived PII; no dataset contents are ingested; every cataloged item carries source + license + retrieval timestamp provenance; no telemetry is added. See `docs/LEGAL-ETHICS.md`.

## How to refresh

```bash
# full run, both cells, polite 1 req/s, cached + resumable
python3 -I scripts/socrata_catalog.py \
    --out docs/records/socrata \
    --cache-dir scripts/.socrata_cache

# resume an interrupted run (skips completed domains)
python3 -I scripts/socrata_catalog.py --resume

# representative subset
python3 -I scripts/socrata_catalog.py \
    --domains data.cityofchicago.org,data.texas.gov,data.ny.gov,data.ca.gov \
    --out docs/records/socrata-subset
```

**Optional app token** (never required, never written anywhere): export `SOCRATA_APP_TOKEN=...`; it is read once from the environment and sent as the `X-App-Token` header. Request a free token at https://dev.socrata.com/docs/app-tokens.html. It is never printed, cached, or committed.

Raw API responses are cached under `scripts/.socrata_cache/` (gitignored); delete it or pass `--refresh` to re-fetch. Cache keys hash URL+params only — no token. Runs are resumable.

**Politeness.** At most one HTTP request per second process-wide; identifying `User-Agent` (`PlateWatch-SocrataCatalog/1.0 (+https://github.com/noktirnal42/PlateWatch; open-source public-records research; polite <=1 req/s; no PII harvesting; metadata-only)`); bounded exponential backoff + `Retry-After` on HTTP 429/5xx.

## Record-type taxonomy

48 record types. `key` is the stable machine id used in `index.json`.

| key | Record type | Definition |
|---|---|---|
| `cad_calls_911` | 911/CAD calls for service and incident reports | Computer-aided dispatch (CAD) calls for service, 911 calls, incident reports, police/fire/EMS call logs. |
| `arrests_bookings` | Arrests and bookings | Arrest records, bookings, custody intake, arrests by offense, suspect intake. |
| `use_of_force` | Use of force | Use-of-force incidents, force reports, officer conduct force incidents (distinct from officer-involved shootings). |
| `traffic_stops` | Traffic and pedestrian stops | Traffic stops, pedestrian stops, stop data, RIPA reports, vehicle/pedestrian contacts. |
| `officer_involved_shootings` | Officer-involved shootings | Officer-involved shootings, police shootings, shootings by officers, shooting reviews. |
| `citizen_complaints` | Citizen complaints and internal affairs | Citizen complaints against officers, internal affairs investigations, misconduct complaints. |
| `training_certifications` | Training and certifications | Officer training, certifications, hours, academy records, decertification. |
| `alpr_surveillance` | ALPR and surveillance technology inventories | Automatic license plate reader inventories, surveillance camera registries, CCTV, surveillance technology. |
| `body_camera` | Body and dash camera inventories | Officer body-worn camera and dash-camera inventories, video equipment registries. |
| `jail_population` | Jail population | Jail inmate population, daily counts, jail census, detention population. |
| `crime_stats` | Crime statistics | Crime statistics, offense counts, UCR/NIBRS reports, crime maps data. |
| `tows_impounds` | Tows and impounds | Towed vehicles, impounds, tow logs, vehicle storage, tow truck records. |
| `fire_ems` | Fire and EMS incidents | Fire incidents, fire calls, EMS incidents, rescue, medical calls. |
| `employee_roster` | Employee rosters | Employee rosters, staff directories, officer lists, personnel lists. |
| `payroll` | Payroll and compensation | Payroll, salary, wages, compensation, earnings. |
| `overtime` | Overtime | Overtime pay, overtime hours. |
| `positions_orgchart` | Positions and org charts | Position classifications, job titles, org charts, department structure. |
| `pensions` | Pensions | Pension funds, retirement systems, pension payments. |
| `discipline` | Employee discipline | Employee discipline, suspensions, terminations, grievances, decertification. |
| `financial_disclosure` | Financial disclosures and ethics filings | Financial disclosure statements, ethics filings, conflicts of interest, gifts, honoraria. |
| `workforce_diversity` | Workforce diversity | Workforce diversity, EEO reporting, demographics of staff. |
| `checkbook_vendor` | Checkbook and vendor payments | Checkbook / spending data, vendor payments, disbursements, payments to vendors. |
| `contracts_procurement` | Contracts and procurement | Contracts, procurement, solicitations, bids, awards, RFPs. |
| `purchase_orders` | Purchase orders | Purchase orders. |
| `budgets` | Budgets | Budgets, budget documents, appropriations, operating and capital budgets. |
| `grants` | Grants | Grants, grant awards, grant payments. |
| `lawsuits_claims` | Lawsuits, claims and settlements | Lawsuits, litigation, claims, settlements, tort claims, court judgments against/for the government. |
| `surplus_auctions` | Surplus and auctions | Surplus property, auctions, asset disposal, sales of government property. |
| `lobbyists_campaign_finance` | Lobbyists and campaign finance | Lobbyists, lobbying disclosures, campaign finance, contributions. |
| `vehicle_inventory` | Government vehicle inventory | Government vehicle inventory/fleet registries, agency vehicles, fleet lists. |
| `fuel` | Fuel transactions | Fuel purchases, fuel transactions, gallons, fuel cards. |
| `fleet_maintenance` | Fleet maintenance | Vehicle maintenance, repairs, work orders for fleet vehicles. |
| `avl_gps` | AVL/GPS vehicle location feeds | Automatic vehicle location (AVL) feeds, real-time vehicle GPS, vehicle tracking locations. |
| `equipment_registry` | Equipment and asset registries | Equipment and asset registries, inventory of tools/equipment, capital assets. |
| `parking_citations` | Parking citations | Parking citations/tickets, parking violations, parking ticket data. |
| `traffic_cameras` | Traffic camera catalogues | Traffic camera locations/inventories, speed camera locations, CCTV traffic camera registries. |
| `traffic_crashes` | Traffic crashes | Traffic crashes, collisions, accidents, crash reports. |
| `redlight_speed_citations` | Red-light and speed camera citations | Automated enforcement citations from red-light and speed cameras, photo enforcement violations. |
| `street_maintenance` | Street maintenance | Street maintenance, potholes, roadwork, pavement, street repair, pothole reports. |
| `meetings_minutes` | Meeting agendas and minutes | Meeting agendas, minutes, council/commission meetings, public meeting records. |
| `foia_logs` | Public records (FOIA) request logs | Public records / FOIA request logs, freedom of information requests. |
| `building_permits` | Building permits and code enforcement | Building permits, code enforcement, inspections, violations, permits. |
| `business_licenses` | Business licenses | Business licenses, business registrations, active businesses. |
| `property_assessments` | Property assessments | Property assessments, assessed value, parcel data, property tax, parcels. |
| `health_inspections` | Health inspections | Health inspections, restaurant inspections, food safety, health scores. |
| `311_requests` | 311 requests | 311 service requests, non-emergency service calls. |
| `court_cases` | Municipal court cases and dockets | Municipal court cases, dockets, court records, criminal/traffic court case data. |
| `elections` | Elections | Elections, voting results, ballots, voter registration, polling places, campaign data. |

## Coverage statistics (this run)

- **Catalog cells queried:** us
- **Domains discovered:** 12
- **Domains processed:** 12
- **Domain-list source:** {"us": "explicit-list"}
- **Total datasets (sum of per-domain counts):** 13,249
- **Jurisdictions by output bucket:**
  - `CA`: 1
  - `CO`: 1
  - `IL`: 1
  - `MD`: 1
  - `MI`: 1
  - `NY`: 2
  - `OR`: 1
  - `TX`: 1
  - `WA`: 2
  - `federal`: 1

### Domains with ≥1 matching dataset, per record type

| key | Domains with match | Datasets listed |
|---|---|---|
| `cad_calls_911` | 4 | 10 |
| `arrests_bookings` | 6 | 16 |
| `use_of_force` | 2 | 6 |
| `traffic_stops` | 2 | 2 |
| `officer_involved_shootings` | 0 | 0 |
| `citizen_complaints` | 7 | 19 |
| `training_certifications` | 9 | 19 |
| `alpr_surveillance` | 4 | 9 |
| `body_camera` | 0 | 0 |
| `jail_population` | 5 | 8 |
| `crime_stats` | 9 | 27 |
| `tows_impounds` | 3 | 4 |
| `fire_ems` | 11 | 29 |
| `employee_roster` | 9 | 20 |
| `payroll` | 11 | 30 |
| `overtime` | 3 | 5 |
| `positions_orgchart` | 7 | 21 |
| `pensions` | 1 | 3 |
| `discipline` | 5 | 11 |
| `financial_disclosure` | 6 | 14 |
| `workforce_diversity` | 11 | 29 |
| `checkbook_vendor` | 12 | 36 |
| `contracts_procurement` | 10 | 29 |
| `purchase_orders` | 1 | 1 |
| `budgets` | 7 | 18 |
| `grants` | 9 | 21 |
| `lawsuits_claims` | 8 | 20 |
| `surplus_auctions` | 6 | 11 |
| `lobbyists_campaign_finance` | 8 | 22 |
| `vehicle_inventory` | 3 | 8 |
| `fuel` | 9 | 23 |
| `fleet_maintenance` | 8 | 18 |
| `avl_gps` | 0 | 0 |
| `equipment_registry` | 6 | 12 |
| `parking_citations` | 4 | 6 |
| `traffic_cameras` | 2 | 4 |
| `traffic_crashes` | 7 | 17 |
| `redlight_speed_citations` | 1 | 3 |
| `street_maintenance` | 4 | 12 |
| `meetings_minutes` | 6 | 14 |
| `foia_logs` | 4 | 7 |
| `building_permits` | 11 | 31 |
| `business_licenses` | 9 | 24 |
| `property_assessments` | 9 | 23 |
| `health_inspections` | 9 | 19 |
| `311_requests` | 3 | 7 |
| `court_cases` | 5 | 7 |
| `elections` | 7 | 18 |

### Jurisdictions per output file

- one file per US state/territory + `federal.md` + `non-us-eu.md` + `unknown.md`
- `index.json` — compact machine-readable index

## Limits — exactly what could NOT be covered

- **`/domains` endpoint.** The Discovery spec documents `GET /api/catalog/v1/domains`, but some Tyler cells answer **404** for it. When so, domains are derived by catalog scanning (see source above). The scan is capped by the API's **global 10 000-result window** (`resultSetSize` max 10000, `offset` max 10000); a cell with >10 000 datasets cannot be fully enumerated this way, and domains are counted by scanning, which can **undercount** `asset_count`. With `/domains` working, counts are authoritative.
- **Per-domain paging cap.** `offset` ≤ 10000 per domain; a single domain with >10 000 datasets is truncated. `dataset_count` vs `dataset_count_discovered` in `index.json` shows it.
- **`only=dataset`.** Non-tabular assets (maps, stories, charts, dashboards, filtered views, files, hubs) are excluded by requirement; they are real published content but not datasets.
- **Row counts.** Not in Discovery; taken from SODA `count(*)`. Some portals disable SODA for a dataset, or count slowly/time out → `null`. "Rows" may differ from a portal's displayed count if it counts differently. `--counts off` omits.
- **Update frequency** is only present when the publisher sets `Metadata_Frequency`; otherwise `n/a`. **License** only when `metadata.license` is set; `n/a` ≠ public domain. Absence of a license is NOT permission; check the portal's Terms of Use.
- **Jurisdiction mapping is heuristic.** Socrata gives no authoritative state field. State is inferred from domain TLD (`.us`/`.gov`), domain name, and `attribution`, plus a curated federal seed. Ambiguous domains are `state: "unknown"` (see `unknown.md`); **not fabricated**. Jurisdiction *name* uses `attribution` when short, else derived from the domain.
- **Federal vs state.** `.gov` agencies without a state code are treated as `federal`; `.mil` likewise; `.gov.<cc>`/`.gouv.*`/`.gob.*` etc. are **non-US**. Curated seed list is not exhaustive.
- **Non-US/EU.** One bucket `non-us-eu.md`. EU-cell (`api.eu.socrata.com`) domains are always non-US. Non-US TLDs are listed; a non-US `.com`/`.org` on the US cell that can't be proven non-US stays in US buckets with `state: unknown` — see `unknown.md`.
- **Classification is keyword matching**, not semantic. False positives/negatives happen; `matched_keywords` + `score` are included for audit. "Best matching" = highest score, not guaranteed perfect. Record types with no match are listed as "No matching dataset found."
- **Private/unpublished assets.** Only anonymously-viewable public datasets are returned; drafts, private, unapproved, hidden are excluded by the API. `X-App-Token` does not expand visibility for domains that haven't granted it.
- **Rate limits.** ≤1 req/s here; Socrata may still 429 under load (retried w/ backoff). Large cells need a full-run with `--resume`.
- **Freshness.** `last updated`/`update frequency` are as-published; datasets themselves are not validated. This run's timestamp above; re-run to refresh.
- **Counts verified by hand.** See "Verification" in the accompanying report; `index.json` `dataset_count` is independently re-checkable via `GET /api/catalog/v1/domains/<domain>/facets`.
