#!/usr/bin/env python3
"""Validate the po/ tree against the strings the views actually translate.

check.sh can only see that the JS parses. A .po file is never compiled by CI
either: it breaks at `po2lmo` time inside the OpenWrt build, long after the
pull request was merged. The three ways that happens are all silent at runtime,
because LuCI falls back to the English msgid without complaining:

  1. a msgid with a typo        -> the translation is never looked up
  2. a msgstr left empty        -> the entry exists but does nothing
  3. a stale file after a UI    -> new strings ship untranslated
     string change

This script compares the msgids in po/*/*.po and po/templates/*.pot with the
string literals passed to _() in the views, so a translation PR is checked by
CI like any other change.

Usage:
  check-po.py              verify (exit 1 on any problem)
  check-po.py --update-pot rewrite po/templates/<pkg>.pot from the sources
"""

import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = "luci-app-atomdns"
SOURCES = ["%s/htdocs/**/*.js" % PKG]
POT = "%s/po/templates/%s.pot" % (PKG, PKG)
PO_GLOB = "%s/po/*/*.po" % PKG

# LuCI hashes the msgid exactly, so the scanner has to match exactly too.
# Both quote styles appear in the tree; a call with a non-literal argument is
# reported rather than skipped, otherwise a refactor could hide strings.
RE_SQ = re.compile(r"(?<![\w$.])_\(\s*'((?:[^'\\]|\\.)*)'\s*\)")
RE_DQ = re.compile(r'(?<![\w$.])_\(\s*"((?:[^"\\]|\\.)*)"\s*\)')
RE_CALL = re.compile(r"(?<![\w$.])_\(")

ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", "'": "'", '"': '"'}


def unescape(literal):
    out = []
    i = 0
    while i < len(literal):
        ch = literal[i]
        if ch == "\\" and i + 1 < len(literal):
            out.append(ESCAPES.get(literal[i + 1], "\\" + literal[i + 1]))
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def source_msgids():
    """Return (set of msgids, list of problems)."""
    ids = set()
    problems = []
    for pattern in SOURCES:
        for path in sorted(glob.glob(os.path.join(ROOT, pattern), recursive=True)):
            text = open(path, encoding="utf-8").read()
            rel = os.path.relpath(path, ROOT)
            matched = 0
            for regex in (RE_SQ, RE_DQ):
                for m in regex.finditer(text):
                    ids.add(unescape(m.group(1)))
                    matched += 1
            # Any _() the scanner did not understand is a blind spot, not a pass.
            calls = len(RE_CALL.findall(text))
            if calls != matched:
                problems.append(
                    "%s: %d _() call(s) matched but %d call(s) present; "
                    "only string literals can be checked" % (rel, matched, calls)
                )
    return ids, problems


def unquote(line):
    value = line.strip()
    if not (value.startswith('"') and value.endswith('"') and len(value) >= 2):
        return None
    return unescape(value[1:-1])


def parse_po(path):
    """Minimal PO parser: returns (header dict, list of entries)."""
    header = {}
    entries = []
    cur = None
    field = None
    # The first block is the header: its msgstr continuation lines are
    # "Key: value" pairs, not a translated string.
    in_header = True
    for raw in open(path, encoding="utf-8"):
        line = raw.rstrip("\n")
        if not line.strip():
            if cur:
                entries.append(cur)
                cur = None
                in_header = False
            field = None
            continue
        if line.startswith("#"):
            if line[1:2] == "," and "fuzzy" in line:
                problems_note.append((path, "entry marked fuzzy"))
            continue
        m = re.match(r"^(msgid|msgstr)(\[[0-9]+\])?\s+(.*)$", line)
        if m:
            field = m.group(1)
            if cur is None:
                cur = {"msgid": "", "msgstr": ""}
            value = unquote(m.group(3))
            if value is None:
                raise ValueError("%s: cannot parse %r" % (path, line))
            cur[field] += value
            continue
        m = re.match(r'^"(.*)"$', line)
        if m and field:
            if in_header and field == "msgstr":
                kv = unescape(m.group(1)).split(":", 1)
                if len(kv) == 2:
                    header[kv[0].strip()] = kv[1].strip()
            else:
                cur[field] += unescape(m.group(1))
            continue
    if cur:
        entries.append(cur)
    return header, entries


problems_note = []


def load_entries(path):
    header, entries = parse_po(path)
    out = {}
    dups = []
    for e in entries:
        msgid = e.get("msgid", "")
        if not msgid:
            continue
        if msgid in out:
            dups.append(msgid)
        out[msgid] = e.get("msgstr", "")
    return header, out, dups


def render_pot(ids):
    lines = [
        'msgid ""',
        'msgstr ""',
        '"Project-Id-Version: %s\\n"' % PKG,
        '"MIME-Version: 1.0\\n"',
        '"Content-Type: text/plain; charset=UTF-8\\n"',
        '"Content-Transfer-Encoding: 8bit\\n"',
        "",
    ]
    for msgid in sorted(ids):
        escaped = msgid.replace("\\", "\\\\").replace('"', '\\"')
        lines += ['msgid "%s"' % escaped, 'msgstr ""', ""]
    return "\n".join(lines)


def main():
    update = "--update-pot" in sys.argv[1:]
    if sys.argv[1:] and not update:
        print("usage: check-po.py [--update-pot]", file=sys.stderr)
        return 2

    problems = []
    src, scan_problems = source_msgids()
    problems += scan_problems
    if not src:
        problems.append("no translatable strings found; the scanner is broken")

    if update:
        path = os.path.join(ROOT, POT)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(render_pot(src))
        print("wrote %s (%d entries)" % (POT, len(src)))
        return 0

    po_files = sorted(glob.glob(os.path.join(ROOT, PO_GLOB)))
    if not po_files:
        problems.append("no po/*/*.po files found")

    for path in po_files:
        rel = os.path.relpath(path, ROOT)
        lang = os.path.basename(os.path.dirname(path))
        header, entries, dups = load_entries(path)

        charset = header.get("Content-Type", "").upper().replace("UTF8", "UTF-8")
        if "CHARSET=UTF-8" not in charset:
            problems.append("%s: header charset is not UTF-8 (%r)" % (rel, charset))
        if header.get("Language", "") != lang:
            problems.append(
                "%s: Language: %r does not match directory %r"
                % (rel, header.get("Language", ""), lang)
            )

        for msgid in dups:
            problems.append("%s: duplicate msgid %r" % (rel, msgid))
        for msgid, msgstr in entries.items():
            if not msgstr.strip():
                problems.append("%s: empty msgstr for %r" % (rel, msgid))
        missing = src - set(entries)
        orphan = set(entries) - src
        for msgid in sorted(missing):
            problems.append("%s: missing translation for %r" % (rel, msgid))
        for msgid in sorted(orphan):
            problems.append(
                "%s: %r is not translated by any view (stale entry)" % (rel, msgid)
            )
        print(
            "ok   %s: %d entries, %d covered"
            % (rel, len(entries), len(set(entries) & src))
        )

    for path, note in problems_note:
        problems.append("%s: %s" % (os.path.relpath(path, ROOT), note))

    # The template has to describe the current sources, or the next translator
    # starts from a stale file and silently misses strings.
    pot_path = os.path.join(ROOT, POT)
    if not os.path.exists(pot_path):
        problems.append("%s: missing (run check-po.py --update-pot)" % POT)
    else:
        _, pot_entries, _ = load_entries(pot_path)
        for msgid in sorted(src - set(pot_entries)):
            problems.append("%s: missing %r" % (POT, msgid))
        for msgid in sorted(set(pot_entries) - src):
            problems.append("%s: stale entry %r" % (POT, msgid))
        print("ok   %s: %d entries" % (POT, len(pot_entries)))

    if problems:
        for p in problems:
            print("FAIL " + p, file=sys.stderr)
        print("po checks failed (%d problem(s))" % len(problems), file=sys.stderr)
        return 1
    print("po checks passed: %d msgids in %d file(s)" % (len(src), len(po_files) + 1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
