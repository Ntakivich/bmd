#!/usr/bin/env python3
"""Builds leftovers.json: which paths each app leaves behind, distilled from Homebrew Cask.

Homebrew's casks list, per app, what its uninstaller misses (`zap`) and what it deletes
(`uninstall delete:`). The data is BSD 2-Clause licensed; see leftovers-LICENSE.txt.

    scripts/update-leftovers.py [cask.json]

Without an argument the current data is downloaded from formulae.brew.sh. The input is
treated as untrusted: only paths in an allowlist of per-app places survive, and nothing
that would name a whole shared folder.
"""
import json, os, re, sys, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Packages/BMDCore/Sources/BMDCore/Resources/leftovers.json")
SOURCE = "https://formulae.brew.sh/api/cask.json"

# Per-app places: an entry must lie strictly inside one of these.
PLACES = [
    "~/Library/" + p for p in (
        "Application Scripts", "Application Support", "Caches", "Containers", "Group Containers", "HTTPStorages", "Logs",
        "Preferences", "Saved Application State", "WebKit", "LaunchAgents")
] + ["/Library/" + p for p in (
        "Application Support", "Caches", "Logs", "Preferences", "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools",
        "Audio/Plug-Ins/HAL")]
# Folders inside those places that many apps share; never an entry themselves.
SHARED = {
    "google", "microsoft", "adobe", "mozilla", "apple", "jetbrains", "crashreporter", "com.apple.sharedfilelist", "byhost",
    "caches", "logs", "electron", "cef", "chromium", "java", "oracle", "python", "ruby", "perl", "homebrew", "steam", "unity",
    "clouddocs", "addressbook", "diskimages", "diagnosticreports", "mobilesync", "quick look", "icloud", "microsoft/edge",
    "sparkle", "fonts", "qt", "qtproject", "node", "npm", "nvim", "pip", "kotlin", "gradle",
}
BAD = re.compile(r"[\x00-\x1f]|\.\.|//|\$|`")


def strings(value):
    if isinstance(value, str):
        return [value]
    if isinstance(value, list):
        return [s for item in value for s in strings(item)]
    return []


def clean(path):
    path = path.strip().rstrip("/")
    if BAD.search(path) or len(path) > 200:
        return None
    for place in PLACES:
        if path.startswith(place + "/"):
            rest = path[len(place) + 1:]
            parts = rest.split("/")
            if len(parts) > 2:
                return None
            lowered = rest.lower()
            if lowered in SHARED or lowered.startswith("com.apple.") or "com.apple." in lowered or lowered.startswith("group.com.apple"):
                return None
            # Wildcards must leave enough of a name to mean one app.
            for part in parts:
                literal = re.sub(r"[*?\[\]{}]", "", part)
                if len(literal) < 4:
                    return None
            first = parts[0]
            if len(parts) == 2 and place.endswith("Containers"):
                return None
            if "[" in rest or "{" in rest:
                return None
            # `*.foo` may match anything ending so; fine for group containers, not elsewhere.
            if first.startswith("*") and "Group Containers" not in place and "Application Scripts" not in place:
                return None
            return path
    return None


def app_names(artifacts):
    names = set()
    for artifact in artifacts:
        for key in ("app", "suite"):
            for item in artifact.get(key, []):
                if isinstance(item, str):
                    names.add(os.path.basename(item))
                elif isinstance(item, dict) and isinstance(item.get("target"), str):
                    names.add(os.path.basename(item["target"]))
        if isinstance(artifact.get("target"), str) and artifact["target"].endswith(".app"):
            names.add(os.path.basename(artifact["target"]))
        for key in ("uninstall", "zap"):
            for block in artifact.get(key, []):
                if isinstance(block, dict):
                    for path in strings(block.get("delete")):
                        base = os.path.basename(path.rstrip("/"))
                        if path.startswith("/Applications/") and base.endswith(".app") and "*" not in base:
                            names.add(base)
    return sorted({n[:-4] for n in names if n.endswith(".app") and len(n) > 4})


def main():
    if len(sys.argv) > 1:
        with open(sys.argv[1], encoding="utf-8") as handle:
            casks = json.load(handle)
    else:
        with urllib.request.urlopen(SOURCE, timeout=120) as response:
            casks = json.load(response)
    apps = []
    for cask in casks:
        artifacts = [a for a in cask.get("artifacts", []) if isinstance(a, dict)]
        names = app_names(artifacts)
        paths, packages = set(), set()
        for artifact in artifacts:
            for key in ("zap", "uninstall"):
                for block in artifact.get(key, []):
                    if not isinstance(block, dict):
                        continue
                    if key == "uninstall":
                        packages.update(p for p in strings(block.get("pkgutil")) if re.fullmatch(r"[A-Za-z0-9._-]{6,}", p))
                    for kind in ("trash", "delete"):
                        for raw in strings(block.get(kind)):
                            path = clean(raw)
                            if path:
                                paths.add(path)
        title = (cask.get("name") or [cask.get("token")])[0]
        # Without an app name there is no way to tell whether the app is still here.
        if not names or not paths or not isinstance(title, str) or len(title) > 60:
            continue
        entry = {"name": title, "apps": names, "paths": sorted(paths)}
        if packages:
            entry["packages"] = sorted(packages)
        apps.append(entry)
    apps.sort(key=lambda a: (a["name"].lower(), a["apps"]))
    # Written beside it and then swapped in, so a failure never leaves half a file.
    with open(OUT + ".tmp", "w", encoding="utf-8") as handle:
        handle.write('{"version":1,"source":"Homebrew Cask (BSD 2-Clause)","apps":[\n')
        handle.write(",\n".join(json.dumps(a, ensure_ascii=False, separators=(",", ":")) for a in apps))
        handle.write("\n]}\n")
    os.replace(OUT + ".tmp", OUT)
    print(f"{len(apps)} apps, {sum(len(a['paths']) for a in apps)} paths, {os.path.getsize(OUT) // 1024} KB")


if __name__ == "__main__":
    main()
