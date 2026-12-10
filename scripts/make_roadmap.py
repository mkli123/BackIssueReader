#!/usr/bin/env python3
"""Write the public ROADMAP.md from the private, gitignored TODO.md.

TODO.md is an Obsidian Tasks list (## Now / ## Next / ## Someday / ## Maintenance / ## Done).
Only open tasks under Now, Next and Someday are copied. From each task the script drops
#tags, dates, priority and recurrence markers, and anything after " // " (private notes).
Tasks tagged #private are left out entirely. ROADMAP.md is only rewritten when it changes.

Usage: scripts/make_roadmap.py [--check]   (--check: exit 1 if ROADMAP.md is out of date)
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TODO = ROOT / "TODO.md"
ROADMAP = ROOT / "ROADMAP.md"

SECTIONS = {"Now": "In progress", "Next": "Planned", "Someday": "Ideas"}
TASK = re.compile(r"^- \[ \] (.*)$")
MARKERS = re.compile(r"\s*(?:[📅⏳🛫➕✅❌]\s*\d{4}-\d{2}-\d{2}|🔁[^#📅⏫🔼🔽⏬🔺]*|[⏫🔼🔽⏬🔺])")
TAG = re.compile(r"(?:^|\s)#[\w/-]+")

HEADER = """# Roadmap

What's planned for BackIssueReader, roughly in order. Generated from the author's task list,
so it changes as plans do; nothing here is a promise. Ideas and requests are welcome as issues.
"""


def clean(text):
    if re.search(r"(?:^|\s)#private\b", text):
        return None
    text = text.split(" // ", 1)[0]
    text = MARKERS.sub("", text)
    text = TAG.sub("", text)
    return " ".join(text.split()) or None


def build(todo_text):
    groups = {k: [] for k in SECTIONS}
    section = None
    for line in todo_text.splitlines():
        if line.startswith("## "):
            section = line[3:].strip()
            continue
        m = TASK.match(line)
        if m and section in groups:
            task = clean(m.group(1))
            if task and task not in groups[section]:
                groups[section].append(task)
    out = [HEADER]
    for key, title in SECTIONS.items():
        if groups[key]:
            out.append(f"## {title}\n")
            out += [f"- {t}" for t in groups[key]]
            out.append("")
    return "\n".join(out).rstrip() + "\n"


def main():
    if not TODO.exists():
        print("no TODO.md here; ROADMAP.md left as it is")
        return 0
    new = build(TODO.read_text(encoding="utf-8"))
    old = ROADMAP.read_text(encoding="utf-8") if ROADMAP.exists() else None
    if new == old:
        return 0
    if "--check" in sys.argv:
        print("ROADMAP.md is out of date; run scripts/make_roadmap.py")
        return 1
    tmp = ROADMAP.with_name("ROADMAP.md.tmp")
    tmp.write_text(new, encoding="utf-8")
    tmp.replace(ROADMAP)
    print("ROADMAP.md updated")
    return 0


if __name__ == "__main__":
    sys.exit(main())
