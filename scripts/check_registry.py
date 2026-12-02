#!/usr/bin/env python3
"""Release-integrity check for models/registry.json.

Offline (always): schema sanity — unique names, https URLs, 64-hex SHA-256, a licence and an input description on every
entry, and no placeholder values.
Online (--release TAG): compares every entry's sha256 with the digest GitHub reports for the published asset of that name,
so a re-uploaded asset (``aa`` output is not byte-reproducible) can never silently diverge from the pinned hash.
Never downloads weights.
"""
import argparse, json, re, sys, urllib.request

REPO = "noktirnal42/PlateWatch"
HEX64 = re.compile(r"^[0-9a-f]{64}$")


def check_entries(registry):
    problems, seen = [], set()
    for e in registry.get("entries", []):
        n = e.get("name", "<unnamed>")
        if n in seen:
            problems.append(f"{n}: duplicate name")
        seen.add(n)
        if not HEX64.match(e.get("sha256", "")):
            problems.append(f"{n}: sha256 is not 64 lowercase hex characters")
        url = e.get("url", "")
        if not url.startswith("https://") or "REPLACE" in url:
            problems.append(f"{n}: url must be https and not a placeholder")
        for field in ("license", "version", "task"):
            if not str(e.get(field, "")).strip():
                problems.append(f"{n}: missing {field}")
        if not str(e.get("inputDescription") or e.get("input") or "").strip():
            problems.append(f"{n}: missing input description")
    return problems


def published_digests(tag, opener=urllib.request.urlopen):
    req = urllib.request.Request(f"https://api.github.com/repos/{REPO}/releases/tags/{tag}",
                                 headers={"Accept": "application/vnd.github+json", "User-Agent": "platewatch-registry-check"})
    with opener(req, timeout=30) as r:
        assets = json.load(r)["assets"]
    return {a["name"]: (a.get("digest") or "").removeprefix("sha256:") for a in assets}


def check_release(registry, digests, tag):
    problems = []
    for e in registry.get("entries", []):
        if f"/{tag}/" not in e.get("url", ""):
            continue  # entries pinned to another release are checked against that release
        asset = e["url"].rsplit("/", 1)[-1]
        got = digests.get(asset)
        if got is None:
            problems.append(f"{e['name']}: asset {asset} not found in release {tag}")
        elif got != e.get("sha256"):
            problems.append(f"{e['name']}: registry sha256 {e.get('sha256','')[:12]}… != published {got[:12]}…")
    return problems


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--registry", default="models/registry.json")
    ap.add_argument("--release", help="also compare with the published assets of this release tag")
    args = ap.parse_args(argv)
    registry = json.load(open(args.registry))
    problems = check_entries(registry)
    if args.release:
        problems += check_release(registry, published_digests(args.release), args.release)
    for p in problems:
        print("FAIL", p)
    print("registry OK" if not problems else f"{len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
