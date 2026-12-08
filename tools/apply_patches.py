#!/usr/bin/env python3
"""Wendet patches/patches.json an (von build_ubuntu.sh benutzt).
Jeder Patch muss genau `count` Treffer haben (-1 = mindestens einer), sonst bricht das Skript ab.
So schlaegt eine Aenderung im Upstream-Code laut fehl und wird nicht still ignoriert."""
import json, re, sys, pathlib

def main(roots, patch_file):
    patches = json.load(open(patch_file, encoding="utf-8"))
    for p in patches:
        f = pathlib.Path(roots[p["repo"]]) / p["file"]
        if not f.exists():
            sys.exit(f"FEHLER: {f} existiert nicht ({p.get('why','')})")
        text = f.read_text(encoding="utf-8").replace("\r\n", "\n")
        if p["mode"] == "regex":
            new, n = re.subn(p["find"], lambda m: p["replace"], text, flags=re.S)
        else:
            n = text.count(p["find"])
            new = text.replace(p["find"], p["replace"])
        want = p["count"]
        if (want == -1 and n < 1) or (want != -1 and n != want):
            sys.exit(f"FEHLER: {f}: {n} Treffer, erwartet {want}\n  suche: {p['find'][:90]!r}\n  Upstream hat sich geaendert - Patch anpassen.")
        f.write_bytes(new.encode("utf-8"))
        print(f"  ok  {p['repo']}/{p['file']} ({n}x)")

if __name__ == "__main__":
    main({"vector": sys.argv[1], "lsposed": sys.argv[2]}, sys.argv[3])
