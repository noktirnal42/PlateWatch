# FEED-SOURCES.md — public camera feeds and reference data the app suite can ingest

> **Current Hub status (2026-10-15):** [repair evidence](HUB-REPAIR-2026-10-15.md) supersedes older
> implementation/reachability notes. Snapshot feeds analyze in the background; HLS decodes on demand for
> the selected Live source. NV511 snapshots/HLS and real installed-app video analysis are verified.
> Human-reviewed terms, manifest policy, source-specific gates and shared structured-data redaction remain in force. Local Review crops are preserved intact under LEGAL-ETHICS Rule 1.
> Full child-playlist/CDN/segment policy enforcement and raw RTSP transport remain open.



Reference for the macOS Hub (and any future ingest service) as it grows from handheld capture to **public feeds**:
state/municipal/federal cameras, business livestreams that are open to the public, and the non-video data used to
cross-reference what the cameras see. Written 2026-10-13. Companion to [CAMERA-SOURCES.md](CAMERA-SOURCES.md) (how frames
arrive), [ACCOUNTABILITY-DATA.md](ACCOUNTABILITY-DATA.md) (records about agencies/people) and
[LEGAL-ETHICS.md](LEGAL-ETHICS.md) (what may be persisted).

**Confidence labels** — ✅ verified by reading an official page · 🔎 found in web search, not opened or not confirmed ·
⚠ conflicting or unverified · ❌ attempted and failed. **Nothing here is legal advice.** Public *viewing* is not a
licence to copy, store or redistribute: every source needs its terms recorded before it is enabled.

## 1. What image quality does to us (measured) — design for this first

Public feeds are **low resolution** (typically 352×240 – 704×480, snapshots every 5 s – 3 min, heavy JPEG). We simulated
that on the 62-image eval corpus (`scripts/degrade_corpus.py`; profiles are rough, the trend is what matters):

| Quality | Fleet recall | incl. review queue | Precision / civilian FP | Plate reads (with plate model) | Identity fully correct |
|---|---|---|---|---|---|
| original | 63 % | 76 % | 100 % / 0 | 19/62 | 5/15 |
| ~720p, q60 | 57 % | 78 % | 100 % / 0 | 14/62 | 7/15 |
| ~480p, q40, blur, noise | **35 %** | 59 % | 100 % / 0 | 10/62 | 1/15 |
| ~240p, q30, blur, noise | **7 %** | 41 % | 100 % / 0 | 1/62 | 0/15 |

**By the vehicle's own pixel size** (what actually matters — a 1080p frame can hold a 50 px vehicle). Fleet detection pooled over the four
quality levels, n = 192 fleet vehicles, grouped by the main vehicle's long side in the frame:

| Main-vehicle long side | Fleet detected |
|---|---|
| < 400 px | 3/55 (**5 %**) |
| 400–899 px | 17/49 (**35 %**) |
| 900–1399 px | 27/46 (**59 %**) |
| 1400+ px | 27/42 (**64 %**) |

So `AnalysisTier.tier(forVehicleLongSide:)` uses 900 / 400 px, and the Hub takes the **worse of frame tier and vehicle tier** whenever the
vehicle detector supplies real boxes (without it the "vehicles" are pseudo-boxes grown from text regions, so their size is meaningless).

Consequences for the Hub:
1. **Lettering and plates stop being readable below ~480p.** The text-first pipeline that works on phone photos mostly
   fails on far-field traffic cameras. Precision stays 100 % (the gate is conservative), but recall collapses.
2. **Vehicle appearance must carry more weight** at low resolution (class cue, light bars, livery colour) — that is why the
   vehicle-crop fleet classifier matters (MODEL-TRAINING §7), and why its false-positive behaviour needs the same scrutiny.
3. **Tiered handling per source:** record each feed's native resolution in the registry; run the "thorough" text path only
   where pixels allow; otherwise route to the review queue with the appearance cue instead of pretending to read text.
4. **Aggregate, don't individuate.** At feed quality the honest output is "a police-type vehicle passed camera X at time T",
   not an identity. Identity claims need the markings and must carry `needsReview` (see IDENTITY.md).

## 2. Location comes from the source (see IDENTITY.md)
Feed frames have **no phone GPS and no EXIF**. The camera's catalogued position is the location hint for the identity
resolver (`PublicFeedSource.geohash6`, already mandatory). A source without a trustworthy position must not be enabled for
identity (only for aggregate counts).

**Implemented (PR #11):** `IdentityResolver.syncIdentity(vehicle:markings:confidence:location:forceReview:)` is the one
rule for what identity may leave the device; the Hub uses it with the operator-set camera geohash (`hubGeohash6`, now loaded at
launch) and the frame's `AnalysisTier`: **full** (≥ 960 px) may confirm an identity; **reduced** (480–959 px) is forced to review with
the registration withheld; **appearanceOnly** (< 480 px) asserts no identity. Verified on the Minneapolis photo: no camera location →
`US-??/minneapolis/police`; camera geohash in Minneapolis → `US-MN/minneapolis/police`; the same photo at 704 px → no hit (the recall
cliff). Still to do: per-source location for the feed *pollers* (the Hub's single `homeGeohash6` is for folder/HTTP ingest) and
enforcing `PublicFeedSource.mayBeAnalysed` before any poll.

## 3. Camera / live-feed sources

### 3a. State DOTs and 511 systems (the main source)
| Source | Access | Terms / notes | Status |
|---|---|---|---|
| **Caltrans CCTV** (CA) | Statewide catalogue via the Commercial Wholesale Web Portal (CWWP2, JSON/XML/CSV per district) and an ArcGIS layer (`CHhighway/CCTV`) with fields incl. `currentImageURL`, `streamingVideoURL`, `inService`, `currentImageUpdateFrequency`. No key documented | Published "so third-party developers can integrate". Caltrans disclaims accuracy/liability; ArcGIS item © State of California, licence field unspecified; a 1997 CHP/Caltrans agreement about real-time CCTV may still restrict rebroadcast of non-public-record info. Many sites have limited comms so stills update slowly and video is often absent | 🔎 docs only. ❌ **`cwwp2.dot.ca.gov` refused connections and `gisdata.dot.ca.gov` timed out from our development machine** (direct curl and the web fetcher), so the real JSON keys were **not** verified — test from the Hub's network. Contact: Caltrans GIS (listed on the dataset) |
| **Iowa DOT** | Open-data CSV with image **and video** URLs | Iowa DOT announced a camera video-system migration (May 2026) that changed image/video URLs — never hard-code URLs, re-read the catalogue | 🔎 |
| **Oregon TripCheck** | API with a CCTV inventory including a still-image URL per camera; inventory refreshed daily | Access terms not seen — check whether registration is required | 🔎 |
| **Ohio OHGO** | API with a **key** (register); camera snapshots refresh ~5 s | Key + terms | 🔎 keyed |
| **Utah UDOT** | API with a **key**, 10 calls / 60 s; separate public ArcGIS layer lists camera metadata (images unverified) | Key + throttle | 🔎 keyed |
| **511NY / 511 WI / 511 GA / other 511 platforms** | Common platform: developer key, ~10 calls/60 s throttle | Per-state agreement; **keyed** | ✅ (511NY docs read earlier) / 🔎 others |
| **WSDOT** (WA) | Traveler Information API needs a free AccessCode | | ✅ earlier |
| **MnDOT / 511mn** | ~1,100 cameras on 511mn.org; **no official developer documentation found**; image endpoints would have to be read from the site's own network calls or obtained from MnDOT | Treat as ask-first | 🔎 |
| **PennDOT** | Feeds by registration request, no charge | | 🔎 |
| **Massachusetts (Mass511)** | Highway data for developers via a partner (TrafficLand): live JPEG, ~1 frame / 120 s | Partner terms | 🔎 |
| **TxDOT / Houston TranStar / CDOT (CO) / GDOT (GA)** | Public viewing sites; snapshots every ~3 min (TranStar); TranStar says it records nothing; CDOT stills every few minutes; GDOT 511GA has a documented API (key status unconfirmed) | TranStar's terms reportedly forbid framing/linking individual images without permission; **no keyless licensed image endpoint confirmed** | 🔎 / ⚠ |

Rule (unchanged): **keyless, published-for-public-use image URLs first; keyed feeds only after the owner registers and accepts
the agreement; ask-first agencies only with written permission.** Respect each agency's refresh interval as a *floor*.

### 3b. Municipal
| Source | Notes | Status |
|---|---|---|
| **City of Austin** — "Traffic Cameras" on the open-data portal | Listed **Public Domain**, CSV/JSON/GeoJSON/KML; described as for monitoring live conditions. Whether image URLs need a key not verified | 🔎 best-licensed lead |
| **City of Seattle** | Open-data terms say free to use and share; SDOT camera layer is locations; highway stills come from WSDOT, SDOT street cams are live video | 🔎 |
| **Washington DC** (DDOT) | Traffic-camera layer on opendata.dc.gov (ArcGIS API) | 🔎 |
| **Calgary / Ontario (Canada)** | Open "Traffic Cameras" datasets — out of USA scope, useful as format references | 🔎 |
| **Chicago** | Portal holds *enforcement* camera locations/violations (red-light, speed) — **not** traffic-monitoring images; do not use enforcement-camera imagery | ✅ scope note |
| **NYC DOT TMC** | Large public webcam network; **terms and API shape not confirmed** | ⚠ |
| **Transit agencies** (buses/stations), **port & airport authorities**, **toll authorities** | Often publish cams or GTFS-realtime vehicle positions; per-agency terms | ⬜ to research per target |

### 3c. Federal
| Source | Notes | Status |
|---|---|---|
| **USGS** (volcano/river/glacier cams; e.g. HVO webcam API) | API returns **metadata**; some cameras are partner-sponsored (e.g. state DOT) with different rights; USGS says its APIs carry no guarantee of continued support. Mostly irrelevant to *vehicles* — useful as a test of the HLS/stills plumbing | 🔎 |
| **FAA Weather Cameras** (weathercams.faa.gov) | Stills ~10 min; "situational awareness only"; some cameras belong to third-party hosts who may hold rights; no public API seen | 🔎 low relevance |
| **NOAA / NWS** | Some lab webcams "as is, entertainment only"; NWS pages link FAA cams | 🔎 low relevance |
| **NPS** | Park webcams (partner-operated mix); no API/terms found | ⚠ |
| General rule | US federal works are generally not copyrighted, but partner/third-party cameras and aggregators can set their own terms — check the specific camera page | ✅ principle |

### 3d. Aggregators that could bootstrap a catalogue (verify before use)
- **bzsasson/traffic-camera-sources** (GitHub) — registry of official US feeds, camera locations as GeoJSON, measured per-state uptime; its own files CC BY 4.0, camera records keep the operating agency's attribution; some sources "no open-data licence stated". 🔎 Good seed for a `feeds.json`; re-verify each entry's terms.
- **TrafficLand API** — commercial aggregator of DOT cameras (docs at api.trafficland.com). Commercial terms. 🔎
- Third-party "live camera" sites (several SEO pages surfaced) — **not sources**; ignore.

### 3e. Civilian / business livestreams "open for public viewing"
Public viewability ≠ reuse rights. Default **excluded unless the owner permits**:
| Source | Why |
|---|---|
| **Windy Webcams API** | Official API; must show images only as delivered, link back and credit Windy; Windy can terminate any time; redistribution reportedly requires a paid plan (a staff forum post says ~9,990 €/yr — confirm); webcam *owners* can opt out of the API. Fine for a viewer, **not** for bulk analysis/storage without a licence |
| **EarthCam** | Revenue model is licensing its content; ToS governs viewing/sharing; licensing required for rebroadcast. Ask first |
| **YouTube / other platform livestreams** | Platform ToS (as summarised by secondary sources) prohibit automated access/scraping; use the official API only for metadata. Do not capture frames without the channel owner's written permission |
| **University / business webcams** | Terms vary (e.g. one university allows broadcast for 7 days with attribution, restricts commercial use). Per-camera permission |

### 3f. Hard exclusions
- **Unsecured / unlisted IP cameras** (default-credential or open-port devices, index sites like Insecam/Shodan-style) — *not* "public viewing"; accessing them is not authorised. Never ingest.
- **Enforcement cameras** (red-light/speed/ALPR networks run by police) and any feed not published for general public viewing.
- Sources whose terms forbid automated use or storage, and any that require a login the project does not hold.

### 3g. First live pilot — City of Austin (2026-10-13)
Research (docs/research/FEED-RESEARCH-MUNICIPAL-STATE.md) found **Austin** the cleanest keyless source: Socrata dataset `b4k4-adkb`
(listed Public Domain) with `camera_id`, `location` (GeoJSON point), `camera_status`, `screenshot_address` (image URL on
`cctv.austinmobility.io`). **Verified live:** the catalogue query returned records with those fields, and one still from each of 5
cameras fetched (1 request/s, identifying User-Agent, kept locally, **not committed**).
- Frames are **1920×1080 JPEG, 110–235 KB** → analysis tier `full` by pixel count — but the scenes are wide night-time intersection
  views where vehicles are a few dozen pixels tall. Pipeline result on the 5 frames: **0 fleet hits, 0 plates, 0 false positives, 0.46 s/image.**
  So resolution *per vehicle*, not frame size, is what limits reading — the tier thresholds should eventually use the vehicle box size too.
- At least one camera (Cesar Chavez / IH-35) **masks vehicles and pedestrians with grey blobs** before publishing: the operator is
  privacy-masking at source; analysing a masked region is pointless and arguably against the operator's intent. Detect and skip.
- The image host's own terms (austinmobility.io) were **not read** — only the dataset's Public Domain listing — so `automatedUseAllowed`
  stays false until a person reads them. Pilot polling beyond a handful of frames should wait for that.
- Other findings (research file): Seattle (REST layer 500'd; licence unread), Iowa (open portal; no licence text found; bans bots/framing),
  Oregon TripCheck / Georgia / Arizona keyed, NYC & PennDOT agreement-based, **Houston TranStar prohibits redistribution/framing without
  TxDOT's written consent, Minnesota has no developer access, DC lists locations only**; Caltrans/Michigan/CO/VA/IL/NJ could not be verified.

## 4. Reference / cross-referencing data (no video)
| Source | Use | Access | Status |
|---|---|---|---|
| **US Census Gazetteer** (already used) | place↔state↔lat/lon for identity | public domain download | ✅ in repo |
| **NHTSA vPIC** | VIN/make/model decode | free API, no registration; run big batches off-peak | 🔎 |
| **USAspending API** | federal contracts/grants (fleet/equipment procurement trail) | free, unauthenticated REST + bulk download | 🔎 |
| **SAM.gov** | entity/exclusion lists | **needs account + API key**; monthly bulk extracts | 🔎 keyed |
| **HIFLD law-enforcement locations** | agency points (name/county/state) | public ArcGIS layer, ≤2,000 per query; built on 2008–09 BJS data (stale); sources disagree on federal coverage | ⚠ |
| **FBI ORI / Crime Data Explorer** | agency identifiers | no current official bulk list found; CDE API needs a key; ORIs are CJIS-assigned | ⚠ |
| **GSA fleet (FAS)** and state fleet lists (e.g. California State Vehicle Fleet), NYC *Fleet Daily Service Report*, Montgomery County, Seattle active fleet, MTA police fleet inventory | rosters of public vehicles (unit numbers, makes) → roster matching | Socrata/ArcGIS portals, open licences vary | 🔎 (importers exist for GSA; others to add) |
| **State POST registers, CourtListener/RECAP, agency budgets** | accountability records (see ACCOUNTABILITY-DATA.md) | per source | per that doc |
| **OpenStreetMap / Wikidata** | stations, agency names, boundaries | ODbL / CC0 | 🔎 |

## 5. What the Hub's source registry must record (design requirements)
Extend `PublicFeedSource` (already: id, name, url, kind, refreshInterval, geohash6, citation, termsNote) with:
1. `terms`: licence class (`publicDomain` / `openLicence` / `permissioned` / `keyed` / `askFirst`), **URL of the terms page and the date read**, attribution text, and `automatedUseAllowed` (bool, default false until a human confirms).
2. `nativeResolution` and `expectedCadence`, so the pipeline picks the analysis tier (§1) and never polls faster than the floor.
3. `locationConfidence` (surveyed / approximate / unknown) — gates identity (§2).
4. `credentialRef` (keychain item, **never** in the repo) for keyed feeds; `.gitignore` already excludes key material.
5. Health: last success, consecutive failures, back-off; auto-disable on 403/429/terms change.
6. `retention`: frames are analysed in memory and **discarded**; only gate-approved sightings persist (LEGAL-ETHICS), exactly like handheld capture. Agencies that say they do not record (e.g. TranStar) must not become a de-facto archive through us.

Operational rules: identify ourselves in the User-Agent with a contact URL; honour `robots.txt`; one request at a time per host;
exponential back-off; cache catalogues (daily at most); re-read catalogues instead of hard-coding image URLs (Iowa changed URLs in 2026).

## 6. Growing the database safely ("quickly increase datasets and cross-references")
- Feed sightings feed **aggregates first** (counts by agency/type/camera/hour) and the existing moderation path for anything
  individual; no plate or identity is persisted below the `RedactionGate` bar, regardless of source.
- Training data from feeds: only with terms permitting it. Prefer sources whose licence allows derived datasets; keep the per-image
  licence in the manifest (as `scripts/crawl_commons_*.py` do). Frames from `askFirst`/platform sources never enter training sets.
- Cross-reference keys: `agencyKey` (`US-MA/waltham/police`), camera id, geohash, time bucket — never a person.

## 6b. Legal constraints found in research (not legal advice) and what the Hub implements
Full notes with VERIFIED/UNVERIFIED labels: [research/FEED-LEGAL-RESEARCH.md](research/FEED-LEGAL-RESEARCH.md). Headlines:
- **Several states regulate ALPR use by *any person*.** Maine (29-A MRSA §2117-A, Class E crime, verified) and New Hampshire
  (RSA 261:75-b, law enforcement only, verified) are the highest risk; Arkansas, Idaho, Kentucky, Connecticut reported (unverified).
  Whether plate OCR on a third-party DOT feed is "use" is **an open question for counsel**.
- Some DOTs say they **do not record** (Iowa, Arkansas, Houston TranStar): a project that stores frames creates a record the agency
  says it does not hold. Iowa bans bots/framing; Arkansas bans embedding and requires the owner's logo; PennDOT limits use to
  showing current traffic. CFAA risk for polling public pages looks low (Van Buren, hiQ — 9th Cir. only) but contract/state-law claims remain.
- No statute found banning publication of police-vehicle locations; confidential/undercover plates are protected; doxxing laws target home addresses.
- The feed/analysis pipeline does no face/person/biometric processing (vehicle-class detectors only), which keeps capture and sighting analysis outside BIPA/CUBI/RCW 19.375. Official identification is a separate `AccountabilityKit` path: off by default, on-device only, and gated by LEGAL-ETHICS Rule 6 (counsel review per jurisdiction before enabling).

| Guardrail | Status |
|---|---|
| **Jurisdiction gate: plate recognition off in/near ME, NH (verified) and AR, ID, KY, CT (pending counsel), and when the location is unknown** | ✅ `PlateKit.JurisdictionPolicy` + `AnalysisContext.readPlates`; the Hub skips plate detection/OCR entirely (not just hides it); 30 km border margin; verified: Maine camera → fleet hit from lettering, 0 plates |
| No raw-frame retention | ✅ Hub analyses in memory / deletes folder drops after analysis; HTTP bodies never written. Pollers must keep this |
| Plate text persisted only for fleet-gate sightings, registration redacted below the bar | ✅ (RedactionGate / `syncIdentity`) |
| Terms recorded and human-confirmed before any poll | ✅ `FeedTerms` + pollers refuse unconfirmed sources |
| Resolution-tiered identity (low-res frames never assert identity) | ✅ `AnalysisTier` |
| Handheld iPhone capture under the same jurisdiction policy | ⬜ not applied yet — open question for counsel (the *user* operates it) |
| Aggregation delay (24–72 h), ~1 km coarsening, k-suppression, no live police map | ✅ REST server: `PublicationPolicy` (default 24 h delay, max 720), geohash-6 cells, `KAnonymity` on aggregates; the CloudKit publisher applies the same delay and never copies exact coordinates, heading or device hash (2026-10-18). Hosted deployment still open |
| Exclude unmarked/undercover, SWAT/protective, school buses with children, ambulances with patients | ◐ server gate forces moderator review (never auto-confirm, no exact geo) when markings, class or note contain sensitive whole words; a trained classifier for these classes is still open; unmarked vehicles are already undetectable from text |
| TTL: 21 days full precision then aggregates; access audit log; takedown channel + tombstones | ✅ REST server: 21-day purge (`RetentionJob`), `audit_log`, public `/v1/takedowns` + moderator resolution, content-free `tombstones` that block re-ingest of a withdrawn observation (2026-10-18); CloudKit records are withdrawn by `publish-cloudkit` before the row is purged |
| robots.txt, identifying User-Agent with contact URL, stop-and-flag on 403/429 (no IP rotation) | ✅ `RobotsPolicy`/`RobotsCache` (RFC 9309; Nemotron 3 Ultra, reviewed) gate every poll; 401/403/429/network error on `robots.txt` ⇒ do not fetch; 5xx defaults closed, with only the cited Caltrans image-path exception described below; transient failure cached 60 s; actual auth/rate refusal 10 min; Hub UA names the project and repo; image-level 403/429 ⇒ existing back-off/suspension. Verified: blocked camera 0 requests, `robots.txt` fetched once |

## 7. Open items / next research
1. **Verify the Caltrans CWWP2 JSON and one keyless snapshot URL from the Hub's own network** (our dev machine could not reach it), then build the first end-to-end pilot (catalogue → poll → analyse → aggregate) with 5–10 cameras.
2. Confirm **Austin** image URLs are keyless and read its terms page; confirm **Iowa** CSV fields; check **TripCheck** registration.
3. Research per-target: municipal (NYC TMC, DC, Houston, Denver), transit/port/airport/toll authorities, county sheriffs/OEMs that publish cams.
4. Decide with the owner: which `keyed` platforms to register for; whether to request written permission from `askFirst` operators.
5. Build the registry fields in §5, the per-tier analysis switch (§1), and run `EvalHarness` on **recorded real feed stills** (saved under `eval/feeds/`, gitignored) once any feed is reachable — the degraded corpus is only a proxy.

## Sources
- Caltrans CWWP2 portal — https://cwwp2-ssl.dot.ca.gov/sitemap.xml ; ArcGIS CCTV layer — https://gisdata.dot.ca.gov/arcgis/rest/services/CHhighway/CCTV/FeatureServer/0 ; Caltrans D2 camera FAQ — https://dot.ca.gov/caltrans-near-me/district-2/d2-popular-links/d2-traffic-camera-faq
- Austin traffic cameras — https://data.austintexas.gov/Transportation-and-Mobility/Traffic-Cameras/b4k4-adkb ; Seattle open data — https://data.seattle.gov/ ; DC — https://opendata.dc.gov/datasets/DCGIS::traffic-camera/api ; Houston TranStar FAQ — https://www.houstontranstar.org/faq/webfaq.aspx
- Iowa DOT camera system notice — https://iowadot.gov/news/2026-05-28/media-advisory-iowa-dot-updates-traffic-camera-video-system-data-feed-usersdevelopers ; OHGO API — https://publicapi.ohgo.com/docs/resources ; TripCheck API — https://tripcheck.com/Pages/API ; UDOT API — https://udottraffic.utah.gov:443/developers/doc ; 511NY — https://511ny.org/developers/doc ; 511WI — https://511wi.gov/developers/doc ; 511GA — https://511ga.org/developers/doc ; Mass highway data — https://www.mass.gov/service-details/highway-data-for-developers ; PennDOT — https://www.pa.gov/services/penndot/request-access-to-transportation-related-data-feeds.html
- Aggregators: https://github.com/bzsasson/traffic-camera-sources ; https://api.trafficland.com/docs
- Federal: USGS HVO webcam API — https://volcanoes.usgs.gov/vsc/api/hvoWebcamsApi ; USGS webcams — https://www.usgs.gov/mission-areas/natural-hazards/multimedia/webcams ; FAA weather cameras — https://www.faa.gov/about/office_org/headquarters_offices/ato/service_units/systemops/fs/alaskan/weather_cams ; NOAA GLERL disclaimer — https://www.glerl.noaa.gov/metdata/docs/webcam_disclaimer.html
- Business livestreams: Windy webcam terms — https://account.windy.com/agreements/webcams-terms-of-use ; EarthCam ToS summary — https://tostracker.app/document/earthcam
- Reference data: NHTSA vPIC — https://vpic.nhtsa.dot.gov/api/ ; USAspending — https://api.usaspending.gov/docs/endpoints ; SAM.gov entity API — https://open.gsa.gov/api/entity-api ; HIFLD law enforcement (OSM wiki) — https://wiki.openstreetmap.org/wiki/HIFLD/Law_Enforcement ; fleet datasets — https://catalog.data.gov/dataset/city-and-county-vehicle-inventories-f07a0 and https://catalog-beta.data.gov/dataset/new-york-city-fleet-daily-service-report

## 8. More catalogues importable from the Hub (2026-10-14)

Hub → Public feeds → **Add cameras** imports these (each camera arrives *unconfirmed*; review the image host's terms before anything
is polled). Verified by live requests; full notes and the sources that did **not** qualify (key required, video-only, robots
`Disallow: /`, unclear terms) are in [research/FEED-RESEARCH-MORE-SOURCES.md](research/FEED-RESEARCH-MORE-SOURCES.md).

| Source | Cameras | Licence (as published) | Note |
|---|---|---|---|
| City of Austin (Socrata) | ~820 | Public domain | Image host is S3/CloudFront: a missing `robots.txt` answers 403 `AccessDenied` and is treated as "no robots.txt" |
| Caltrans CWWP2 (CA) | ~3,400 | Public domain (Caltrans Conditions of Use) | `robots.txt` answers HTTP 500; cited, scoped image-path exception (below), still requires human terms review |
| WSDOT (WA, ArcGIS) | ~1,700 | **No open licence**: "low volume" use only | Review carefully; many images are served from tripcheck.com |
| Iowa DOT (ArcGIS) | ~1,300 | CC BY 4.0; site terms cap automated request rates | Per-host pacing is 1 request/s |
| Oregon TripCheck | 1,161 views at audit | Attribution required; human review | Official JSON inventory, 300-second floor |
| Utah UDOT public GIS | 482 at audit | Unknown until human review | Known retired snapshot URLs migrated to current HTTPS UDOT host |
| New Mexico NMRoads | 185 enabled fixed cameras at audit | Unknown until human review | Official catalogue and HTTPS image proxy, 300-second floor |

Not imported yet (open data but outside the US fleet focus or needing a decision): Toronto, Calgary (licence text unreadable),
Singapore, Hong Kong, Finland Digitraffic. Do **not** poll: Illinois Gateway images (robots `Disallow: /`), Michigan, Kentucky,
Tennessee (robots disallow), NYC DOT (cease-and-desist history; ask first), Houston TranStar (no redistribution).

## 9. Austin pilot result (2026-10-14)

39 frames sampled evenly across the 822 confirmed Austin cameras (one request per second, identifying User-Agent, saved only to the
gitignored `eval/feeds/austin/`), analysed with `EvalHarness --survey` (YOLOv8n vehicle detector, plate reading off):

| | |
|---|---|
| Frames | 39 (33 at 1920×1080, 6 at 320×176) |
| Frames with at least one vehicle | 33 |
| Vehicles detected | 250 |
| Fleet hits / review candidates | **0 / 0** |

Consistent with §1: these are wide intersection views with small vehicles, so door lettering is unreadable and nothing reaches the fleet
gate. Austin is useful for traffic-volume and appearance-level work, not for agency identification; expect real fleet hits only from
cameras with close, low-angle views of one lane. Without the vehicle detector loaded the baseline finds **no** vehicles at all in these
frames (it grows vehicles from text regions), so the Hub's "CoreML active (N models)" status matters.

Rerun: `eval/harness/.build/release/EvalHarness eval --survey eval/feeds/austin --models models/cache --tasks vehicle-detection`.

## 10. Caltrans fallback, local block and Live semantics (2026-10-14)

CWWP2 explicitly publishes CCTV data for third-party application integration ([operator documentation](https://cwwp2.dot.ca.gov/documentation/cctv/cctv.htm)). On the audit date its robots endpoint returned HTTP 500 while documented JSON and JPEG endpoints responded. `PublicAPIPermission.caltransCCTV` records a `SourceCitation` and permits **only** HTTPS, default/443 port, exact host `cwwp2.dot.ca.gov`, district 1–12 `/data/dN/cctv/image/` branches, and only when robots returns an actual 5xx. This is an intentional, operator-publication exception to normal [REP 5xx failure handling](https://www.rfc-editor.org/rfc/rfc9309.html). It is not a blanket 5xx allow rule. A valid Disallow, authentication/rate refusal, wrong host/path or TLS/network error is not overridden. Default `RobotsCache` users have no exception unless explicitly configured. Terms confirmation is a separate mandatory gate. The earlier narrow S3 missing-key rule remains unchanged.

Every host is checked before sources are labelled polling, with per-path rules and cancellation on stop/reload. A 200 HTML homepage is a failed robots fetch; UTF-8 BOMs are removed before parsing. Transient failures retry up to three times, then cache for one minute; actual 401/403/429 refusals retain a ten-minute backoff. Refresh now can immediately recheck an unavailable policy, without overriding a valid refusal. Per-host request scheduling is shared between previews and background polls, and cancelled waiters are removed.

⦸ blocks a source locally: its polling and in-flight previews stop; it disappears from All feeds and Favorites, but its star remains stored. Blocked → ↶ restores it after policy checks. Blocked sources cannot enter Live. No terms or upstream records are changed.

**Open in Live** displays the selected snapshot's analysis overlays. One first-frame preview uses the same policy/throttle; subsequent analysed frames come from the existing background poller, using the camera's own location and resolution rules. Raw frames are in memory; only the selected latest frame is displayed. Navigation retains the selected feed, while Close, Stop, blocking or permission revocation clears it. Fetched/Analysed times are local processing times, not verified upstream capture times. HLS uses the bounded live decoder and source-specific analysis; unselected streams remain idle. RTSP remains unsupported by the bundled transport. Canadian options were removed from the Hub menu; historical parsers remain compatible.

### Shared fetch-header and recovery follow-up

The canonical identifying User-Agent is `PlateWatchHub/0.1 (+https://github.com/noktirnal42/PlateWatch)`. Pangborn rejected the prior long prose comment with HTTP 403; both its robots file and image return 200 to the corrected native client. Shared `RobotsDecision` exposes allowed / disallowed / unavailable outcomes, so network/5xx/HTML failures no longer appear as a policy refusal. Manual refresh retries only unavailable policy lookups. This fixes the header/recovery issue across adapters without pretending real provider restrictions or outages cannot occur.


### NV511 and image-health recovery (2026-10-15)

The official NV511 camera API publishes independent snapshot and HLS URLs for each enabled view. Import
creates unconfirmed, cited entries and never writes the API key into media URLs or catalogue citations.
The owner confirmed review of the Nevada media hosts on this date. Several exact official Wowza origins
answer a missing robots route with a generic welcome page and HTTP 200. `PublicAPIPermission.nevada511Video`
provides a cited, host/path/HTTPS-scoped exception only for that recognized placeholder on published HLS
routes. Valid robots rules, authentication/rate refusals, unrelated HTML and TLS failures still stop access.
See the [repair record](HUB-REPAIR-2026-10-15.md) for scope, tests and the remaining segment-policy limit.

Camera HTTP/media/network failures now have separate diagnostics from unavailable policy lookups.
A successful Refresh now clears stale image failure state and restarts a suspended snapshot poller.
Received-frame timestamps represent receipt/processing, not a verified upstream capture time.

### Selective background analysis (2026-10-15)

Use the eye control beside a camera to watch it, or **Watch all favorites** to add
starred cameras to the selection. Opening Live temporarily includes that source.
An approved, unwatched source stays idle; its preview still works. Stars, watch
choices and blocks persist independently. HLS uses at most four concurrent decoders,
prioritizing Live; additional watched streams show a capacity wait. Closing Live
releases its temporary selection, while explicit watches continue in the background.

### HLS request mediation and receipt diagnostics (2026-10-15)

HLS now uses a loopback-only policy relay for playlists, media, keys and redirects.
Only URLs introduced by fetched playlists acquire capability routes, and every
upstream request must pass reviewed-origin and robots checks. Normal references,
byte ranges and bounded streaming are tested; variable substitution and content
steering are refused until supported. Favorites share two preview decoder slots,
separate from the four watched streams. See CONTINUATION-ROADMAP-2026-10-15.md for
limits, proof and the remaining sustained-pilot gate.

Live snapshot receipt time is separate from analysis time. Identical image bytes
retain their content-change time and eventually show an “image unchanged” notice.
This does not prove an upstream outage; a static scene can also stay identical.
Hashes/timestamps are transient local state and no additional image data is stored.

## Socrata app token (optional) — 2026-12-01

Socrata / Tyler Data & Insights portals (Austin and Calgary camera catalogues, the police-roster open-data importers) work
**without any key**. An *app token* only identifies this app so Socrata throttles it apart from the shared anonymous pool; it
unlocks no data. Add one only if imports fail with HTTP 429.

- Get one: Socrata's [Generating App Tokens and API Keys](https://support.socrata.com/hc/en-us/articles/210138558-Generating-App-Tokens-and-API-Keys)
  (Developer Settings on your portal account). Make a **separate token named for PlateWatch**; do not reuse another app's.
  You need the *app token* (a short string), not the key-ID/secret pair, which is for writes and private data.
- Enter it in Hub → Settings → Source API keys → "Socrata open-data portals". It is stored in the Keychain only
  (this device, when unlocked); never in the repo, UserDefaults, logs or chat.
- Implementation: `AccountabilityKit.SocrataAppToken` attaches `X-App-Token` only to **https** requests whose path starts with
  `/resource/` or `/api/`, drops any token that is not 8–64 alphanumeric characters (also blocks header injection), and is used
  by `RosterFetcher` (every page) and the Austin camera import. Camera image hosts never receive it.
- A 429 from a roster import now says Socrata is throttling and points to this setting.
- Tests: `SocrataTokenTests` (valid/invalid tokens, https/path scoping, per-page header, optional use, throttle status).
  Not yet exercised against a live portal with a real token — do that once the token exists: import one roster with and
  without it and compare 429 behaviour.

### Creating the Socrata app token — step by step (read from Socrata's pages 2026-12-01)
Sources: Socrata support, *Generating App Tokens and API Keys* (updated 2025-10-17), and dev.socrata.com *Application Tokens*.
1. Sign in to your Data & Insights account on **any** Data & Insights domain (for example `evergreen.data.socrata.com`, or
   the portal where you registered). An account is not tied to the one portal you use.
2. Open the account menu → **Developer Settings**.
3. Choose **Create New App Token** and fill in **Name** and **Description**, e.g. name `PlateWatch Hub`, description
   "Read-only imports of public camera catalogues and police rosters". The name must be unique across *all* registered apps on
   all domains, so add a suffix (your handle) if it is taken. Leave the Callback Prefix empty: it is only for OAuth apps.
4. Copy the resulting **App Token** (a short alphanumeric string). That is the value PlateWatch wants. Do **not** use an API
   Key ID/Secret — those stand in for your username and password, allow write access per your role, and the secret is shown once.
5. In the Hub: Settings → Source API keys → "Socrata open-data portals" → paste → Save. It is stored in the Keychain.
6. Verify: import one roster (Records → People → Police rosters) with and without the token; both should work, and the token
   should only matter if anonymous requests start returning 429.
Notes: Socrata says requests carrying a token are not throttled unless abusive, while anonymous requests share a per-IP pool;
the token is sent as the `X-App-Token` header over https (preferred over the `$$app_token` URL parameter, which we never use);
a leaked token lets someone else spend your quota, so rotate it in Developer Settings if it is ever pasted somewhere public.

**Live check 2026-12-01 (owner's token, Seattle PD roster endpoint):** the token was read from the Keychain, attached as
`X-App-Token`, and the portal answered 200. A deliberately wrong token also answered 200, so a 200 proves the request path works
with the header, not that Socrata recognised the token; the benefit only shows under load (anonymous 429s). Opt-in test:
`PLATEWATCH_SOCRATA_TOKEN=… swift test --filter SocrataLiveTests` (skipped otherwise; never prints the token).

## Brave Search API key (optional; enables web and social-profile research)
1. Create an account at https://brave.com/search/api/ and choose a plan (a free tier exists; it may ask for a card). The dashboard lists the
   **subscription token** (an "X-Subscription-Token").
2. In the Hub: Settings → Source API keys → "Brave Search (optional, official research)" → paste → Save (Keychain only).
3. Test: Records → People → open an officer → Research now. Without the key the Wikipedia/GDELT/feeds/court sources still run; with it, general web
   results and (if "Social profiles" is ticked) official-capacity social profiles are added as **unverified findings**.
Only the official's entered name and role are sent to Brave. Treat the key like the Socrata token: never paste it into chat or the repo.
