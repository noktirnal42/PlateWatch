# AZ511 HLS investigation — 2026-12-02

## Scope

This investigation was authorized to inspect publicly reachable, provider-intended AZ511 documentation, client assets, and media URLs explicitly exposed by the official client. It did not use or expose the operator's API key, bypass authentication or bot controls, defeat robots or signed-token restrictions, or guess private routes.

## Result

No provider-intended AZ511 HLS endpoint or `.m3u8` source URL was found.

The supported catalogue is:

- API: `https://ibi.az511.gov/api/v2/get/cameras?key=...&format=json`
- Documentation: `https://www.az511.gov/developers/doc`
- Camera schema: `https://ibi.az511.gov/help/endpoint/cameras`
- Per-view public image route observed by PlateWatch: `https://az511.com/map/Cctv/{viewId}`

The official documentation requires a developer key and states a ten-call-per-60-second limit. The live keyed response inspected for this investigation contained 644 cameras and 678 enabled views. Each view exposed `Description`, `Id`, `Status`, and `Url`; no `VideoUrl`, `.m3u8`, or equivalent streaming field was present. PlateWatch's shared IBI parser already accepts `Views[].VideoUrl` when a provider publishes it, which is why NV511 can use HLS without an AZ511-specific code path.

OpenCode desktop independently reviewed the repository and official AZ511 page using `nvidia/nemotron 3 ultra 550b a55b` at high reasoning. Its conclusion was the same: the schema can carry HLS in principle, but AZ511's published response and public documentation expose snapshots only. An undocumented stream discovered through internal map-app requests would not be treated as an authorized source without provider confirmation.

## Integration decision

Do not add an inferred AZ511 HLS URL or scrape internal map routes. Keep AZ511 on the existing snapshot path. If ADOT/IBI later publishes `VideoUrl` in the documented API or supplies a documented stream URL/permission, the existing `IBI511Cameras` parser and HLS policy relay are the intended integration points.
