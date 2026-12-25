#!/usr/bin/env python3
"""Copies what a UI test run recorded out of its exported attachments.

usage: attachments.py <exported folder> <folder to fill>

`xcresulttool export attachments` writes files under generated names next to a manifest
that says which is which. Screenshots, recordings and the UI hierarchy are kept, under
names an artifact accepts; the rest is of no use outside Xcode.
"""
import json
import os
import re
import shutil
import sys


def main(folder, kept):
    os.makedirs(kept, exist_ok=True)
    manifest = os.path.join(folder, "manifest.json")
    if not os.path.exists(manifest):
        print("nothing was exported")
        return
    for test in json.load(open(manifest)):
        case = re.sub(r"\W+", "", test.get("testIdentifier", "").split("/")[-1])
        for item in test.get("attachments", []):
            source = os.path.join(folder, item["exportedFileName"])
            name = item.get("suggestedHumanReadableName", item["exportedFileName"])
            name = re.sub(r"_\d+_[0-9A-F-]{36}", "", name)
            if name.startswith("App UI hierarchy"):
                name = "UI hierarchy.txt"
            if not name.lower().endswith((".png", ".mp4", "hierarchy.txt")) or not os.path.exists(source):
                continue
            name = re.sub(r"[^A-Za-z0-9 ._-]", "_", name)
            if not name[:2].isdigit():
                name = case + " " + name
            shutil.copy(source, os.path.join(kept, name))
    print("\n".join(sorted(os.listdir(kept))))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
