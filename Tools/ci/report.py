#!/usr/bin/env python3
"""Turns an xcodebuild log into annotations on the workflow run.

xcodebuild prints thousands of lines; the few that matter are compiler errors and failed
tests. Each becomes a GitHub annotation, and all of them are also printed together at the end
of the step, so the reason a run is red can be read without downloading the whole log.

    python3 Tools/ci/report.py build/xcodebuild.log
"""
import os
import re
import sys

ISSUE = re.compile(r"^(?P<file>/[^:\n]+):(?P<line>\d+):(?:(?P<col>\d+):)? (?P<kind>error|warning): (?P<text>.*)$")
OTHER = re.compile(r"^(?:xcodebuild: )?(?:error|fatal error): (?P<text>.*)$|^(?P<plain>.*\berror: .*)$")


def escape(text):
    return text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def main():
    path = sys.argv[1]
    root = os.environ.get("GITHUB_WORKSPACE", os.getcwd()).rstrip("/") + "/"
    errors, loose, seen = [], [], set()
    with open(path, errors="replace") as log:
        for raw in log:
            line = raw.rstrip("\n")
            found = ISSUE.match(line)
            if found and found["kind"] == "error":
                name = found["file"]
                name = name[len(root):] if name.startswith(root) else name
                key = (name, found["line"], found["text"])
                if key not in seen:
                    seen.add(key)
                    errors.append(key)
                continue
            found = OTHER.match(line)
            if found and not ISSUE.match(line):
                text = (found["text"] or found["plain"] or "").strip()
                if text and text not in seen:
                    seen.add(text)
                    loose.append(text)

    # GitHub shows ten annotations of a kind per step; the rest go into one last annotation.
    for name, number, text in errors[:8]:
        print(f"::error file={escape(name)},line={number}::{escape(text)}")
    rest = [f"{name}:{number}: {text}" for name, number, text in errors[8:]] + loose
    if rest:
        print("::error title=More errors::" + escape("\n".join(rest[:120])))

    print(f"{len(errors)} errors with a place in the code, {len(loose)} others")
    for name, number, text in errors:
        print(f"  {name}:{number}: {text}")
    for text in loose:
        print(f"  {text}")


if __name__ == "__main__":
    main()
