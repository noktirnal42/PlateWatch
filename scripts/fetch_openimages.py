#!/usr/bin/env python3 -I
"""Fetch licensed Open Images boxes + photos for detector training.

Usage: python3 -I scripts/fetch_openimages.py <out dir> [--vehicle-cap 1500]

Writes, for each of <out>/plate and <out>/vehicle:
  raw/<ImageID>.jpg        Open Images 300K-pixel thumbnails (box coordinates are normalized, so they still apply)
  boxes.json               {"boxes": {"<subset>/<ImageID>": [[xmin, xmax, ymin, ymax], ...]}}   (plate)
                           {"boxes": {"<subset>/<ImageID>": [["Car", xmin, xmax, ymin, ymax], ...]}}   (vehicle)
  ATTRIBUTION.json         per-image author, Flickr page, licence, rotation

Rules (docs/MODEL-TRAINING.md section 0 and 2):
  * Annotations are CC BY 4.0. Only photos whose own licence is CC BY 2.0 are kept; the author is recorded.
  * The big annotation CSVs are streamed and filtered; they are never stored.
  * Images with a non-zero Rotation tag are skipped so boxes stay correct.
  * Eight polite parallel downloads; resumable (existing files are kept).
"""
import csv, io, json, os, sys, urllib.request
from concurrent.futures import ThreadPoolExecutor

B = "https://storage.googleapis.com/openimages"
CC_BY_2 = "https://creativecommons.org/licenses/by/2.0/"
PLATE = "/m/01jfm_"
VEHICLES = {"/m/0k4j": "Car", "/m/01bjv": "Bus", "/m/07r04": "Truck", "/m/0h2r6": "Van",
            "/m/012n7d": "Ambulance", "/m/0pg52": "Taxi", "/m/04_sv": "Motorcycle"}
ANNOTATIONS = {"train": B + "/v6/oidv6-train-annotations-bbox.csv",
               "validation": B + "/v5/validation-annotations-bbox.csv",
               "test": B + "/v5/test-annotations-bbox.csv"}
IMAGES = {"train": B + "/2018_04/train/train-images-boxable-with-rotation.csv",
          "validation": B + "/2018_04/validation/validation-images-with-rotation.csv",
          "test": B + "/2018_04/test/test-images-with-rotation.csv"}
UA = "PlateWatch-training-fetch/0.1 (https://github.com/noktirnal42/PlateWatch; CC BY training data)"

out = sys.argv[1]
cap = int(sys.argv[sys.argv.index("--vehicle-cap") + 1]) if "--vehicle-cap" in sys.argv else 1500


def stream_rows(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=120) as r:
        yield from csv.DictReader(io.TextIOWrapper(r, encoding="utf-8", newline=""))


def collect_boxes(subset):
    plate, vehicle = {}, {}
    for row in stream_rows(ANNOTATIONS[subset]):
        label = row["LabelName"]
        if row.get("IsGroupOf") == "1" or row.get("IsDepiction") == "1":
            continue
        box = [float(row[k]) for k in ("XMin", "XMax", "YMin", "YMax")]
        if label == PLATE:
            plate.setdefault(row["ImageID"], []).append(box)
        elif label in VEHICLES:
            vehicle.setdefault(row["ImageID"], []).append([VEHICLES[label]] + box)
    return plate, vehicle


def image_meta(subset, wanted):
    meta = {}
    for row in stream_rows(IMAGES[subset]):
        iid = row["ImageID"]
        if iid in wanted and row["License"] == CC_BY_2 and row.get("Rotation", "0") in ("", "0", "0.0"):
            meta[iid] = {"id": iid, "author": row["Author"], "landingURL": row["OriginalLandingURL"], "license": row["License"],
                         "title": row["Title"], "rotation": row.get("Rotation", ""),
                         "url": row.get("Thumbnail300KURL") or row["OriginalURL"]}
    return meta


def download(task):
    path, url = task
    if os.path.exists(path):
        return True
    try:
        req = urllib.request.Request(url, headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=60) as r:
            data = r.read()
        if len(data) < 2000:
            return False
        with open(path, "wb") as f:
            f.write(data)
        return True
    except Exception:
        return False


def balanced_vehicle_pick(vehicle, capacity):
    """At most `capacity` images per vehicle class, images with several classes counted once per class."""
    counts, picked = {c: 0 for c in VEHICLES.values()}, {}
    for iid, boxes in sorted(vehicle.items()):
        classes = {b[0] for b in boxes}
        if all(counts[c] >= capacity for c in classes):
            continue
        picked[iid] = boxes
        for c in classes:
            counts[c] += 1
    return picked


for kind in ("plate", "vehicle"):
    os.makedirs(os.path.join(out, kind, "raw"), exist_ok=True)

boxes = {"plate": {}, "vehicle": {}}
attribution = {"plate": [], "vehicle": []}
for subset in ("validation", "test", "train"):
    print(f"[{subset}] streaming annotations ...", flush=True)
    plate, vehicle = collect_boxes(subset)
    if subset == "train":
        vehicle = balanced_vehicle_pick(vehicle, cap)
    # validation and test photos count toward the plate set only when they are the plate class; vehicles come from train
    if subset != "train":
        vehicle = {}
    wanted = set(plate) | set(vehicle)
    print(f"[{subset}] plate images {len(plate)}, vehicle images {len(vehicle)}; reading licences ...", flush=True)
    meta = image_meta(subset, wanted)
    for kind, found in (("plate", plate), ("vehicle", vehicle)):
        tasks, keep = [], []
        for iid, bxs in found.items():
            if iid in meta:
                tasks.append((os.path.join(out, kind, "raw", iid + ".jpg"), meta[iid]["url"]))
                keep.append((iid, bxs))
        with ThreadPoolExecutor(8) as pool:
            results = list(pool.map(download, tasks))
        ok = 0
        for (iid, bxs), good in zip(keep, results):
            if good:
                boxes[kind][f"{subset}/{iid}"] = bxs
                attribution[kind].append(meta[iid])
                ok += 1
        print(f"[{subset}] {kind}: kept {ok} of {len(found)} (CC BY 2.0 only)", flush=True)
    for kind in boxes:
        base = os.path.join(out, kind)
        json.dump({"boxes": boxes[kind]}, open(os.path.join(base, "boxes.json"), "w"))
        json.dump(attribution[kind], open(os.path.join(base, "ATTRIBUTION.json"), "w"), indent=1)

print({k: len(v) for k, v in boxes.items()})
