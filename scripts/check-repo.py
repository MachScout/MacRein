#!/usr/bin/env python3
"""Rules of the repository that a program can check: scripts/check-repo.py

Everything on master becomes public, so this runs before every push to it (.githooks/pre-push) and before a release.
Words that must not become public but should not be written here either (names of other projects, of machines) go into
.git/info/private-words, one regular expression per line. That file is never a part of the repository.
"""
import getpass, json, re, subprocess, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
bad = []


def git(*a): return subprocess.run(["git", "-C", str(root), *a], capture_output=True, text=True, check=True).stdout


files = [root / f for f in git("ls-files", "-co", "--exclude-standard", "-z").split("\0") if f]
texts = {}
for f in files:
    if f.is_symlink() or not f.is_file(): continue
    if f.stat().st_size > 3_000_000: bad.append(f"{f.relative_to(root)}: larger than 3 MB")
    try: texts[f.relative_to(root).as_posix()] = f.read_text(encoding="utf-8")
    except UnicodeDecodeError: pass

# English everywhere, except in tests of letters that are not Latin, and in the library.
other_letters = {f"Tests/ScreenSharingCoreTests/{t}Tests.swift" for t in ("Command", "Key", "Service")}
private = [rf"/Users/{re.escape(getpass.getuser())}\b", r"BEGIN [A-Z ]*PRIVATE KEY", r"\bgh[pousr]_[A-Za-z0-9]{30,}", r"\bsk-[A-Za-z0-9-]{30,}", r"\bAKIA[0-9A-Z]{16}\b"]
extra = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir").strip()) / "info/private-words"
if extra.exists(): private += [w for w in extra.read_text().splitlines() if w.strip() and not w.startswith("#")]
credit = r"(?i)generated (with|by) \[?(claude|codex|copilot)|co-authored-by:.*(claude|codex|copilot|anthropic|openai)|claude-session:"
for name, text in texts.items():
    if name == "scripts/check-repo.py": continue
    for i, line in enumerate(text.splitlines(), 1):
        if name not in other_letters and not name.startswith("Vendor/rootshell-vnc/") and re.search("[\u0400-\u04FF]", line):
            bad.append(f"{name}:{i}: not in English")
        if re.search(credit, line): bad.append(f"{name}:{i}: credit to an AI tool")
        for p in private:
            if re.search(p, line): bad.append(f"{name}:{i}: private: {p}")
message = git("log", "-1", "--format=%B")
if re.search(credit, message): bad.append("the last commit: credit to an AI tool")
if re.search("[\u0400-\u04FF]", message): bad.append("the last commit: not in English")

version = re.search(r'^let version = "([^"]+)"$', texts["Sources/macrein/main.swift"], re.M)[1]
if f"## {version} " not in texts["CHANGELOG.md"]: bad.append(f"CHANGELOG.md: nothing about {version}")

# The libraries inside the program are named with their versions.
libraries = {p["identity"]: p["state"].get("version", "?") for p in json.loads(texts["Package.resolved"])["pins"]}
copied = re.search(r"kitknox/rootshell-vnc\) v([0-9.]+)", texts["Vendor/README.md"])
libraries["rootshell-vnc"] = copied[1] if copied else "?"
for library, its in libraries.items():
    if not re.search(rf"^{re.escape(library)} +{re.escape(its)} ", texts["THIRD_PARTY_NOTICES.txt"], re.M | re.I):
        bad.append(f"THIRD_PARTY_NOTICES.txt: {library} is {its} now")


def headings(text):
    seen, out = {}, set()
    for line in re.sub(r"^```.*?^```", "", text, flags=re.S | re.M).splitlines():
        if m := re.match(r"#{1,6}\s+(.*)", line):
            a = re.sub(r"[^\w\- ]", "", re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", m[1]).strip().lower()).replace(" ", "-")
            n = seen.get(a, 0); seen[a] = n + 1; out.add(f"{a}-{n}" if n else a)
    return out


# Links between the documents.
for name, text in texts.items():
    if not name.endswith(".md") or name.startswith("Vendor/rootshell-vnc/"): continue
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    for link in re.findall(r"\]\(([^)\s]+)\)", text):
        # The README is in the ZIP too, so its links are whole addresses.
        if link.startswith(own := "https://github.com/MachScout/MacRein/blob/master/"):
            link = "/".join([".."] * name.count("/") + [link.removeprefix(own)])
        if re.match(r"[a-z]+:", link): continue
        path, _, part = link.partition("#")
        to = ((root / name).parent / path).resolve() if path else root / name
        if not to.exists(): bad.append(f"{name}: no file {link}")
        elif part and to.suffix == ".md" and part not in headings(to.read_text(encoding="utf-8")): bad.append(f"{name}: no heading {link}")

for line in bad: print(line)
print(f"{len(files)} files, version {version}: " + ("all right" if not bad else f"{len(bad)} problems"))
sys.exit(1 if bad else 0)
