#!/usr/bin/env python3 -I
"""Build a Create ML object-detection dataset from Open Images vehicle boxes (scripts/fetch_openimages.py output).

Usage: python3 -I scripts/make_vehicle_dataset.py <training/openimages/vehicle dir> <out dir>
Reads  <dir>/raw/<ImageID>.jpg, <dir>/boxes.json, <dir>/ATTRIBUTION.json
Writes <out>/{train,validation,test}/ (images + annotations.json) and <out>/ATTRIBUTION.md

Classes are merged to what the detector stage needs; the type classifier does the finer split afterwards:
  car = Car + Taxi, truck = Truck + Van + Ambulance, bus = Bus, motorcycle = Motorcycle.
Annotations are Create ML pixel boxes (centre x/y, width, height, origin top-left). Every photo is CC BY 2.0; the
Flickr author is credited in ATTRIBUTION.md. Rotated photos were already dropped by the fetch script.
"""
import hashlib, json, os, shutil, sys
from PIL import Image

root, out = sys.argv[1], sys.argv[2]
MERGE = {"Car": "car", "Taxi": "car", "Truck": "truck", "Van": "truck", "Ambulance": "truck",
         "Bus": "bus", "Motorcycle": "motorcycle"}
boxes = json.load(open(os.path.join(root, "boxes.json")))["boxes"]
attr = {a["id"]: a for a in json.load(open(os.path.join(root, "ATTRIBUTION.json")))}
shutil.rmtree(out, ignore_errors=True)
splits = {"train": [], "validation": [], "test": []}
skipped = {"missing": 0, "no-boxes": 0}
for key, bxs in sorted(boxes.items()):
    iid = key.split("/")[1]
    path = os.path.join(root, "raw", iid + ".jpg")
    try: w, h = Image.open(path).size
    except Exception: skipped["missing"] += 1; continue
    anns = []
    for cls, xmin, xmax, ymin, ymax in bxs:
        bw, bh = (xmax - xmin) * w, (ymax - ymin) * h
        if bw < 0.03 * w or bh < 0.03 * h: continue            # too small to label reliably
        anns.append({"label": MERGE[cls], "coordinates": {
            "x": round((xmin + xmax) / 2 * w), "y": round((ymin + ymax) / 2 * h),
            "width": round(bw), "height": round(bh)}})
    if not anns: skipped["no-boxes"] += 1; continue
    bucket = int(hashlib.sha256(iid.encode()).hexdigest(), 16) % 10
    splits["train" if bucket < 8 else "validation" if bucket == 8 else "test"].append((iid, path, anns))

credit = ["# Attribution", "", "Google Open Images (annotations CC BY 4.0); each photo CC BY 2.0 by its Flickr author:", ""]
for split, items in splits.items():
    d = os.path.join(out, split); os.makedirs(d, exist_ok=True)
    ann = []
    for iid, path, anns in items:
        shutil.copy2(path, os.path.join(d, iid + ".jpg"))
        ann.append({"image": iid + ".jpg", "annotations": anns})
        a = attr[iid]
        credit.append(f"- {iid}: “{a['title']}” by {a['author']} — {a['landingURL']} — CC BY 2.0")
    json.dump(ann, open(os.path.join(d, "annotations.json"), "w"))
    n = {}
    for _, _, anns in items:
        for x in anns: n[x["label"]] = n.get(x["label"], 0) + 1
    print(f"{split:10s} {len(items):5d} images  {n}")
open(os.path.join(out, "ATTRIBUTION.md"), "w").write("\n".join(credit) + "\n")
print("skipped:", skipped, "->", out)
