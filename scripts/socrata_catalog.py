#!/usr/bin/env python3 -I
"""PlateWatch — Socrata (Tyler Data and Insights) open-data catalog crawler.

Enumerates every jurisdiction that publishes open data on a Socrata portal
("Tyler Data and Insights"), discovers its published datasets through the
keyless Socrata **Discovery API**, classifies each dataset against the
PlateWatch public-records taxonomy, and writes human-readable + machine-readable
coverage docs under ``docs/records/socrata/``.

Standard library only. No secrets are read from disk, printed, or written.
The only credential ever used is an *optional* application token read ONCE from
the environment variable ``SOCRATA_APP_TOKEN`` and sent as the ``X-App-Token``
request header. It is never logged, cached, or committed. Unset it to run fully
keyless. This script never touches anything outside ``--cache-dir`` and
``--out`` and never reads the owner's Application Support data.

API endpoints (see https://dev.socrata.com/docs/other/discovery.html):

* domain list   GET {base}/api/catalog/v1/domains
* dataset query GET {base}/api/catalog/v1?domains=<domain>&only=dataset
                with ``q=`` search terms and ``categories=`` filters
* US cell       https://api.us.socrata.com/api/catalog/v1
* EU cell       https://api.eu.socrata.com/api/catalog/v1

Politeness: **at most one HTTP request per second** process-wide, identifying
``User-Agent``, exponential backoff with jitter-free bounded retries honoring
``Retry-After`` on HTTP 429/5xx, per-request on-disk cache of raw responses
under a gitignored folder, and fully **resumable** runs (``--resume``).

Row counts are NOT part of the Discovery API; when ``--counts listed``
(default) the script asks each portal's SODA endpoint
``https://<domain>/resource/<id>.json?$select=count(*)`` for the datasets it
lists, still at <=1 request/sec, still cached, and records ``null`` when the
portal does not answer. ``--counts off`` skips that.

NOTE on the domain-list endpoint: the published Discovery spec lists
``GET /api/catalog/v1/domains``. Some Tyler "Data and Insights" cells answer
404 for it in practice; this script tries it first and otherwise **derives the
domain list** by scanning the catalog (``only=dataset`` paging), recording
which source was used. The scan fallback is itself capped by the API's global
10 000-result window and may be incomplete; see README "Limits".

Classification is transparent keyword scoring over dataset name, description,
categories/tags, and column names — see ``RECORD_TYPES``. Nothing here ingests
any dataset *contents*; it catalogs public dataset *metadata* only, in line
with PlateWatch guardrails (docs/LEGAL-ETHICS.md): no PII, no scraping of
records, fleet-focused sourcing, provenance preserved (every row links to the
original dataset + license + timestamps).

Exit codes: 0 ok, 1 unexpected error, 2 no domains discovered.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, Iterable, List, Optional, Tuple

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

APP_TOKEN_ENV = "SOCRATA_APP_TOKEN"

USER_AGENT = (
    "PlateWatch-SocrataCatalog/1.0 "
    "(+https://github.com/noktirnal42/PlateWatch; "
    "open-source public-records research; polite <=1 req/s; "
    "no PII harvesting; metadata-only)"
)

US_CATALOG = "https://api.us.socrata.com/api/catalog/v1"
EU_CATALOG = "https://api.eu.socrata.com/api/catalog/v1"

DEFAULT_CACHE_DIR = os.path.join("scripts", ".socrata_cache")
DEFAULT_OUT_DIR = os.path.join("docs", "records", "socrata")
DEFAULT_RATE_PER_SEC = 1.0          # hard ceiling: at most one request per second
MIN_REQUEST_INTERVAL = 1.0
DEFAULT_TIMEOUT = 60
DEFAULT_MAX_RETRIES = 4
PAGE_SIZE = 100
GLOBAL_SCAN_CAP = 10000             # Discovery API global result window
MAX_PER_TYPE = 3                    # "best matching datasets" kept per type
SCORE_THRESHOLD = 3.0
INDEX_JSON_LIMIT_BYTES = 5 * 1024 * 1024

# domain_metadata keys (lower-cased, normalized) that carry update frequency
FREQUENCY_KEYS = (
    "metadata_frequency",
    "metadata_update-frequency",
    "metadata_update_frequency",
    "metadata_updatefrequency",
    "metadata_data-update-frequency",
    "metadata_data_update_frequency",
    "update_frequency",
    "updatefrequency",
    "frequency",
)

# ---------------------------------------------------------------------------
# Record-type taxonomy
# ---------------------------------------------------------------------------

# Each record type: key, title, definition, transparent keyword matching.
# `keywords`   — phrases scored against name/description/categories/columns.
# `negative`   — phrases that veto/downgrade a match.
# `categories` — Socrata category names used for `categories=` API probing
#                AND as scoring hints.
# `probes`     — search strings used as `q=` in targeted Discovery API calls.

RECORD_TYPES: List[Dict[str, Any]] = [
    {
        "key": "cad_calls_911",
        "title": "911/CAD calls for service and incident reports",
        "definition": "Computer-aided dispatch (CAD) calls for service, 911 "
                      "calls, incident reports, police/fire/EMS call logs.",
        "keywords": [
            "911", "cad", "computer aided dispatch", "calls for service",
            "call for service", "dispatch", "dispatched", "call log",
            "calls log", "incident report", "incident reports", "9-1-1",
            "emergency calls", "cfs", "calls for police service",
            "police calls", "fire calls", "ems calls", "non-emergency",
        ],
        "negative": ["911 address", "call center staff", "phone book"],
        "categories": ["Public Safety"],
        "probes": ["911 calls", "CAD calls for service", "dispatch", "calls for service"],
    },
    {
        "key": "arrests_bookings",
        "title": "Arrests and bookings",
        "definition": "Arrest records, bookings, custody intake, arrests by "
                      "offense, suspect intake.",
        "keywords": [
            "arrest", "arrests", "arrested", "booking", "bookings",
            "booked", "jail booking", "custody", "suspect",
            "apprehension", "apprehended",
        ],
        "negative": ["warrant", "victim", "prisoner transport"],
        "categories": ["Public Safety"],
        "probes": ["arrests", "bookings", "jail intake"],
    },
    {
        "key": "use_of_force",
        "title": "Use of force",
        "definition": "Use-of-force incidents, force reports, officer conduct "
                      "force incidents (distinct from officer-involved "
                      "shootings).",
        "keywords": [
            "use of force", "use-of-force", "force incident", "force report",
            "force used", "taser", "tazer", "taser deployment", "pepper spray",
            "ocs", "oc spray", "baton", "impact weapon", "force applied",
            "force level",
        ],
        "negative": ["force majeure"],
        "categories": ["Public Safety"],
        "probes": ["use of force", "force incidents", "taser use"],
    },
    {
        "key": "traffic_stops",
        "title": "Traffic and pedestrian stops",
        "definition": "Traffic stops, pedestrian stops, stop data, RIPA "
                      "reports, vehicle/pedestrian contacts.",
        "keywords": [
            "traffic stop", "traffic stops", "pedestrian stop",
            "pedestrian stops", "pedestrian check", "stop data",
            "stops data", "traffic contact", "vehicle stop", "vehicle stops",
            "traffic check", "pedestrian contact", "citizen contact",
            "contact card", "ripa", "field interview", "traffic detention",
            "stops and searches", "stop and frisk", "stop-and-frisk",
        ],
        "negative": ["bus stop", "train stop", "bus stops", "stop sign",
                     "stop work", "stop order", "stopgap", "nonstop"],
        "categories": ["Public Safety", "Transportation"],
        "probes": ["traffic stops", "pedestrian stops", "stop data", "RIPA"],
    },
    {
        "key": "officer_involved_shootings",
        "title": "Officer-involved shootings",
        "definition": "Officer-involved shootings, police shootings, shootings "
                      "by officers, shooting reviews.",
        "keywords": [
            "officer involved shooting", "officer-involved shooting",
            "officer involved shootings", "police shooting", "police shootings",
            "officer shooting", "shooting by officer", "shot by officer",
            "officer shootings", "deadly force", "lethal force incident",
        ],
        "negative": [],
        "categories": ["Public Safety"],
        "probes": ["officer involved shootings", "police shootings"],
    },
    {
        "key": "citizen_complaints",
        "title": "Citizen complaints and internal affairs",
        "definition": "Citizen complaints against officers, internal affairs "
                      "investigations, misconduct complaints.",
        "keywords": [
            "citizen complaint", "citizen complaints", "complaint",
            "complaints", "misconduct", "internal affairs",
            "complaints against officers", "police misconduct",
            "officer misconduct", "civilian complaint", "civilian complaints",
            "civilian review", "office of professional responsibility", "opr",
            "allegations", "misconduct complaints",
        ],
        "negative": ["complaint status", "consumer complaint", "noise complaint"],
        "categories": ["Public Safety"],
        "probes": ["citizen complaints", "internal affairs", "officer misconduct"],
    },
    {
        "key": "training_certifications",
        "title": "Training and certifications",
        "definition": "Officer training, certifications, hours, academy "
                      "records, decertification.",
        "keywords": [
            "training", "certification", "certifications",
            "certified officer", "certified training", "academy", "decertification", "training hours",
            "in-service", "in service training", "certification status",
            "law enforcement training", "officer training", "continuing education",
        ],
        "negative": ["training data", "training set", "model training"],
        "categories": ["Public Safety", "Education"],
        "probes": ["officer training", "certifications", "academy"],
    },
    {
        "key": "alpr_surveillance",
        "title": "ALPR and surveillance technology inventories",
        "definition": "Automatic license plate reader inventories, surveillance "
                      "camera registries, CCTV, surveillance technology.",
        "keywords": [
            "alpr", "automatic license plate reader", "automated license plate",
            "license plate reader", "license plate readers", "plate reader",
            "plate readers", "lpr", "surveillance", "surveillance camera",
            "surveillance cameras", "cctv", "closed circuit", "flock",
            "flock safety", "shotspotter", "gunshot detection", "redlight camera",
            "surveillance technology", "camera registry", "camera inventory",
        ],
        "negative": ["surveillance equipment vendor"],
        "categories": ["Public Safety", "Transportation"],
        "probes": ["ALPR", "license plate reader", "surveillance cameras", "CCTV"],
    },
    {
        "key": "body_camera",
        "title": "Body and dash camera inventories",
        "definition": "Officer body-worn camera and dash-camera inventories, "
                      "video equipment registries.",
        "keywords": [
            "body camera", "body cameras", "body-worn camera",
            "body worn camera", "bodycam", "body cam", "dash camera",
            "dash cam", "dashcam", "in-car camera", "in car camera",
            "in-car video", "body-worn", "body worn", "video equipment",
        ],
        "negative": [],
        "categories": ["Public Safety"],
        "probes": ["body camera", "dash camera", "body worn camera"],
    },
    {
        "key": "jail_population",
        "title": "Jail population",
        "definition": "Jail inmate population, daily counts, jail census, "
                      "detention population.",
        "keywords": [
            "jail population", "inmate", "inmates", "jail inmate",
            "detention population", "jail census", "daily jail",
            "inmate population", "jail count", "prison population",
            "correctional population", "adp", "average daily population",
            "jail bookings in custody",
        ],
        "negative": ["jail budget"],
        "categories": ["Public Safety"],
        "probes": ["jail population", "inmate count", "jail census"],
    },
    {
        "key": "crime_stats",
        "title": "Crime statistics",
        "definition": "Crime statistics, offense counts, UCR/NIBRS reports, "
                      "crime maps data.",
        "keywords": [
            "crime", "crime statistics", "crime stats", "criminal offense",
            "offense", "offenses", "offence", "offences", "ucr", "nibrs",
            "incident", "incidents", "theft", "burglary", "robbery",
            "homicide", "assault", "shooting", "victim", "crime data",
            "part 1 crime", "part i crime", "index crime", "felony",
        ],
        "negative": ["noise", "animal", "parking", "traffic", "fire"],
        "categories": ["Public Safety"],
        "probes": ["crime", "crime statistics", "NIBRS", "offenses"],
    },
    {
        "key": "tows_impounds",
        "title": "Tows and impounds",
        "definition": "Towed vehicles, impounds, tow logs, vehicle storage, "
                      "tow truck records.",
        "keywords": [
            "tow", "tows", "towed", "towing", "impound", "impounds",
            "impounded", "tow truck", "towed vehicles", "vehicle storage",
            "tow log", "abandoned vehicle", "abandoned vehicles",
            "vehicle tow", "vehicle tows",
        ],
        "negative": ["town", "towards"],
        "categories": ["Public Safety", "Transportation"],
        "probes": ["towed vehicles", "impounds", "tow log"],
    },
    {
        "key": "fire_ems",
        "title": "Fire and EMS incidents",
        "definition": "Fire incidents, fire calls, EMS incidents, rescue, "
                      "medical calls.",
        "keywords": [
            "fire incident", "fire incidents", "fire call", "fire calls",
            "fire run", "ems", "ems incident", "ems incidents", "medical",
            "medical calls", "rescue", "ambulance", "paramedic",
            "fire department", "fire service", "structure fire", "wildfire",
            "fire and ems", "emergency medical",
        ],
        "negative": ["fire hydrant", "fire station", "fire permit",
                     "firearm", "campfire", "fire safety"],
        "categories": ["Public Safety", "Health"],
        "probes": ["fire incidents", "EMS incidents", "fire calls"],
    },
    {
        "key": "employee_roster",
        "title": "Employee rosters",
        "definition": "Employee rosters, staff directories, officer lists, "
                      "personnel lists.",
        "keywords": [
            "employee roster", "employee list", "staff roster", "staff list",
            "personnel", "employee directory", "staff directory",
            "employees", "employee name", "employee names", "roster",
            "officer roster", "officer list", "employee information",
            "city employees", "municipal employees", "employee data",
        ],
        "negative": ["employee parking", "employee discount"],
        "categories": ["Government", "Administration & Finance", "Public Safety"],
        "probes": ["employee roster", "personnel", "staff directory"],
    },
    {
        "key": "payroll",
        "title": "Payroll and compensation",
        "definition": "Payroll, salary, wages, compensation, earnings.",
        "keywords": [
            "payroll", "salary", "salaries", "wage", "wages", "compensation",
            "earnings", "pay", "paycheck", "remuneration", "salary schedule",
            "annual salary", "total pay", "base pay",
        ],
        "negative": ["payment", "payable", "pay rate for contractors"],
        "categories": ["Government", "Finance", "Administration & Finance"],
        "probes": ["payroll", "salary", "compensation"],
    },
    {
        "key": "overtime",
        "title": "Overtime",
        "definition": "Overtime pay, overtime hours.",
        "keywords": ["overtime", "over-time", "overtime pay", "overtime hours", "ot pay"],
        "negative": [],
        "categories": ["Government", "Finance", "Administration & Finance"],
        "probes": ["overtime", "overtime pay"],
    },
    {
        "key": "positions_orgchart",
        "title": "Positions and org charts",
        "definition": "Position classifications, job titles, org charts, "
                      "department structure.",
        "keywords": [
            "position", "positions", "job title", "job titles", "org chart",
            "organizational chart", "organization chart", "position class",
            "position classification", "job classification", "billet",
            "department structure", "org structure", "title", "rank",
        ],
        "negative": ["position statement"],
        "categories": ["Government", "Administration & Finance"],
        "probes": ["positions", "job classification", "org chart"],
    },
    {
        "key": "pensions",
        "title": "Pensions",
        "definition": "Pension funds, retirement systems, pension payments.",
        "keywords": [
            "pension", "pensions", "retirement", "retiree", "retirees",
            "pension fund", "retirement system", "retirement benefit",
            "annuity", "pension plan", "401k", "457", "opeb",
        ],
        "negative": ["retirement community"],
        "categories": ["Government", "Finance", "Administration & Finance"],
        "probes": ["pension", "retirement", "pension fund"],
    },
    {
        "key": "discipline",
        "title": "Employee discipline",
        "definition": "Employee discipline, suspensions, terminations, "
                      "grievances, decertification.",
        "keywords": [
            "discipline", "disciplinary", "suspension", "suspended",
            "termination", "terminated", "fired", "grievance", "grievances",
            "demotion", "censure", "decertification", "sanction",
            "employee discipline", "disciplinary action",
        ],
        "negative": [],
        "categories": ["Public Safety", "Government", "Administration & Finance"],
        "probes": ["employee discipline", "suspensions", "grievances"],
    },
    {
        "key": "financial_disclosure",
        "title": "Financial disclosures and ethics filings",
        "definition": "Financial disclosure statements, ethics filings, "
                      "conflicts of interest, gifts, honoraria.",
        "keywords": [
            "financial disclosure", "financial disclosures", "ethics",
            "ethics filing", "ethics filings", "conflict of interest",
            "conflicts of interest", "disclosure", "gift", "gifts",
            "honoraria", "outside income", "ethics commission",
            "statement of economic interest", "sfei",
        ],
        "negative": [],
        "categories": ["Government", "Finance", "Legislation"],
        "probes": ["financial disclosure", "ethics", "conflict of interest"],
    },
    {
        "key": "workforce_diversity",
        "title": "Workforce diversity",
        "definition": "Workforce diversity, EEO reporting, demographics of "
                      "staff.",
        "keywords": [
            "workforce diversity", "diversity", "eeo", "equal employment",
            "equal employment opportunity", "demographics", "gender",
            "race", "ethnicity", "representation", "inclusion",
            "employee demographics", "workforce demographics",
        ],
        "negative": ["census", "population demographics"],
        "categories": ["Government", "Administration & Finance"],
        "probes": ["workforce diversity", "EEO", "employee demographics"],
    },
    {
        "key": "checkbook_vendor",
        "title": "Checkbook and vendor payments",
        "definition": "Checkbook / spending data, vendor payments, "
                      "disbursements, payments to vendors.",
        "keywords": [
            "checkbook", "vendor payment", "vendor payments", "vendor",
            "vendors", "payment", "payments", "disbursement", "disbursements",
            "spending", "expenditure", "expenditures", "paid to vendors",
            "accounts payable", "vendor checks", "checkbook register",
        ],
        "negative": ["vendor parking", "vendor list for"],
        "categories": ["Finance", "Government", "Administration & Finance"],
        "probes": ["checkbook", "vendor payments", "spending", "disbursements"],
    },
    {
        "key": "contracts_procurement",
        "title": "Contracts and procurement",
        "definition": "Contracts, procurement, solicitations, bids, awards, RFPs.",
        "keywords": [
            "contract", "contracts", "procurement", "solicitation",
            "solicitations", "bid", "bids", "award", "awards", "rfp", "rfq",
            "ifb", "invitation to bid", "contract award", "contractor",
            "purchasing", "procurement contracts",
        ],
        "negative": ["contract employee"],
        "categories": ["Government", "Finance", "Administration & Finance",
                       "Solicitations and Addenda"],
        "probes": ["contracts", "procurement", "solicitations", "awards"],
    },
    {
        "key": "purchase_orders",
        "title": "Purchase orders",
        "definition": "Purchase orders.",
        "keywords": ["purchase order", "purchase orders", "po number", "purchase-order"],
        "negative": [],
        "categories": ["Finance", "Government", "Administration & Finance"],
        "probes": ["purchase orders"],
    },
    {
        "key": "budgets",
        "title": "Budgets",
        "definition": "Budgets, budget documents, appropriations, operating "
                      "and capital budgets.",
        "keywords": [
            "budget", "budgets", "appropriation", "appropriations",
            "operating budget", "capital budget", "budget document",
            "expenditure budget", "revenue budget", "fiscal year budget",
        ],
        "negative": [],
        "categories": ["Finance", "Government", "Administration & Finance"],
        "probes": ["budget", "appropriations"],
    },
    {
        "key": "grants",
        "title": "Grants",
        "definition": "Grants, grant awards, grant payments.",
        "keywords": ["grant", "grants", "grant award", "grant awards", "grant payment", "grant funding"],
        "negative": ["grantor parking"],
        "categories": ["Finance", "Government", "Community & Economic Development"],
        "probes": ["grants", "grant awards"],
    },
    {
        "key": "lawsuits_claims",
        "title": "Lawsuits, claims and settlements",
        "definition": "Lawsuits, litigation, claims, settlements, tort claims, "
                      "court judgments against/for the government.",
        "keywords": [
            "lawsuit", "lawsuits", "litigation", "claim", "claims",
            "settlement", "settlements", "tort claim", "tort claims",
            "civil suit", "judgment", "judgments", "legal action",
            "claims paid", "claim payment",
        ],
        "negative": ["workers comp", "workers' compensation", "health insurance claims"],
        "categories": ["Government", "Finance", "Public Safety"],
        "probes": ["lawsuits", "claims", "settlements", "litigation"],
    },
    {
        "key": "surplus_auctions",
        "title": "Surplus and auctions",
        "definition": "Surplus property, auctions, asset disposal, sales of "
                      "government property.",
        "keywords": [
            "surplus", "auction", "auctions", "asset disposal", "property disposal",
            "surplus sale", "government surplus", "auction sale", "forfeited",
            "forfeiture sale", "seized assets", "surplus equipment",
        ],
        "negative": ["auction results for art"],
        "categories": ["Government", "Finance", "Public Safety"],
        "probes": ["surplus", "auctions", "asset disposal"],
    },
    {
        "key": "lobbyists_campaign_finance",
        "title": "Lobbyists and campaign finance",
        "definition": "Lobbyists, lobbying disclosures, campaign finance, "
                      "contributions.",
        "keywords": [
            "lobbyist", "lobbyists", "lobbying", "campaign finance",
            "campaign contribution", "campaign contributions", "contributions",
            "donor", "donors", "campaign finance report", "expenditure report",
            "political contribution",
        ],
        "negative": [],
        "categories": ["Government", "Finance", "Legislation", "Politics"],
        "probes": ["lobbyists", "campaign finance", "contributions"],
    },
    {
        "key": "vehicle_inventory",
        "title": "Government vehicle inventory",
        "definition": "Government vehicle inventory/fleet registries, agency "
                      "vehicles, fleet lists.",
        "keywords": [
            "vehicle inventory", "fleet inventory", "fleet", "government vehicles",
            "municipal vehicles", "agency vehicles", "vehicle list",
            "fleet vehicles", "vehicle fleet", "city vehicles",
            "department vehicles", "vehicle registry", "fleet roster",
        ],
        "negative": ["vehicle registration", "registered vehicles", "vehicle type counts"],
        "categories": ["Public Safety", "Transportation", "Government"],
        "probes": ["vehicle inventory", "fleet", "government vehicles"],
    },
    {
        "key": "fuel",
        "title": "Fuel transactions",
        "definition": "Fuel purchases, fuel transactions, gallons, fuel cards.",
        "keywords": [
            "fuel", "fuel transaction", "fuel transactions", "fuel purchase",
            "fuel purchases", "gallons", "fuel card", "gas purchase",
            "diesel", "gasoline purchase", "fueling", "fuel cost",
        ],
        "negative": ["fuel station", "gas station", "fueling station",
                     "ev charging", "charging station", "gas stations"],
        "categories": ["Transportation", "Government", "Finance"],
        "probes": ["fuel transactions", "fuel purchases", "gallons"],
    },
    {
        "key": "fleet_maintenance",
        "title": "Fleet maintenance",
        "definition": "Vehicle maintenance, repairs, work orders for fleet "
                      "vehicles.",
        "keywords": [
            "maintenance", "vehicle maintenance", "fleet maintenance",
            "repair", "repairs", "work order", "work orders", "service record",
            "vehicle service", "mechanic", "oil change", "maintenance log",
        ],
        "negative": ["road maintenance", "street maintenance", "infrastructure maintenance"],
        "categories": ["Transportation", "Government", "Public Safety"],
        "probes": ["fleet maintenance", "vehicle repairs", "work orders"],
    },
    {
        "key": "avl_gps",
        "title": "AVL/GPS vehicle location feeds",
        "definition": "Automatic vehicle location (AVL) feeds, real-time "
                      "vehicle GPS, vehicle tracking locations.",
        "keywords": [
            "avl", "automatic vehicle location", "real-time vehicle",
            "vehicle location", "vehicle locations", "gps", "gps tracking",
            "vehicle tracking", "real time location", "vehicle positions",
            "vehicle position", "location feed", "fleet tracking",
        ],
        "negative": ["gps coordinates of", "my gps"],
        "categories": ["Transportation", "Public Safety"],
        "probes": ["AVL", "vehicle location", "GPS tracking", "real-time vehicle location"],
    },
    {
        "key": "equipment_registry",
        "title": "Equipment and asset registries",
        "definition": "Equipment and asset registries, inventory of tools/"
                      "equipment, capital assets.",
        "keywords": [
            "equipment", "asset registry", "asset inventory",
            "equipment inventory", "capital assets", "property inventory",
            "equipment list", "tool inventory", "asset",
        ],
        "negative": ["equipment rental", "parking inventory"],
        "categories": ["Government", "Finance", "Administration & Finance"],
        "probes": ["equipment inventory", "asset registry", "capital assets"],
    },
    {
        "key": "parking_citations",
        "title": "Parking citations",
        "definition": "Parking citations/tickets, parking violations, parking "
                      "ticket data.",
        "keywords": [
            "parking citation", "parking citations", "parking ticket",
            "parking tickets", "parking violation", "parking violations",
            "parking fine", "parking fines", "citation", "citations",
            "parking meter violation",
        ],
        "negative": ["traffic citation", "speeding citation", "red light citation",
                     "red-light citation", "photo enforcement citation"],
        "categories": ["Public Safety", "Transportation"],
        "probes": ["parking citations", "parking tickets", "parking violations"],
    },
    {
        "key": "traffic_cameras",
        "title": "Traffic camera catalogues",
        "definition": "Traffic camera locations/inventories, speed camera "
                      "locations, CCTV traffic camera registries.",
        "keywords": [
            "traffic camera", "traffic cameras", "camera location",
            "camera locations", "traffic cctv", "camera catalog",
            "camera catalogue", "speed camera location", "speed cameras",
            "traffic monitoring camera", "camera inventory",
        ],
        "negative": [],
        "categories": ["Transportation", "Public Safety"],
        "probes": ["traffic cameras", "camera locations", "speed cameras"],
    },
    {
        "key": "traffic_crashes",
        "title": "Traffic crashes",
        "definition": "Traffic crashes, collisions, accidents, crash reports.",
        "keywords": [
            "traffic crash", "traffic crashes", "crash", "crashes",
            "collision", "collisions", "accident", "accidents",
            "traffic accident", "crash report", "vehicle crash",
            "fatal crash", "injury crash", "hit and run", "hit-and-run",
        ],
        "negative": ["workplace accident", "accident prevention"],
        "categories": ["Public Safety", "Transportation"],
        "probes": ["traffic crashes", "collisions", "crash data", "accidents"],
    },
    {
        "key": "redlight_speed_citations",
        "title": "Red-light and speed camera citations",
        "definition": "Automated enforcement citations from red-light and "
                      "speed cameras, photo enforcement violations.",
        "keywords": [
            "red light camera", "red-light camera", "red light citation",
            "red-light citation", "red light violation", "redlight",
            "photo enforcement", "automated enforcement", "speed camera",
            "speed camera citation", "speeding camera", "photo radar",
            "photo speed", "automated speed enforcement", "ase",
            "red light running",
        ],
        "negative": [],
        "categories": ["Public Safety", "Transportation"],
        "probes": ["red light camera", "photo enforcement", "speed camera citations", "automated enforcement"],
    },
    {
        "key": "street_maintenance",
        "title": "Street maintenance",
        "definition": "Street maintenance, potholes, roadwork, pavement, "
                      "street repair, pothole reports.",
        "keywords": [
            "street maintenance", "road maintenance", "pothole", "potholes",
            "roadwork", "road work", "pavement", "street repair",
            "street resurfacing", "pothole repair", "road repair",
            "street condition", "pavement condition", "infrastructure maintenance",
        ],
        "negative": ["maintenance vehicle"],
        "categories": ["Transportation", "Government", "Public Services"],
        "probes": ["street maintenance", "potholes", "roadwork", "pavement"],
    },
    {
        "key": "meetings_minutes",
        "title": "Meeting agendas and minutes",
        "definition": "Meeting agendas, minutes, council/commission meetings, "
                      "public meeting records.",
        "keywords": [
            "meeting", "meetings", "agenda", "agendas", "minutes",
            "council meeting", "commission meeting", "public meeting",
            "board meeting", "meeting minutes", "meeting agenda",
        ],
        "negative": ["meeting room reservation", "meeting space"],
        "categories": ["Government", "Legislation", "City Government"],
        "probes": ["meeting agendas", "minutes", "council meetings"],
    },
    {
        "key": "foia_logs",
        "title": "Public records (FOIA) request logs",
        "definition": "Public records / FOIA request logs, freedom of "
                      "information requests.",
        "keywords": [
            "foia", "freedom of information", "public records request",
            "public records requests", "public record request",
            "records request", "records requests", "foia request",
            "foia requests", "cprr", "open records", "public records log",
        ],
        "negative": [],
        "categories": ["Government", "FOI Requests"],
        "probes": ["FOIA", "public records requests", "freedom of information"],
    },
    {
        "key": "building_permits",
        "title": "Building permits and code enforcement",
        "definition": "Building permits, code enforcement, inspections, "
                      "violations, permits.",
        "keywords": [
            "building permit", "building permits", "permit", "permits",
            "code enforcement", "code violation", "code violations",
            "violation", "violations", "building inspection",
            "construction permit", "electrical permit", "plumbing permit",
            "permit issued",
        ],
        "negative": ["parking permit", "parking permits", "business permit",
                     "business license permit", "event permit", "film permit"],
        "categories": ["Buildings", "Community & Economic Development",
                       "Government", "Public Services"],
        "probes": ["building permits", "code enforcement", "permits"],
    },
    {
        "key": "business_licenses",
        "title": "Business licenses",
        "definition": "Business licenses, business registrations, active "
                      "businesses.",
        "keywords": [
            "business license", "business licenses", "business registration",
            "business registrations", "active business", "active businesses",
            "license", "licenses", "business tax", "registered business",
            "business name", "sales tax permit",
        ],
        "negative": ["driver license", "driver's license", "license plate",
                     "liquor license", "alcohol license", "fishing license",
                     "hunting license", "marriage license", "dog license",
                     "vehicle registration"],
        "categories": ["Business", "Community & Economic Development", "Government"],
        "probes": ["business licenses", "active businesses", "business registrations"],
    },
    {
        "key": "property_assessments",
        "title": "Property assessments",
        "definition": "Property assessments, assessed value, parcel data, "
                      "property tax, parcels.",
        "keywords": [
            "property assessment", "property assessments", "assessed value",
            "assessment", "assessments", "parcel", "parcels", "property tax",
            "tax parcel", "land value", "improvement value", "parcel map",
            "property value",
        ],
        "negative": [],
        "categories": ["Finance", "Government", "Community & Economic Development"],
        "probes": ["property assessments", "assessed value", "parcels"],
    },
    {
        "key": "health_inspections",
        "title": "Health inspections",
        "definition": "Health inspections, restaurant inspections, food "
                      "safety, health scores.",
        "keywords": [
            "health inspection", "health inspections", "restaurant inspection",
            "restaurant inspections", "food inspection", "food safety",
            "inspection", "inspections", "health score", "hygiene",
            "food service inspection", "sanitation",
        ],
        "negative": ["building inspection", "vehicle inspection", "fire inspection"],
        "categories": ["Health", "Public Health"],
        "probes": ["health inspections", "restaurant inspections", "food safety"],
    },
    {
        "key": "311_requests",
        "title": "311 requests",
        "definition": "311 service requests, non-emergency service calls.",
        "keywords": [
            "311", "service request", "service requests", "311 request",
            "311 requests", "non-emergency", "non emergency", "citizen request",
            "resident request",
        ],
        "negative": ["911"],
        "categories": ["Public Services", "Government", "Public Safety"],
        "probes": ["311", "service requests"],
    },
    {
        "key": "court_cases",
        "title": "Municipal court cases and dockets",
        "definition": "Municipal court cases, dockets, court records, "
                      "criminal/traffic court case data.",
        "keywords": [
            "court case", "court cases", "docket", "dockets", "court record",
            "court records", "municipal court", "traffic court", "case docket",
            "citation", "criminal court", "case number", "court calendar",
        ],
        "negative": ["parking citation", "parking ticket", "red light",
                     "speed camera", "photo enforcement"],
        "categories": ["Public Safety", "Government", "Legislation"],
        "probes": ["court cases", "dockets", "municipal court"],
    },
    {
        "key": "elections",
        "title": "Elections",
        "definition": "Elections, voting results, ballots, voter registration, "
                      "polling places, campaign data.",
        "keywords": [
            "election", "elections", "vote", "votes", "voting", "ballot",
            "ballots", "polling place", "polling places", "voter",
            "voters", "election results", "precinct", "precincts",
            "voter registration", "referendum", "primary election",
        ],
        "negative": [],
        "categories": ["Politics", "Government", "Legislation"],
        "probes": ["elections", "voting results", "polling places"],
    },
]

RECORD_TYPE_KEYS = [t["key"] for t in RECORD_TYPES]
RECORD_TYPE_BY_KEY = {t["key"]: t for t in RECORD_TYPES}

# ---------------------------------------------------------------------------
# US states / territories
# ---------------------------------------------------------------------------

# (USPS code, slug, name, kind)
US_STATES: List[Tuple[str, str, str, str]] = [
    ("AL", "alabama", "Alabama", "state"),
    ("AK", "alaska", "Alaska", "state"),
    ("AZ", "arizona", "Arizona", "state"),
    ("AR", "arkansas", "Arkansas", "state"),
    ("CA", "california", "California", "state"),
    ("CO", "colorado", "Colorado", "state"),
    ("CT", "connecticut", "Connecticut", "state"),
    ("DE", "delaware", "Delaware", "state"),
    ("DC", "district-of-columbia", "District of Columbia", "federal_district"),
    ("FL", "florida", "Florida", "state"),
    ("GA", "georgia", "Georgia", "state"),
    ("HI", "hawaii", "Hawaii", "state"),
    ("ID", "idaho", "Idaho", "state"),
    ("IL", "illinois", "Illinois", "state"),
    ("IN", "indiana", "Indiana", "state"),
    ("IA", "iowa", "Iowa", "state"),
    ("KS", "kansas", "Kansas", "state"),
    ("KY", "kentucky", "Kentucky", "state"),
    ("LA", "louisiana", "Louisiana", "state"),
    ("ME", "maine", "Maine", "state"),
    ("MD", "maryland", "Maryland", "state"),
    ("MA", "massachusetts", "Massachusetts", "state"),
    ("MI", "michigan", "Michigan", "state"),
    ("MN", "minnesota", "Minnesota", "state"),
    ("MS", "mississippi", "Mississippi", "state"),
    ("MO", "missouri", "Missouri", "state"),
    ("MT", "montana", "Montana", "state"),
    ("NE", "nebraska", "Nebraska", "state"),
    ("NV", "nevada", "Nevada", "state"),
    ("NH", "new-hampshire", "New Hampshire", "state"),
    ("NJ", "new-jersey", "New Jersey", "state"),
    ("NM", "new-mexico", "New Mexico", "state"),
    ("NY", "new-york", "New York", "state"),
    ("NC", "north-carolina", "North Carolina", "state"),
    ("ND", "north-dakota", "North Dakota", "state"),
    ("OH", "ohio", "Ohio", "state"),
    ("OK", "oklahoma", "Oklahoma", "state"),
    ("OR", "oregon", "Oregon", "state"),
    ("PA", "pennsylvania", "Pennsylvania", "state"),
    ("RI", "rhode-island", "Rhode Island", "state"),
    ("SC", "south-carolina", "South Carolina", "state"),
    ("SD", "south-dakota", "South Dakota", "state"),
    ("TN", "tennessee", "Tennessee", "state"),
    ("TX", "texas", "Texas", "state"),
    ("UT", "utah", "Utah", "state"),
    ("VT", "vermont", "Vermont", "state"),
    ("VA", "virginia", "Virginia", "state"),
    ("WA", "washington", "Washington", "state"),
    ("WV", "west-virginia", "West Virginia", "state"),
    ("WI", "wisconsin", "Wisconsin", "state"),
    ("WY", "wyoming", "Wyoming", "state"),
    # US territories
    ("PR", "puerto-rico", "Puerto Rico", "territory"),
    ("GU", "guam", "Guam", "territory"),
    ("VI", "us-virgin-islands", "U.S. Virgin Islands", "territory"),
    ("AS", "american-samoa", "American Samoa", "territory"),
    ("MP", "northern-mariana-islands", "Northern Mariana Islands", "territory"),
]

STATE_BY_CODE = {c: (s, n, k) for (c, s, n, k) in US_STATES}
STATE_CODES = {c.lower(): c for (c, _, _, _) in US_STATES}

# state-name → code (longest first for matching), plus common postal variants
STATE_NAMES = sorted(
    [(n.lower(), c) for (c, _, n, _) in US_STATES] +
    [("washington dc", "DC"), ("washington d.c.", "DC"),
     ("district of columbia", "DC"), ("st. ", "XX")],  # 'st.' guard kept out below
    key=lambda x: len(x[0]), reverse=True,
)
STATE_NAMES = [(n, c) for (n, c) in STATE_NAMES if n != "st. "]

# `.us` second-level labels → USPS code
US_TLD_STATE = {c.lower(): c for (c, _, _, _) in US_STATES}
US_TLD_STATE.update({"ny": "NY", "nyc": "NY", "la": "CA", "sf": "CA"})  # harmless extras

# Curated federal domains (US federal agencies on Socrata). Conservative seed;
# heuristics below catch the rest. `.mil` handled separately.
FEDERAL_DOMAINS = {
    "data.cdc.gov", "data.hrsa.gov", "data.samhsa.gov", "data.acf.hhs.gov",
    "data.hhs.gov", "healthdata.gov", "data.cms.gov", "data.fda.gov",
    "data.ftc.gov", "data.fema.gov", "data.dhs.gov", "data.energy.gov",
    "data.ed.gov", "data.transportation.gov", "data.dot.gov", "data.va.gov",
    "data.treasury.gov", "data.ssa.gov", "data.usa.gov", "data.dol.gov",
    "data.nih.gov", "data.ftc.gov", "data.epa.gov", "data.noaa.gov",
    "data.usgs.gov", "www.fcc.gov", "data.fcc.gov", "data.census.gov",
    "data.gsa.gov", "data.sba.gov", "data.usda.gov", "data.agriculture.gov",
    "data.irs.gov", "data.doj.gov", "data.justice.gov", "data.fbi.gov",
    "data.atf.gov", "data.dea.gov", "data.ice.gov", "data.tsa.gov",
    "data.cbp.gov", "data.sec.gov", "data.cftc.gov", "data.opm.gov",
    "data.gov", "open.gsa.gov", "data.nasa.gov", "www.data.gov",
    "data.fdic.gov", "data.occ.gov", "data.cftc.gov", "data.sigtarp.gov",
    "data.consumerfinance.gov", "data.cfpb.gov", "data.nara.gov",
    "data.loc.gov", "data.smithsonian.gov", "data.archives.gov",
    "data.doe.gov", "data.hud.gov", "data.huduser.gov", "data.ncua.gov",
    "data.nlrb.gov", "data.eeoc.gov", "data.osha.gov", "data.wageandhour.gov",
    "data.ntsb.gov", "data.fhwa.dot.gov", "data.fmcsa.dot.gov",
    "data.bts.gov", "data.faa.gov", "data.nhtsa.gov", "data.nws.noaa.gov",
    "data.ncdc.noaa.gov", "data.weather.gov", "data.uscg.gov",
    "data.defense.gov", "data.army.mil", "data.navy.mil", "data.af.mil",
    "data.ng.mil", "data.usmc.mil",
}

# Non-US TLDs (suffix match). `.gov`/`.mil` are US; `.gov.<cc>` is not.
NON_US_TLDS = (
    ".uk", ".ca", ".au", ".nz", ".de", ".fr", ".es", ".it", ".nl", ".se",
    ".no", ".fi", ".dk", ".jp", ".kr", ".cn", ".tw", ".br", ".mx", ".za",
    ".sg", ".ie", ".at", ".ch", ".be", ".pt", ".pl", ".cz", ".sk", ".hu",
    ".gr", ".ro", ".bg", ".hr", ".si", ".lt", ".lv", ".ee", ".lu", ".is",
    ".li", ".mt", ".cy", ".il", ".in", ".ae", ".hk", ".mo", ".kz", ".tr",
    ".ua", ".cl", ".co", ".ar", ".pe", ".th", ".my", ".id", ".ph", ".vn",
    ".eu", ".gov.uk", ".gov.au", ".gov.sg", ".gov.nz", ".gov.in", ".gov.br",
    ".gov.za", ".gov.cn", ".gov.tw", ".gov.hk", ".gov.kr", ".gov.jp",
    ".gc.ca", ".gouv.fr", ".gob.es", ".gob.mx", ".govt.nz", ".govt.uk",
    ".gov.il", ".gov.it", ".gov.pl", ".gov.pt", ".gov.tr", ".gov.ie",
    ".council.uk", ".scot", ".wales", ".ni",
)

# ---------------------------------------------------------------------------
# Jurisdiction inference
# ---------------------------------------------------------------------------

def _norm_text(s: Optional[str]) -> str:
    return re.sub(r"\s+", " ", (s or "").strip().lower())


# canonical state-name list, longest first; DC entries before Washington
_STATE_NAME_LIST: List[Tuple[str, str]] = [
    ("washington dc", "DC"), ("washington d.c.", "DC"), ("district of columbia", "DC"),
    ("washingtondc", "DC"), ("districtofcolumbia", "DC"),
] + [(n.lower(), c) for (c, _s, n, _k) in US_STATES]
_STATE_NAME_LIST = sorted(set(_STATE_NAME_LIST), key=lambda x: len(x[0]), reverse=True)

# optional Census gazetteer: compact city name -> set of USPS codes
_CITY_TO_STATES: Dict[str, set] = {}


def load_gazetteer(path: str) -> int:
    """Load `STATE\tname\tkind...` TSV (PlateKit gazetteer). Returns count."""
    if not path or not os.path.exists(path):
        return 0
    n = 0
    try:
        with open(path, "r", encoding="utf-8") as fh:
            for line in fh:
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 2:
                    continue
                code = parts[0].strip().upper()
                name = _norm_match_text(parts[1]).replace(" ", "")
                if code in STATE_CODES.values() and name:
                    _CITY_TO_STATES.setdefault(name, set()).add(code)
                    n += 1
    except OSError:
        return 0
    return n


def _compact(s: str) -> str:
    return re.sub(r"[^a-z0-9]+", "", (s or "").lower())


def _name_in_text(name: str, text: str) -> bool:
    return re.search(r"(?:^|[^a-z])" + re.escape(name) + r"(?:[^a-z]|$)", text) is not None


# Curated domain -> USPS state seed for well-known Socrata portals (verifiable;
# used before heuristics; never overrides explicit `.us`/`.gov` state codes).
DOMAIN_STATE_SEED: Dict[str, str] = {
    "data.cityofchicago.org": "IL",
    "data.cityofnewyork.us": "NY",
    "data.ny.gov": "NY",
    "data.texas.gov": "TX",
    "data.colorado.gov": "CO",
    "opendata.maryland.gov": "MD",
    "data.pa.gov": "PA",
    "data.michigan.gov": "MI",
    "data.wa.gov": "WA",
    "data.tn.gov": "TN",
    "data.ks.gov": "KS",
    "data.iowa.gov": "IA",
    "data.in.gov": "IN",
    "data.mn.gov": "MN",
    "data.mo.gov": "MO",
    "data.ms.gov": "MS",
    "data.nd.gov": "ND",
    "data.sd.gov": "SD",
    "data.mt.gov": "MT",
    "data.wyo.gov": "WY",
    "data.alabama.gov": "AL",
    "data.arkansas.gov": "AR",
    "data.idaho.gov": "ID",
    "data.kentucky.gov": "KY",
    "data.louisiana.gov": "LA",
    "data.maine.gov": "ME",
    "data.mass.gov": "MA",
    "data.nh.gov": "NH",
    "data.nj.gov": "NJ",
    "data.nm.gov": "NM",
    "data.nv.gov": "NV",
    "data.ri.gov": "RI",
    "data.sc.gov": "SC",
    "data.vermont.gov": "VT",
    "data.ct.gov": "CT",
    "data.delaware.gov": "DE",
    "data.hawaii.gov": "HI",
    "data.pr.gov": "PR",
    "data.guam.gov": "GU",
    "performance.seattle.gov": "WA",
    "data.seattle.gov": "WA",
    "data.cityofsanfrancisco.org": "CA",
    "data.sfgov.org": "CA",
    "data.lacity.org": "CA",
    "data.austintexas.gov": "TX",
    "data.houstontx.gov": "TX",
    "data.nola.gov": "LA",
    "data.baltimorecity.gov": "MD",
    "data.montgomerycountymd.gov": "MD",
    "stat.montgomerycountymd.gov": "MD",
    "performance.princegeorgescountymd.gov": "MD",
    "data.bayareametro.gov": "CA",
    "data.colorado.gov": "CO",
}

def infer_state(domain: str, attribution: str = "") -> Optional[str]:
    """Best-effort USPS state/territory code, or None. Documented heuristics;
    never fabricates. Order: curated federal → curated domain seed → `.us` TLD
    → `.gov` state code → state name in domain → state name in attribution →
    `, ST` suffix → Census city→state (unambiguous, no generic tokens) → None."""
    d = domain.lower().strip()
    if d in FEDERAL_DOMAINS:
        return "federal"
    if d in DOMAIN_STATE_SEED:
        return DOMAIN_STATE_SEED[d]
    # `.us` TLD: `state.us`, `city.state.us`, `county.state.us`
    m = re.search(r"(?:^|\.)([a-z]{2})\.us$", d)
    if m and m.group(1) in STATE_CODES:
        return STATE_CODES[m.group(1)]
    # `data.<code>.gov`, `www.<code>.gov`, `<code>.gov`
    m = re.search(r"(?:^|\.)([a-z]{2})\.gov$", d)
    if m and m.group(1) in STATE_CODES:
        return STATE_CODES[m.group(1)]
    # non-US `.gov.<cc>` — not a US state
    if re.search(r"\.(gov|gob|gouv|govt)\.[a-z]{2,}$", d) and not d.endswith(".gov.us"):
        return None
    norm = re.sub(r"[^a-z0-9]+", " ", d).strip()
    compact_d = _compact(d)
    # state name in domain (token or compacted), DC first, longest first
    for name, code in _STATE_NAME_LIST:
        cname = name.replace(" ", "")
        if len(name) >= 3 and _name_in_text(name, " " + norm + " "):
            return code
        if len(cname) >= 4 and cname in compact_d:
            return code
    # attribution
    a = _norm_text(attribution)
    if a:
        for name, code in _STATE_NAME_LIST:
            if len(name) >= 3 and _name_in_text(name, a):
                return code
        m2 = re.search(r",\s*([a-z]{2})\s*$", a)
        if m2 and m2.group(1) in STATE_CODES:
            return STATE_CODES[m2.group(1)]
    # Census city→state (unambiguous only, no generic words)
    if _CITY_TO_STATES and _CITY_TO_STATES:
        GENERIC = {"city", "town", "county", "data", "www", "opendata", "hub",
                   "portal", "open", "cityof", "townof", "countyof", "municipal",
                   "gov", "org", "com", "the", "state", "of", "city"}
        hay = [compact_d]
        # strip common domain prefixes on the second-level label
        labels = d.split(".")
        if len(labels) >= 2:
            core = re.sub(r"^(www|data|opendata|hub|portal|open|cityof|townof|countyof|city|town|county|maps|api|apps|stat|performance|my|the)",
                          "", labels[1])
            hay.append(_compact(core))
        # whole attribution + its words (word-boundary matched against names below)
        hay.append(a.replace(" ", ""))
        for h in hay:
            if len(h) >= 4 and h not in GENERIC:
                states = _CITY_TO_STATES.get(h)
                if states and len(states) == 1:
                    return next(iter(states))
        # word-boundary city name inside attribution
        if a:
            for cname, states in _CITY_TO_STATES.items():
                if len(cname) >= 4 and len(states) == 1 and _name_in_text(cname, a):
                    return next(iter(states))
    return None


def infer_federal(domain: str, attribution: str = "") -> bool:
    d = domain.lower().strip()
    if d in FEDERAL_DOMAINS:
        return True
    if d.endswith(".mil") or d.endswith(".mil.us"):
        return True
    if infer_state(d, attribution) is not None:
        return False
    # US federal agency `.gov` with no state segment
    m = re.match(r"^(www\.)?([a-z0-9-]+)\.gov$", d)
    if m and m.group(2) not in STATE_CODES:
        return True
    parts = d.split(".")
    if d.endswith(".gov") and len(parts) >= 3:
        tail = parts[-2]
        if tail not in STATE_CODES and not re.fullmatch(r"[a-z]{2}", tail):
            return True
        if tail not in STATE_CODES and re.fullmatch(r"[a-z]{2}", tail):
            return True  # `data.agency.gov`-style federal
    return False


def infer_non_us(domain: str, cell: str) -> bool:
    """True for clearly non-US domains. One non-US/EU output bucket.
    `cell` is 'us' or 'eu'. EU-cell domains are non-US by definition."""
    d = domain.lower().strip()
    if cell == "eu":
        return True
    # explicit non-US gov TLDs `.gov.<cc>` `.gob.<cc>` `.gouv.<cc>` `.govt.<cc>`
    # (US territories `.gov.us/.gov.pr/.gov.gu/.gov.vi/.gov.as/.gov.mp` exempt)
    US_GOV_CC = {".gov.us", ".gov.pr", ".gov.gu", ".gov.vi", ".gov.as", ".gov.mp"}
    if re.search(r"\.(gov|gob|gouv|govt|gouvernement)\.[a-z]{2,}$", d):
        if not any(d.endswith(s) for s in US_GOV_CC):
            return True
    for tld in NON_US_TLDS:
        if d.endswith(tld):
            return True
    # `.co.us`/`.ca.us`/`.us` + `.gov` + `.mil` → US
    if d.endswith(".us") or d.endswith(".gov") or d.endswith(".mil") or d in FEDERAL_DOMAINS:
        return False
    return False  # conservative


def infer_jurisdiction_type(domain: str, attribution: str = "", state: Optional[str] = None,
                            federal: bool = False) -> str:
    d = domain.lower().strip()
    a = _norm_text(attribution)
    if federal or state == "federal":
        return "agency"
    if "county" in d or any(k in a for k in ("county", "parish", "borough")) or " county" in a:
        return "county"
    # state-level portal?
    if state:
        name = STATE_BY_CODE.get(state, ("", "", ""))[1].lower()
        if name and (name == a or a in ("state of " + name, name + " state", "commonwealth of " + name)):
            return "state"
    if any(k in a for k in ("city of", "town of", "village of", "municipality",
                            "municipal", "city ", "town ", "township", "borough")) or "cityof" in d or "townof" in d:
        return "city"
    if any(k in a for k in ("department", "dept", "agency", "office", "bureau",
                            "commission", "authority", "district", "school",
                            "police", "fire", "sheriff", "transit", "port",
                            "library", "hospital", "university", "airport",
                            "health", "medical", "court", "council")) or any(
                            k in d for k in ("police", "fire", "sheriff", "transit", "airport", "school")):
        return "agency"
    if "county" in a:
        return "county"
    if re.match(r"^(data|opendata|www|hub|portal|open)\.", d):
        if "county" in d:
            return "county"
        if "city" in d or "cityof" in d:
            return "city"
    return "unknown"


def is_sandbox(domain: str) -> bool:
    """Socrata sandbox/staging/demo/UAT tenants — not real jurisdictions."""
    d = domain.lower().strip()
    if d.endswith(".demo.socrata.com"):
        return True
    for marker in ("-uat", "-staging", "-stage", "-qa", "-dev", "-demo",
                   ".uat.", ".staging.", ".stage.", ".qa.", ".dev.", ".demo.",
                   "-sandbox", ".sandbox.", "internal-", "internal."):
        if marker in d:
            return True
    if d.startswith("internal"):
        return True
    if re.match(r"^(demo|uat|staging|stage|qa|dev|test|sandbox)\.", d):
        return True
    return False


def slugify(s: str) -> str:
    s = (s or "").lower().strip()
    s = re.sub(r"[^a-z0-9]+", "-", s)
    return s.strip("-") or "unknown"


# ---------------------------------------------------------------------------
# HTTP client — polite, cached, resumable, secret-safe
# ---------------------------------------------------------------------------

class RateLimiter:
    """Process-wide: at most `rate` requests/sec (floor at MIN_REQUEST_INTERVAL)."""

    def __init__(self, rate_per_sec: float = DEFAULT_RATE_PER_SEC):
        self.min_interval = max(MIN_REQUEST_INTERVAL, 1.0 / max(rate_per_sec, 0.0001))
        self._last = 0.0

    def wait(self) -> None:
        now = time.monotonic()
        elapsed = now - self._last
        if elapsed < self.min_interval:
            time.sleep(self.min_interval - elapsed)
        self._last = time.monotonic()


class SocrataClient:
    def __init__(self, cache_dir: str, rate_per_sec: float = DEFAULT_RATE_PER_SEC,
                 timeout: int = DEFAULT_TIMEOUT, max_retries: int = DEFAULT_MAX_RETRIES,
                 app_token: Optional[str] = None, refresh: bool = False,
                 offline: bool = False):
        self.cache_dir = cache_dir
        self.limiter = RateLimiter(rate_per_sec)
        self.timeout = timeout
        self.max_retries = max_retries
        self.app_token = app_token or None
        self.refresh = refresh
        self.offline = offline
        os.makedirs(cache_dir, exist_ok=True)
        self.requests_made = 0
        self.cache_hits = 0
        self.errors: List[str] = []

    # -- secret hygiene ----------------------------------------------------
    def _scrub(self, text: str) -> str:
        if self.app_token and self.app_token in text:
            text = text.replace(self.app_token, "***REDACTED***")
        return text

    def safe_log(self, msg: str) -> None:
        sys.stderr.write(self._scrub(msg) + "\n")

    # -- cache -------------------------------------------------------------
    def _cache_path(self, url: str, params: Optional[Dict[str, Any]]) -> str:
        canon = url + "?" + urllib.parse.urlencode(sorted((params or {}).items()))
        digest = hashlib.sha256(canon.encode("utf-8")).hexdigest()
        return os.path.join(self.cache_dir, digest + ".json")

    # -- core GET ----------------------------------------------------------
    def get_json(self, url: str, params: Optional[Dict[str, Any]] = None,
                 cache_key_url: Optional[str] = None) -> Optional[Any]:
        params = {k: v for k, v in (params or {}).items() if v is not None}
        full_url = url + ("?" + urllib.parse.urlencode(params) if params else "")
        cache_path = self._cache_path(cache_key_url or url, params)
        if not self.refresh and os.path.exists(cache_path):
            try:
                with open(cache_path, "r", encoding="utf-8") as fh:
                    cached = json.load(fh)
                self.cache_hits += 1
                return cached.get("body")
            except (ValueError, OSError):
                pass  # corrupt cache entry → refetch
        if self.offline:
            self.errors.append("offline: no cache for " + self._scrub(full_url))
            return None
        body = self._request_with_retries(full_url)
        if body is None:
            return None
        # atomic cache write; never write anything derived from the token
        try:
            fd, tmp = tempfile.mkstemp(dir=self.cache_dir, prefix=".tmp-")
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump({"url": self._scrub(full_url), "fetched_at": time.time(),
                           "body": body}, fh)
            os.replace(tmp, cache_path)
        except OSError as exc:
            self.safe_log("cache write failed: " + self._scrub(str(exc)))
        return body

    def _request_with_retries(self, full_url: str) -> Optional[Any]:
        attempt = 0
        while attempt <= self.max_retries:
            self.limiter.wait()
            req = urllib.request.Request(full_url, method="GET")
            req.add_header("User-Agent", USER_AGENT)
            req.add_header("Accept", "application/json")
            if self.app_token:
                req.add_header("X-App-Token", self.app_token)  # never logged
            try:
                self.requests_made += 1
                with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                    raw = resp.read()
                return json.loads(raw.decode("utf-8", "replace"))
            except urllib.error.HTTPError as exc:
                code = exc.code
                if code in (429, 500, 502, 503, 504) and attempt < self.max_retries:
                    retry_after = exc.headers.get("Retry-After") if exc.headers else None
                    delay = _retry_delay(attempt, retry_after)
                    self.safe_log("HTTP %d; retry in %.1fs: %s" % (code, delay, self._scrub(full_url)))
                    time.sleep(delay)
                    attempt += 1
                    continue
                msg = "HTTP %d %s: %s" % (code, full_url, _safe_body(exc))
                self.errors.append(self._scrub(msg))
                self.safe_log("error " + self._scrub(msg))
                return None
            except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
                if attempt < self.max_retries:
                    delay = _retry_delay(attempt, None)
                    self.safe_log("network error; retry in %.1fs: %s" % (delay, self._scrub(str(exc))))
                    time.sleep(delay)
                    attempt += 1
                    continue
                msg = "network error %s: %s" % (full_url, exc)
                self.errors.append(self._scrub(msg))
                self.safe_log("error " + self._scrub(msg))
                return None
        return None


def _retry_delay(attempt: int, retry_after: Optional[str]) -> float:
    if retry_after:
        try:
            return min(120.0, max(1.0, float(retry_after)))
        except ValueError:
            pass
    return min(60.0, (2.0 ** attempt) + 0.5)  # bounded exponential backoff


def _safe_body(exc: urllib.error.HTTPError) -> str:
    try:
        return exc.read(200).decode("utf-8", "replace")
    except Exception:
        return ""


# ---------------------------------------------------------------------------
# Socrata Discovery API
# ---------------------------------------------------------------------------

def catalog_base(base: str) -> str:
    return base.rstrip("/")


def fetch_domains(client: SocrataClient, base: str) -> Tuple[List[Dict[str, Any]], str]:
    """Return (domains, source). Tries GET /domains; falls back to catalog scan."""
    base = catalog_base(base)
    # 1) documented endpoint
    data = client.get_json(base + "/domains", {})
    if isinstance(data, dict) and isinstance(data.get("results"), list) and data["results"]:
        results = data["results"]
        domains = []
        for r in results:
            dom = r.get("domain") or r.get("name")
            if dom:
                domains.append({"domain": dom.lower(), "asset_count": r.get("count"),
                                "cell": _cell_of(base)})
        return domains, "domains-endpoint"
    # 2) fallback: scan catalog
    domains = scan_domains(client, base)
    return domains, "catalog-scan"


def _cell_of(base: str) -> str:
    return "eu" if "eu.socrata" in base else "us"


def scan_domains(client: SocrataClient, base: str) -> List[Dict[str, Any]]:
    """Derive domains by paging the whole catalog (only=dataset). Capped by the
    API global 10 000-result window; ordered stably. Best-effort."""
    base = catalog_base(base)
    cell = _cell_of(base)
    counts: Dict[str, int] = {}
    offset = 0
    while offset < GLOBAL_SCAN_CAP:
        data = client.get_json(base, {
            "only": "dataset", "limit": PAGE_SIZE, "offset": offset,
            "order": "name",
        })
        results = (data or {}).get("results", []) if isinstance(data, dict) else []
        if not results:
            break
        for r in results:
            dom = ((r.get("metadata") or {}).get("domain") or "").lower()
            if dom:
                counts[dom] = counts.get(dom, 0) + 1
        if len(results) < PAGE_SIZE:
            break
        offset += PAGE_SIZE
    return [{"domain": d, "asset_count": n, "cell": cell}
            for d, n in sorted(counts.items())]


def fetch_domain_datasets(client: SocrataClient, base: str, domain: str,
                          q: Optional[str] = None,
                          categories: Optional[List[str]] = None,
                          max_pages: int = 100) -> List[Dict[str, Any]]:
    """Page `GET {base}?domains=<domain>&only=dataset` (+ q/categories)."""
    base = catalog_base(base)
    out: List[Dict[str, Any]] = []
    offset = 0
    pages = 0
    while pages < max_pages:
        params: Dict[str, Any] = {
            "domains": domain, "search_context": domain, "only": "dataset", "limit": PAGE_SIZE,
            "offset": offset, "order": "name",
        }
        if q:
            params["q"] = q
        if categories:
            params["categories"] = ",".join(categories)
        data = client.get_json(base, params)
        results = (data or {}).get("results", []) if isinstance(data, dict) else []
        if not results:
            break
        out.extend(results)
        if len(results) < PAGE_SIZE:
            break
        offset += PAGE_SIZE
        pages += 1
    return out


def dataset_count(client: SocrataClient, base: str, domain: str) -> Optional[int]:
    base = catalog_base(base)
    data = client.get_json(base, {"domains": domain, "search_context": domain, "only": "dataset", "limit": 1})
    if isinstance(data, dict) and isinstance(data.get("resultSetSize"), int):
        return data["resultSetSize"]
    return None


def fetch_row_count(client: SocrataClient, domain: str, dataset_id: str) -> Optional[int]:
    """SODA count(*) — Discovery API does not expose row counts. Best-effort."""
    url = "https://%s/resource/%s.json" % (domain, dataset_id)
    data = client.get_json(url, {"$select": "count(*)"})
    if isinstance(data, list) and data and isinstance(data[0], dict):
        for v in data[0].values():
            try:
                return int(str(v))
            except (TypeError, ValueError):
                continue
    return None


# ---------------------------------------------------------------------------
# Normalization + classification
# ---------------------------------------------------------------------------

def _clean_html(s: Optional[str]) -> str:
    if not s:
        return ""
    s = re.sub(r"<[^>]+>", " ", s)
    s = s.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">")
    s = s.replace("&quot;", '"').replace("&#39;", "'").replace("&nbsp;", " ")
    return re.sub(r"\s+", " ", s).strip()


def normalize_dataset(ds: Dict[str, Any], cell: str) -> Dict[str, Any]:
    res = ds.get("resource", {}) or {}
    meta = ds.get("metadata", {}) or {}
    cls = ds.get("classification", {}) or {}
    domain = (meta.get("domain") or "").lower()
    ds_id = res.get("id") or ""
    link = ds.get("link") or ds.get("permalink") or (
        "https://%s/d/%s" % (domain, ds_id) if domain and ds_id else "")
    cats = list(cls.get("categories") or [])
    if cls.get("domain_category"):
        cats.append(cls["domain_category"])
    tags = list(cls.get("tags") or []) + list(cls.get("domain_tags") or [])
    freq = None
    for item in (cls.get("domain_metadata") or []):
        key = _norm_text(str(item.get("key", ""))).replace(" ", "_")
        if key in FREQUENCY_KEYS or "frequency" in key:
            val = item.get("value")
            if val:
                freq = str(val).strip()
                break
    cols = (list(res.get("columns_name") or []) +
            list(res.get("columns_field_name") or []))
    return {
        "id": ds_id,
        "name": res.get("name") or res.get("resource_name") or ds_id,
        "description": _clean_html(res.get("description")),
        "domain": domain,
        "cell": cell,
        "link": link,
        "permalink": ds.get("permalink") or link,
        "categories": [c for c in cats if c],
        "tags": [t for t in tags if t],
        "license": meta.get("license") or res.get("license") or None,
        "attribution": res.get("attribution") or None,
        "attribution_link": res.get("attribution_link") or None,
        "provenance": res.get("provenance") or None,
        "created_at": res.get("createdAt") or None,
        "updated_at": res.get("updatedAt") or res.get("data_updated_at") or None,
        "data_updated_at": res.get("data_updated_at") or None,
        "metadata_updated_at": res.get("metadata_updated_at") or None,
        "publication_date": res.get("publication_date") or None,
        "update_frequency": freq,
        "download_count": res.get("download_count"),
        "columns": cols,
        "row_count": None,
    }


# compiled matcher cache
_RX_CACHE: Dict[str, "re.Pattern[str]"] = {}


def _kw_regex(kw: str) -> "re.Pattern[str]":
    kw = kw.lower().strip()
    if kw not in _RX_CACHE:
        # word-boundary + optional plural s/es
        _RX_CACHE[kw] = re.compile(r"(?<![a-z0-9])" + re.escape(kw) + r"(?:e?s)?(?![a-z0-9])")
    return _RX_CACHE[kw]


def _norm_match_text(s: str) -> str:
    s = (s or "").lower()
    s = re.sub(r"[^a-z0-9]+", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def score_dataset(ds: Dict[str, Any], rtype: Dict[str, Any]) -> Tuple[float, List[str]]:
    """Returns (score, matched_name_keywords). Matching (used by `classify`)
    requires >=1 keyword hit in the dataset NAME; description/category hits
    only improve ranking. Socrata-category bonus applies only then."""
    name = _norm_match_text(ds["name"])
    desc = _norm_match_text(ds["description"])
    cats = [_norm_match_text(c) for c in (ds["categories"] + ds["tags"])]
    cats_l = [c.lower() for c in (ds["categories"] + ds["tags"])]
    cols = [_norm_match_text(c) for c in ds["columns"]]
    score = 0.0
    matched_name: List[str] = []
    matched_any = False
    for kw in rtype["keywords"]:
        k = kw.lower().strip()
        rx = _kw_regex(k)
        hit_name = bool(rx.search(name))
        hit = hit_name
        if hit_name:
            score += 5.0
            matched_name.append(k)
        if rx.search(desc):
            score += 1.5
            hit = True
        if any(rx.search(c) for c in cats):
            score += 2.0
            hit = True
        if any(rx.search(c) for c in cols):
            score += 1.5
            hit = True
        if hit:
            matched_any = True
    if matched_name or matched_any:
        for sc in rtype.get("categories", []):
            if sc.lower() in cats_l:
                score += 3.0
    for neg in rtype.get("negative", []):
        n = neg.lower().strip()
        rx = _kw_regex(n)
        if rx.search(name) or rx.search(desc):
            score -= 4.0
            if rx.search(name):
                matched_name = [m for m in matched_name if m != n]
    return score, matched_name


def classify(ds: Dict[str, Any]) -> Dict[str, float]:
    """type key → score for every type with a NAME keyword hit scoring >= threshold."""
    out: Dict[str, float] = {}
    for rtype in RECORD_TYPES:
        s, matched_name = score_dataset(ds, rtype)
        if s >= SCORE_THRESHOLD and matched_name:
            out[rtype["key"]] = s
    return out


# ---------------------------------------------------------------------------
# Per-domain processing
# ---------------------------------------------------------------------------

def process_domain(client: SocrataClient, base: str, domain: str, cell: str,
                   strategy: str, counts_mode: str,
                   attribution_hint: str = "") -> Dict[str, Any]:
    """Return normalized result for one domain."""
    inventory: List[Dict[str, Any]] = []
    dataset_count_reported: Optional[int] = None

    if strategy in ("inventory", "hybrid"):
        raw = fetch_domain_datasets(client, base, domain)
        inventory = [normalize_dataset(r, cell) for r in raw]
    else:  # strategy == 'search'
        dataset_count_reported = dataset_count(client, base, domain)

    # candidate pool per type
    pools: Dict[str, List[Tuple[float, Dict[str, Any], List[str]]]] = {
        k: [] for k in RECORD_TYPE_KEYS
    }

    # local classification of full inventory
    inventory_ids_before_probe = {ds["id"] for ds in inventory if ds["id"]}
    inventory_len_before_probe = len([ds for ds in inventory if ds["id"]])
    for ds in inventory:
        for key, sc in classify(ds).items():
            pools[key].append((sc, ds, []))
    # re-score to capture matched keywords
    for key in RECORD_TYPE_KEYS:
        rtype = RECORD_TYPE_BY_KEY[key]
        rebuilt = []
        for sc, ds, _ in pools[key]:
            s2, matched = score_dataset(ds, rtype)
            rebuilt.append((s2, ds, matched))
        pools[key] = rebuilt

    if strategy in ("search", "hybrid"):
        # targeted Discovery API probing with search terms + categories
        for rtype in RECORD_TYPES:
            key = rtype["key"]
            has_local = any(sc >= SCORE_THRESHOLD for sc, _, _ in pools[key])
            if strategy == "hybrid" and has_local:
                continue  # only probe to fill gaps
            q = rtype["probes"][0] if rtype["probes"] else rtype["title"]
            cats = rtype.get("categories") or None
            raw = fetch_domain_datasets(client, base, domain, q=q, categories=cats, max_pages=1)
            for r in raw:
                ds = normalize_dataset(r, cell)
                sc, matched = score_dataset(ds, rtype)
                if sc >= SCORE_THRESHOLD and matched:
                    pools[key].append((sc, ds, matched))
                # merge into inventory if unseen
                if not any(x["id"] == ds["id"] for x in inventory):
                    inventory.append(ds)

    # dedupe + pick best
    best: Dict[str, List[Dict[str, Any]]] = {}
    for key in RECORD_TYPE_KEYS:
        rtype = RECORD_TYPE_BY_KEY[key]
        seen: Dict[str, Tuple[float, Dict[str, Any], List[str]]] = {}
        for sc, ds, matched in pools[key]:
            cur = seen.get(ds["id"])
            if cur is None or sc > cur[0]:
                seen[ds["id"]] = (sc, ds, matched)
        ranked = sorted(seen.values(), key=lambda t: (-t[0], _norm_text(t[1]["name"])))
        chosen = []
        for sc, ds, matched in ranked[:MAX_PER_TYPE]:
            entry = dict(ds)
            entry["score"] = round(sc, 2)
            entry["matched_keywords"] = matched
            chosen.append(entry)
        best[key] = chosen

    # row counts for listed datasets
    if counts_mode != "off":
        all_listed: List[Dict[str, Any]] = [ds for key in RECORD_TYPE_KEYS for ds in best[key]]
        counts_by_id: Dict[str, Optional[int]] = {}
        for ds in all_listed:
            if ds["id"] and ds["id"] not in counts_by_id:
                counts_by_id[ds["id"]] = fetch_row_count(client, ds["domain"] or domain, ds["id"])
        for ds in all_listed:
            ds["row_count"] = counts_by_id.get(ds["id"])

    total_datasets = inventory_len_before_probe if strategy in ("inventory", "hybrid") else len(inventory)
    if dataset_count_reported is not None:
        dataset_count_final = dataset_count_reported
    else:
        dataset_count_final = total_datasets

    # jurisdiction
    attribution = attribution_hint
    if not attribution and inventory:
        for _ds in inventory:
            _a = (_ds.get("attribution") or "").strip()
            if _a:
                attribution = _a
                break
    cell_out = cell
    non_us = infer_non_us(domain, cell)
    if non_us:
        state = None
    else:
        state = infer_state(domain, attribution)
    federal = (not non_us) and infer_federal(domain, attribution)
    if non_us:
        bucket = "non-us-eu"
    elif federal or state == "federal":
        bucket = "federal"
    elif state:
        bucket = state
    else:
        bucket = "unknown"
    jtype = infer_jurisdiction_type(domain, attribution, None if state == "federal" else state, federal=federal)

    return {
        "domain": domain,
        "cell": cell_out,
        "non_us": non_us,
        "jurisdiction": _jurisdiction_name(domain, attribution),
        "jurisdiction_type": jtype,
        "state": None if state == "federal" else state,
        "bucket": bucket,
        "dataset_count": dataset_count_final,
        "dataset_count_discovered": total_datasets,
        "portal": "https://" + domain,
        "records": {k: [ds["id"] for ds in best[k]] for k in RECORD_TYPE_KEYS},
        "best": {k: best[k] for k in RECORD_TYPE_KEYS},
        "sample_attribution": attribution or None,
    }


def _jurisdiction_name(domain: str, attribution: str = "") -> str:
    if attribution and len(attribution) <= 120:
        return attribution.strip()
    # derive from domain
    d = domain.lower()
    d = re.sub(r"^(www|data|opendata|hub|portal|open|maps|api|apps)\.", "", d)
    core = d.split(".")[0]
    core = re.sub(r"^(cityof|townof|countyof|opendata|data)", "", core)
    core = core.replace("-", " ").replace("_", " ").strip()
    return core.title() if core else domain


# ---------------------------------------------------------------------------
# Resumable run state
# ---------------------------------------------------------------------------

class RunState:
    def __init__(self, cache_dir: str):
        self.path = os.path.join(cache_dir, "run_state.json")
        self.domains_dir = os.path.join(cache_dir, "domains")
        os.makedirs(self.domains_dir, exist_ok=True)
        self.completed: Dict[str, Any] = {}
        self._load()

    def _load(self) -> None:
        try:
            with open(self.path, "r", encoding="utf-8") as fh:
                self.completed = json.load(fh).get("completed", {})
        except (OSError, ValueError):
            self.completed = {}

    def save(self) -> None:
        tmp = self.path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump({"completed": self.completed}, fh)
        os.replace(tmp, self.path)

    def domain_result_path(self, domain: str) -> str:
        return os.path.join(self.domains_dir, slugify(domain) + ".json")

    def mark_done(self, domain: str, result: Dict[str, Any]) -> None:
        # store full result in per-domain file; lightweight marker in state
        with open(self.domain_result_path(domain), "w", encoding="utf-8") as fh:
            json.dump(result, fh)
        self.completed[domain] = {"done": True, "at": time.time()}
        self.save()

    def load_done(self, domain: str) -> Optional[Dict[str, Any]]:
        p = self.domain_result_path(domain)
        if os.path.exists(p):
            try:
                with open(p, "r", encoding="utf-8") as fh:
                    return json.load(fh)
            except (OSError, ValueError):
                return None
        return None

    def is_done(self, domain: str) -> bool:
        return domain in self.completed and self.load_done(domain) is not None


# ---------------------------------------------------------------------------
# Markdown rendering
# ---------------------------------------------------------------------------

def _md_escape(s: Any) -> str:
    if s is None:
        return ""
    s = str(s).replace("\n", " ").replace("\r", " ").replace("|", "\\|").strip()
    return s


def _md_link(text: str, url: str) -> str:
    text = _md_escape(text) or "—"
    if not url:
        return text
    return "[%s](%s)" % (text, url.replace(" ", "%20").replace(")", "%29").replace("(", "%28"))


def _fmt_int(n: Any) -> str:
    if n is None:
        return "n/a"
    try:
        return "{:,}".format(int(n))
    except (TypeError, ValueError):
        return _md_escape(n)


def _fmt_date(s: Any) -> str:
    if not s:
        return "n/a"
    return _md_escape(str(s).split("T")[0])


def render_record_type_table(title_key: str, datasets: List[Dict[str, Any]]) -> str:
    lines = []
    lines.append("### %s" % RECORD_TYPE_BY_KEY[title_key]["title"])
    lines.append("")
    if not datasets:
        lines.append("_No matching dataset found._")
        lines.append("")
        return "\n".join(lines)
    lines.append("| Dataset | 4x4 id | Link | Row count | Last updated | Update frequency | License |")
    lines.append("|---|---|---|---|---|---|---|")
    for ds in datasets:
        name = _md_escape(ds["name"])
        link = _md_link("open", ds["link"])
        rows = _fmt_int(ds.get("row_count"))
        last = _fmt_date(ds.get("updated_at") or ds.get("data_updated_at"))
        freq = _md_escape(ds.get("update_frequency")) or "n/a"
        lic = _md_escape(ds.get("license")) or "n/a"
        lines.append("| %s | `%s` | %s | %s | %s | %s | %s |" % (
            name, ds["id"], link, rows, last, freq, lic))
    lines.append("")
    return "\n".join(lines)


def render_state_doc(state_key: str, title: str, results: List[Dict[str, Any]],
                     generated_at: str, subtitle: str = "") -> str:
    lines: List[str] = []
    lines.append("# %s" % title)
    lines.append("")
    lines.append("_Generated %s by `scripts/socrata_catalog.py`. Source: Socrata "
                 "(Tyler Data and Insights) Discovery API. See [README.md](README.md) "
                 "for method, taxonomy, and limits._" % generated_at)
    if subtitle:
        lines.append("")
        lines.append(subtitle)
    lines.append("")
    results = sorted(results, key=lambda r: (r["jurisdiction"].lower(), r["domain"]))
    # summary table of jurisdictions
    lines.append("## Jurisdictions")
    lines.append("")
    lines.append("| Jurisdiction | Type | Portal domain | Datasets | Cell |")
    lines.append("|---|---|---|---|---|")
    if results:
        for r in results:
            lines.append("| %s | %s | [%s](%s) | %s | %s |" % (
                _md_escape(r["jurisdiction"]), _md_escape(r["jurisdiction_type"]),
                _md_escape(r["domain"]), r["portal"], _fmt_int(r["dataset_count"]),
                r["cell"].upper()))
    else:
        lines.append("| _No Socrata domains discovered_ |  |  | 0 |  |")
    lines.append("")
    # per-jurisdiction detail
    for r in results:
        lines.append("## %s" % _md_escape(r["jurisdiction"]))
        lines.append("")
        lines.append("- **Portal domain:** [%s](%s)" % (_md_escape(r["domain"]), r["portal"]))
        lines.append("- **Jurisdiction type:** %s" % _md_escape(r["jurisdiction_type"]))
        lines.append("- **Catalog cell:** %s" % r["cell"].upper())
        lines.append("- **Number of datasets:** %s" % _fmt_int(r["dataset_count"]))
        if r.get("sample_attribution"):
            lines.append("- **Attribution (sample):** %s" % _md_escape(r["sample_attribution"]))
        lines.append("")
        any_type = False
        for key in RECORD_TYPE_KEYS:
            ds_list = r["best"].get(key, [])
            if ds_list:
                any_type = True
                lines.append(render_record_type_table(key, ds_list))
        if not any_type:
            lines.append("_No datasets matched any record type._")
            lines.append("")
    return "\n".join(lines).rstrip() + "\n"


# ---------------------------------------------------------------------------
# README generation
# ---------------------------------------------------------------------------

def _stats(all_results: List[Dict[str, Any]], domains_meta: List[Dict[str, Any]],
           cells_used: List[str], domain_source: Dict[str, str]) -> Dict[str, Any]:
    by_state: Dict[str, int] = {}
    for r in all_results:
        by_state[r["bucket"]] = by_state.get(r["bucket"], 0) + 1
    per_type: Dict[str, Dict[str, int]] = {}
    for key in RECORD_TYPE_KEYS:
        domains_with = sum(1 for r in all_results if r["best"].get(key))
        datasets = sum(len(r["best"].get(key, [])) for r in all_results)
        per_type[key] = {"domains_with_match": domains_with, "datasets_listed": datasets}
    return {
        "domains_total": len(domains_meta),
        "domains_processed": len(all_results),
        "total_datasets": sum(r["dataset_count"] for r in all_results),
        "total_datasets_discovered": sum(r["dataset_count_discovered"] for r in all_results),
        "domains_by_bucket": dict(sorted(by_state.items())),
        "cells_used": sorted(set(cells_used)),
        "domain_list_source": domain_source,
        "per_record_type": per_type,
    }


def render_readme(stats: Dict[str, Any], generated_at: str, note: str) -> str:
    L: List[str] = []
    L.append("# PlateWatch — Socrata (Tyler Data and Insights) open-data catalog")
    L.append("")
    L.append("_Generated %s by `scripts/socrata_catalog.py`. This document is "
             "regenerated on each run; do not edit by hand._" % generated_at)
    L.append("")
    L.append("PlateWatch (`docs/LEGAL-ETHICS.md`) only ingests **public, citable, "
             "fleet-relevant** data with provenance. This catalog maps **every "
             "jurisdiction that publishes open data on a Socrata \"Tyler Data and "
             "Insights\" portal** and records, per jurisdiction, which datasets "
             "match PlateWatch's public-records **record-type taxonomy**. It "
             "catalogs dataset *metadata* only — it never downloads dataset "
             "contents, never scrapes records, never stores any PII.")
    L.append("")
    if note:
        L.append(note)
        L.append("")
    # -- method
    L.append("## Method")
    L.append("")
    L.append("1. **Enumerate domains.** `GET {base}/api/catalog/v1/domains`. "
             "Both catalog cells are queried: US `https://api.us.socrata.com/api/catalog/v1` "
             "and EU `https://api.eu.socrata.com/api/catalog/v1`.")
    L.append("   * Fallback (used automatically when `/domains` answers 404): derive the "
             "domain list by paging `GET {base}?only=dataset&limit=100&offset=N&order=name`, "
             "collecting `metadata.domain`. This fallback is capped by the API's global "
             "10 000-result window — see **Limits**.")
    L.append("2. **Inventory datasets.** For each domain, `GET {base}?domains=<domain>&only=dataset"
             "&limit=100&offset=N&order=name`, paged. (`only=dataset` excludes maps, stories, "
             "charts, filtered views, files.) **Number of datasets** = count of distinct `resource.id`.")
    L.append("3. **Targeted search.** `--strategy search|hybrid`. `hybrid` (default) also issues "
             "`GET {base}?domains=<domain>&only=dataset&q=<term>&categories=<Socrata category>` "
             "for each record type, to fill gaps the local keyword classifier missed. "
             "`categories` values are Socrata category names (e.g. `Public Safety`, `Transportation`, "
             "`Finance`, `Government`).")
    L.append("4. **Classify.** Transparent keyword scoring over dataset name (×5), description (×1.5), "
             "categories/tags (×2), and column names (×1.5), plus Socrata-category bonus (+3), minus "
             "negative-keyword penalties (−4). Score ≥ %.1f → match. Best %d datasets per record type "
             "kept. **`index.json` keeps the single best dataset id per record type.**" % (SCORE_THRESHOLD, MAX_PER_TYPE))
    L.append("5. **Row counts.** The Discovery API does not expose row counts; for each *listed* dataset "
             "the script asks SODA `GET https://<domain>/resource/<id>.json?$select=count(*)` "
             "(still ≤1 req/s, cached; `null` when the portal declines). `--counts off` skips.")
    L.append("6. **Last updated** = `resource.updatedAt`. **Update frequency** = `classification.domain_metadata` "
             "`Metadata_Frequency` when present. **License** = `metadata.license`. All passed through verbatim; "
             "`n/a` when the API omits them. Every row links to the original dataset (`link`/`permalink`).")
    L.append("")
    L.append("**PlateWatch guardrails.** Nothing here persists private-citizen plates or DMV-derived PII; "
             "no dataset contents are ingested; every cataloged item carries source + license + retrieval "
             "timestamp provenance; no telemetry is added. See `docs/LEGAL-ETHICS.md`.")
    L.append("")
    # -- refresh
    L.append("## How to refresh")
    L.append("")
    L.append("```bash")
    L.append("# full run, both cells, polite 1 req/s, cached + resumable")
    L.append("python3 -I scripts/socrata_catalog.py \\")
    L.append("    --out docs/records/socrata \\")
    L.append("    --cache-dir scripts/.socrata_cache")
    L.append("")
    L.append("# resume an interrupted run (skips completed domains)")
    L.append("python3 -I scripts/socrata_catalog.py --resume")
    L.append("")
    L.append("# representative subset")
    L.append("python3 -I scripts/socrata_catalog.py \\")
    L.append("    --domains data.cityofchicago.org,data.texas.gov,data.ny.gov,data.ca.gov \\")
    L.append("    --out docs/records/socrata-subset")
    L.append("```")
    L.append("")
    L.append("**Optional app token** (never required, never written anywhere): export "
             "`SOCRATA_APP_TOKEN=...`; it is read once from the environment and sent as the "
             "`X-App-Token` header. Request a free token at "
             "https://dev.socrata.com/docs/app-tokens.html. It is never printed, cached, or committed.")
    L.append("")
    L.append("Raw API responses are cached under `scripts/.socrata_cache/` (gitignored); delete it or "
             "pass `--refresh` to re-fetch. Cache keys hash URL+params only — no token. Runs are resumable.")
    L.append("")
    L.append("**Politeness.** At most one HTTP request per second process-wide; identifying `User-Agent` "
             "(`%s`); bounded exponential backoff + `Retry-After` on HTTP 429/5xx." % USER_AGENT)
    L.append("")
    # -- taxonomy
    L.append("## Record-type taxonomy")
    L.append("")
    L.append("%d record types. `key` is the stable machine id used in `index.json`." % len(RECORD_TYPES))
    L.append("")
    L.append("| key | Record type | Definition |")
    L.append("|---|---|---|")
    for t in RECORD_TYPES:
        L.append("| `%s` | %s | %s |" % (t["key"], _md_escape(t["title"]), _md_escape(t["definition"])))
    L.append("")
    # -- coverage
    L.append("## Coverage statistics (this run)")
    L.append("")
    L.append("- **Catalog cells queried:** %s" % (", ".join(stats["cells_used"]) or "none"))
    L.append("- **Domains discovered:** %d" % stats["domains_total"])
    L.append("- **Domains processed:** %d" % stats["domains_processed"])
    L.append("- **Domain-list source:** %s" % json.dumps(stats["domain_list_source"], sort_keys=True))
    L.append("- **Total datasets (sum of per-domain counts):** %s" % _fmt_int(stats["total_datasets"]))
    L.append("- **Jurisdictions by output bucket:**")
    for k, v in stats["domains_by_bucket"].items():
        L.append("  - `%s`: %d" % (k, v))
    L.append("")
    L.append("### Domains with ≥1 matching dataset, per record type")
    L.append("")
    L.append("| key | Domains with match | Datasets listed |")
    L.append("|---|---|---|")
    for key in RECORD_TYPE_KEYS:
        p = stats["per_record_type"][key]
        L.append("| `%s` | %d | %d |" % (key, p["domains_with_match"], p["datasets_listed"]))
    L.append("")
    L.append("### Jurisdictions per output file")
    L.append("")
    L.append("- one file per US state/territory + `federal.md` + `non-us-eu.md` + `unknown.md`")
    L.append("- `index.json` — compact machine-readable index")
    L.append("")
    # -- limits
    L.append("## Limits — exactly what could NOT be covered")
    L.append("")
    L.append("- **`/domains` endpoint.** The Discovery spec documents `GET /api/catalog/v1/domains`, but "
             "some Tyler cells answer **404** for it. When so, domains are derived by catalog scanning "
             "(see source above). The scan is capped by the API's **global 10 000-result window** "
             "(`resultSetSize` max 10000, `offset` max 10000); a cell with >10 000 datasets cannot be "
             "fully enumerated this way, and domains are counted by scanning, which can **undercount** "
             "`asset_count`. With `/domains` working, counts are authoritative.")
    L.append("- **Per-domain paging cap.** `offset` ≤ 10000 per domain; a single domain with >10 000 "
             "datasets is truncated. `dataset_count` vs `dataset_count_discovered` in `index.json` shows it.")
    L.append("- **`only=dataset`.** Non-tabular assets (maps, stories, charts, dashboards, filtered views, "
             "files, hubs) are excluded by requirement; they are real published content but not datasets.")
    L.append("- **Row counts.** Not in Discovery; taken from SODA `count(*)`. Some portals disable SODA "
             "for a dataset, or count slowly/time out → `null`. \"Rows\" may differ from a portal's displayed "
             "count if it counts differently. `--counts off` omits.")
    L.append("- **Update frequency** is only present when the publisher sets `Metadata_Frequency`; "
             "otherwise `n/a`. **License** only when `metadata.license` is set; `n/a` ≠ public domain. "
             "Absence of a license is NOT permission; check the portal's Terms of Use.")
    L.append("- **Jurisdiction mapping is heuristic.** Socrata gives no authoritative state field. State is "
             "inferred from domain TLD (`.us`/`.gov`), domain name, and `attribution`, plus a curated "
             "federal seed. Ambiguous domains are `state: \"unknown\"` (see `unknown.md`); **not fabricated**. "
             "Jurisdiction *name* uses `attribution` when short, else derived from the domain.")
    L.append("- **Federal vs state.** `.gov` agencies without a state code are treated as `federal`; "
             "`.mil` likewise; `.gov.<cc>`/`.gouv.*`/`.gob.*` etc. are **non-US**. Curated seed list is not exhaustive.")
    L.append("- **Non-US/EU.** One bucket `non-us-eu.md`. EU-cell (`api.eu.socrata.com`) domains are always "
             "non-US. Non-US TLDs are listed; a non-US `.com`/`.org` on the US cell that can't be proven "
             "non-US stays in US buckets with `state: unknown` — see `unknown.md`.")
    L.append("- **Classification is keyword matching**, not semantic. False positives/negatives happen; "
             "`matched_keywords` + `score` are included for audit. \"Best matching\" = highest score, not "
             "guaranteed perfect. Record types with no match are listed as \"No matching dataset found.\"")
    L.append("- **Private/unpublished assets.** Only anonymously-viewable public datasets are returned; "
             "drafts, private, unapproved, hidden are excluded by the API. `X-App-Token` does not expand "
             "visibility for domains that haven't granted it.")
    L.append("- **Rate limits.** ≤1 req/s here; Socrata may still 429 under load (retried w/ backoff). "
             "Large cells need a full-run with `--resume`.")
    L.append("- **Freshness.** `last updated`/`update frequency` are as-published; datasets themselves are "
             "not validated. This run's timestamp above; re-run to refresh.")
    L.append("- **Counts verified by hand.** See \"Verification\" in the accompanying report; `index.json` "
             "`dataset_count` is independently re-checkable via `GET /api/catalog/v1/domains/<domain>/facets`.")
    L.append("")
    return "\n".join(L).rstrip() + "\n"


# ---------------------------------------------------------------------------
# index.json
# ---------------------------------------------------------------------------

def render_index(all_results: List[Dict[str, Any]], stats: Dict[str, Any],
                 generated_at: str, cells_used: List[str]) -> Dict[str, Any]:
    jurisdictions = []
    for r in sorted(all_results, key=lambda x: (x["bucket"], x["domain"])):
        records = {k: (r["best"].get(k, [{}])[0].get("id") if r["best"].get(k) else None)
                   for k in RECORD_TYPE_KEYS}
        jurisdictions.append({
            "domain": r["domain"],
            "jurisdiction": r["jurisdiction"],
            "jurisdiction_type": r["jurisdiction_type"],
            "state": r["state"],
            "bucket": r["bucket"],
            "cell": r["cell"],
            "portal": r["portal"],
            "dataset_count": r["dataset_count"],
            "records": records,
        })
    return {
        "schema": "platewatch.socrata-catalog.v1",
        "generated_at": generated_at,
        "source": "Socrata (Tyler Data and Insights) Discovery API",
        "us_catalog": US_CATALOG,
        "eu_catalog": EU_CATALOG,
        "cells_used": sorted(set(cells_used)),
        "record_types": [{"key": t["key"], "title": t["title"]} for t in RECORD_TYPES],
        "stats": stats,
        "jurisdictions": jurisdictions,
    }


# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(
        prog="socrata_catalog.py",
        description="Catalog every Socrata (Tyler Data and Insights) open-data "
                    "jurisdiction and classify datasets against PlateWatch's "
                    "public-records taxonomy. Stdlib-only, polite, cached, resumable.",
    )
    ap.add_argument("--out", default=DEFAULT_OUT_DIR, help="output docs directory")
    ap.add_argument("--cache-dir", default=DEFAULT_CACHE_DIR, help="gitignored raw-response cache dir")
    ap.add_argument("--catalog", choices=["us", "eu", "both"], default="both",
                    help="which Socrata cell(s) to query (default both)")
    ap.add_argument("--domains", default="",
                    help="comma-separated domain list; skips domain enumeration (subset run)")
    ap.add_argument("--cell", choices=["us", "eu"], default="us",
                    help="cell to use for explicit --domains (default us)")
    ap.add_argument("--domains-file", default="",
                    help="file with one domain per line (# comments ok)")
    ap.add_argument("--max-domains", type=int, default=0, help="cap number of domains (0=all)")
    ap.add_argument("--strategy", choices=["inventory", "search", "hybrid"], default="hybrid")
    ap.add_argument("--counts", choices=["off", "listed"], default="listed",
                    help="fetch SODA row counts for listed datasets")
    ap.add_argument("--rate", type=float, default=DEFAULT_RATE_PER_SEC,
                    help="max requests/sec (hard floor 1.0)")
    ap.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT)
    ap.add_argument("--max-retries", type=int, default=DEFAULT_MAX_RETRIES)
    ap.add_argument("--refresh", action="store_true", help="ignore cache, re-fetch")
    ap.add_argument("--offline", action="store_true", help="only use cache; no network")
    ap.add_argument("--resume", action="store_true",
                    help="skip domains already completed in cache run_state (default on; use --no-resume to force)")
    ap.add_argument("--no-resume", action="store_true", help="ignore run_state; reprocess all domains")
    ap.add_argument("--note", default="", help="extra note inserted into README")
    ap.add_argument("--gazetteer", default=os.path.join("packages", "PlateKit", "Sources", "PlateKit", "Resources", "gazetteer.tsv"),
                    help="optional Census city->state TSV for jurisdiction inference; '' to disable")
    ap.add_argument("--keep-sandboxes", action="store_true",
                    help="do NOT filter Socrata demo/staging/UAT sandbox tenants")
    ap.add_argument("--no-docs", action="store_true", help="only build cache/run_state; don't write docs")
    args = ap.parse_args(argv)

    app_token = os.environ.get(APP_TOKEN_ENV) or None  # read ONCE; never printed/persisted
    gaz_count = load_gazetteer(args.gazetteer) if args.gazetteer else 0
    if gaz_count:
        client_ready_note = "loaded %d gazetteer city->state entries" % gaz_count
    else:
        client_ready_note = "no gazetteer loaded"
    cache_dir = args.cache_dir
    os.makedirs(cache_dir, exist_ok=True)
    client = SocrataClient(cache_dir=cache_dir, rate_per_sec=args.rate,
                           timeout=args.timeout, max_retries=args.max_retries,
                           app_token=app_token, refresh=args.refresh, offline=args.offline)
    state = RunState(cache_dir)
    resume = not args.no_resume
    client.safe_log(client_ready_note)

    # -- discover domains --------------------------------------------------
    domains_meta: List[Dict[str, Any]] = []
    domain_source: Dict[str, str] = {}
    cells_used: List[str] = []

    explicit = [d.strip().lower() for d in args.domains.split(",") if d.strip()]
    if args.domains_file:
        with open(args.domains_file, "r", encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line and not line.startswith("#"):
                    explicit.append(line.lower())
    if explicit:
        for d in sorted(set(explicit)):
            domains_meta.append({"domain": d, "asset_count": None, "cell": args.cell})
        domain_source[args.cell] = "explicit-list"
        cells_used = [args.cell]
    else:
        if args.catalog in ("us", "both"):
            cells_used.append("us")
            found, src = fetch_domains(client, US_CATALOG)
            domain_source["us"] = src
            domains_meta.extend(found)
            client.safe_log("US cell: %d domains via %s" % (len(found), src))
        if args.catalog in ("eu", "both"):
            cells_used.append("eu")
            found, src = fetch_domains(client, EU_CATALOG)
            domain_source["eu"] = src
            domains_meta.extend(found)
            client.safe_log("EU cell: %d domains via %s" % (len(found), src))

    # dedupe domains across cells (keep first cell seen)
    seen: Dict[str, Dict[str, Any]] = {}
    for dm in domains_meta:
        dom = dm["domain"].lower()
        if dom not in seen:
            seen[dom] = dm
    domains_meta = sorted(seen.values(), key=lambda d: d["domain"])
    if not args.keep_sandboxes:
        before = len(domains_meta)
        domains_meta = [dm for dm in domains_meta if not is_sandbox(dm["domain"])]
        filtered = before - len(domains_meta)
        if filtered:
            client.safe_log("filtered %d sandbox/demo/UAT tenants" % filtered)
    if args.max_domains and args.max_domains > 0:
        domains_meta = domains_meta[:args.max_domains]

    if not domains_meta:
        client.safe_log("no domains discovered")
        return 2

    base_for = {dm["domain"]: (EU_CATALOG if dm.get("cell") == "eu" else US_CATALOG)
                for dm in domains_meta}

    # -- process -----------------------------------------------------------
    all_results: List[Dict[str, Any]] = []
    total = len(domains_meta)
    for i, dm in enumerate(domains_meta, 1):
        domain = dm["domain"].lower()
        cell = dm.get("cell", "us")
        base = base_for.get(domain, US_CATALOG)
        if resume and not args.refresh and state.is_done(domain):
            cached = state.load_done(domain)
            if cached is not None:
                all_results.append(cached)
                continue
        client.safe_log("[%d/%d] %s" % (i, total, domain))
        try:
            result = process_domain(
                client, base, domain, cell,
                strategy=args.strategy, counts_mode=args.counts,
                attribution_hint="",
            )
        except Exception as exc:  # never let one domain kill the run
            msg = "domain %s failed: %s" % (domain, exc)
            client.errors.append(client._scrub(msg))
            client.safe_log("error " + client._scrub(msg))
            # record minimal result so resume doesn't infinitely retry hard-failing domains
            result = _empty_result(domain, cell)
        state.mark_done(domain, result)
        all_results.append(result)

    # -- output ------------------------------------------------------------
    generated_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    stats = _stats(all_results, domains_meta, cells_used, domain_source)

    if not args.no_docs:
        out_dir = args.out
        os.makedirs(out_dir, exist_ok=True)
        _write_outputs(out_dir, all_results, stats, generated_at, args.note)

    # run report (no secrets)
    summary = {
        "generated_at": generated_at,
        "domains_processed": len(all_results),
        "requests_made": client.requests_made,
        "cache_hits": client.cache_hits,
        "errors": len(client.errors),
        "app_token_used": bool(app_token),  # presence only, never the value
        "stats": stats,
    }
    with open(os.path.join(cache_dir, "last_run.json"), "w", encoding="utf-8") as fh:
        json.dump(summary, fh, indent=1)
    print(json.dumps({k: summary[k] for k in
                      ("generated_at", "domains_processed", "requests_made",
                       "cache_hits", "errors", "app_token_used")}, indent=1))
    return 0


def _empty_result(domain: str, cell: str) -> Dict[str, Any]:
    return {
        "domain": domain, "cell": cell, "non_us": False,
        "jurisdiction": _jurisdiction_name(domain, ""), "jurisdiction_type": "unknown",
        "state": None, "bucket": "unknown", "dataset_count": 0,
        "dataset_count_discovered": 0, "portal": "https://" + domain,
        "records": {k: [] for k in RECORD_TYPE_KEYS},
        "best": {k: [] for k in RECORD_TYPE_KEYS}, "sample_attribution": None,
        "error": True,
    }


def _write_outputs(out_dir: str, all_results: List[Dict[str, Any]],
                   stats: Dict[str, Any], generated_at: str, note: str) -> None:
    # buckets
    buckets: Dict[str, List[Dict[str, Any]]] = {}
    for r in all_results:
        buckets.setdefault(r["bucket"], []).append(r)

    titles = {c: n for (c, _s, n, _k) in US_STATES}

    # one file per US state / territory + federal + non-us-eu + unknown
    for code, slug, name, kind in US_STATES:
        title = name
        if kind == "territory":
            title = name + " (U.S. territory)"
        elif kind == "federal_district":
            title = name + " (federal district)"
        _write_state(os.path.join(out_dir, slug + ".md"), slug, title,
                     buckets.get(code, []), generated_at)
    _write_state(os.path.join(out_dir, "federal.md"), "federal",
                 "Federal (U.S. federal agencies & domains)", buckets.get("federal", []), generated_at)
    _write_state(os.path.join(out_dir, "non-us-eu.md"), "non-us-eu",
                 "Non-US / EU domains", buckets.get("non-us-eu", []), generated_at)
    _write_state(os.path.join(out_dir, "unknown.md"), "unknown",
                 "U.S. domains with unknown state", buckets.get("unknown", []), generated_at)

    readme = render_readme(stats, generated_at, note)
    with open(os.path.join(out_dir, "README.md"), "w", encoding="utf-8") as fh:
        fh.write(readme)

    idx = render_index(all_results, stats, generated_at, stats["cells_used"])
    payload = json.dumps(idx, indent=1, sort_keys=False)
    if len(payload.encode("utf-8")) > INDEX_JSON_LIMIT_BYTES:
        # compact fallback
        payload = json.dumps(idx, separators=(",", ":"), sort_keys=False)
    with open(os.path.join(out_dir, "index.json"), "w", encoding="utf-8") as fh:
        fh.write(payload)


def _write_state(path: str, key: str, title: str, results: List[Dict[str, Any]],
                 generated_at: str) -> None:
    doc = render_state_doc(key, title, results, generated_at)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(doc)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.stderr.write("\ninterrupted; run with --resume to continue\n")
        sys.exit(130)
    except BrokenPipeError:
        sys.exit(0)
