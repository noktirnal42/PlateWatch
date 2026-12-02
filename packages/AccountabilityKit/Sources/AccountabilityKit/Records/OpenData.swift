/// OpenData module — Socrata open-records browser for accountability work.
///
/// Components:
/// - `RecordType`: the 49-type taxonomy (stable IDs)
/// - `OpenDataAllowlist`: per-type field allowlists (privacy-first)
/// - `SocrataCatalog`: Discovery API client + local index support
/// - `SoQLQuery`: validated SoQL builder (no raw SQL/URLs)
/// - `OpenDataRow`: allowlisted row with citation
/// - `OpenDataClient`: high-level browse/query/attach client (rate-limited, HTTPS-only)
/// - `AttachedOpenDataRecord` / `SavedOpenDataQuery`: attachments → pending Inbox items
/// - `WatchedOpenDataDataset`: scheduled re-runs → new pending items
///
/// Privacy: allowlist not blocklist; aggregate-only default for types with private-individual fields;
/// one request/second per host; optional app token from Keychain slot `socrata` only.

// Types are defined in their respective files and are part of the AccountabilityKit module.
// This file serves as documentation and a single import point.
import Foundation
import PlateKit