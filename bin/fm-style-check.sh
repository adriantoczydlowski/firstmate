#!/usr/bin/env bash
# fm-style-check.sh - enforce the house style rules a script can decide:
# one sentence per line and no em dash in Markdown, and no implementation
# source-byte reads in tests.
#
# Usage:
#   bin/fm-style-check.sh [--root <repo>]
#
# Scope is every Markdown file and every tests/*.test.sh that git lists in the
# root, tracked or untracked but not ignored.
#
# Markdown rules, judged per physical line outside front matter, fenced code,
# and inline code spans:
#   - em dash: the line holds U+2014; use a plain dash.
#   - sentences: the line holds a sentence end (., !, or ?, then optional
#     closing quotes, brackets, or emphasis) followed by whitespace and a
#     capital letter.  A period after e.g., i.e., etc., vs., cf., approx., al.,
#     or a single letter is not a sentence end.  Headings, table rows, HTML
#     lines and comments, link reference definitions, and regions between
#     "BEGIN GENERATED" and "END GENERATED" markers are not prose lines and are
#     skipped.  A leading list marker (-, *, +, 1., a., e-skip.), blockquote
#     marker, per-harness "{harness,...}" tag, ID label such as "R1.", and
#     leading bold label such as "**Label.**" open the line rather than end a
#     sentence.  Split a flagged line at its sentence end and indent the
#     continuation under the same marker.
#
# Test rule: a tests/*.test.sh line outside comments and heredoc bodies fails
# when a reader command (grep, rg, sed, awk, cat, head, tail, cut, wc, sort,
# diff, cmp, tr) takes a file under bin/ as an operand, by "$ROOT/bin/...", a
# relative bin/ path, a variable assigned to one of those, or an input
# redirect.  Run the subject instead and assert its behavior.  This is a
# heuristic: it does not prove the absence of source-byte assertions.
# tests/source-byte-allowlist.tsv lists the existing reads that predate the
# check, one "<path><TAB><line with surrounding whitespace removed>" per entry;
# an entry that no longer matches a flagged line also fails, so the list only
# shrinks.
set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
exec python3 - "$@" <<'PY'
from __future__ import annotations

import argparse
import re
import shlex
import subprocess
import sys
from pathlib import Path

ALLOWLIST = "tests/source-byte-allowlist.tsv"
EM_DASH = "—"

# Markdown.
FENCE_RE = re.compile(r"^\s*(?:>\s?)*(`{3,}|~{3,})")
PREFIX_RE = re.compile(
    r"^(?P<lead>\{[a-z0-9,-]+\}\s)?"
    r"(?P<quote>\s*(?:>\s?)*)"
    r"(?P<marker>(?:[-*+:]|\d+[.)]|[a-z](?:-[a-z]+)?[.)])\s+)?"
    r"(?P<label>[A-Z]+[0-9]+[.:]\s+)?"
)
CODE_RE = re.compile(r"(`+)(?:(?!\1).)+?\1")
LINK_TARGET_RE = re.compile(r"\]\([^)]*\)")
AUTOLINK_RE = re.compile(r"<[a-z]+://[^>]*>")
URL_RE = re.compile(r"https?://\S+")
BOLD_LABEL_RE = re.compile(r"(\*\*|__)(?:(?!\1).)+?\1")
SENTENCE_END_RE = re.compile(r"(\S*?)([.!?]+)([\"')\]*_]*)\s+([\"'(\[*_]*)[A-Z]")
LINK_DEF_RE = re.compile(r"^\[[^\]]+\]:\s")
NOT_SENTENCE_END = {"e.g", "i.e", "etc", "vs", "cf", "approx", "al"}

# Tests.
READERS = {"grep", "egrep", "fgrep", "rg", "sed", "awk", "gawk", "cat", "head",
           "tail", "cut", "wc", "sort", "diff", "cmp", "tr"}
PATTERN_FIRST = {"grep", "egrep", "fgrep", "rg", "sed", "awk", "gawk"}
BIN_PATH_RE = re.compile(r"^(?:\$\{?ROOT\}?/|\./)?bin/[A-Za-z0-9_./-]+$")
ASSIGN_RE = re.compile(r"^\s*(?:local\s+|readonly\s+|export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(\S+)\s*$")
VAR_RE = re.compile(r"^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?$")
REDIRECT_RE = re.compile(r"(?<![<0-9])<\s*\"?(\$\{?ROOT\}?/bin/[A-Za-z0-9_./-]+|bin/[A-Za-z0-9_./-]+)")
HEREDOC_RE = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
SEGMENT_SPLIT_RE = re.compile(r"\|\||&&|[|;]|\$\(|`|\(|\)")


def listed(root: Path, *patterns: str) -> list[str]:
    out = subprocess.run(
        ["git", "-C", str(root), "ls-files", "--cached", "--others",
         "--exclude-standard", "--", *patterns],
        capture_output=True, text=True, check=True,
    ).stdout
    return sorted({p for p in out.splitlines() if (root / p).is_file()})


def mask(text: str, pattern: re.Pattern, fill: str) -> str:
    return pattern.sub(lambda m: fill * len(m.group(0)), text)


def sentence_end(line: str) -> int | None:
    """Offset in line where a second sentence starts, or None."""
    prefix = PREFIX_RE.match(line)
    start = prefix.end()
    body = mask(line, CODE_RE, "C")
    body = LINK_TARGET_RE.sub(lambda m: "]" + "x" * (len(m.group(0)) - 1), body)
    body = mask(body, AUTOLINK_RE, "x")
    body = mask(body, URL_RE, "x")
    label = BOLD_LABEL_RE.match(body, start)
    if label:
        start = label.end()
    for m in SENTENCE_END_RE.finditer(body, start):
        word = m.group(1).lstrip("([*_\"'")
        if m.group(2) == "." and (word in NOT_SENTENCE_END or re.fullmatch(r"[A-Za-z]", word)):
            continue
        return m.start(4)
    return None


def check_markdown(root: Path, rel: str) -> list[str]:
    problems: list[str] = []
    lines = (root / rel).read_text(encoding="utf-8").split("\n")
    fence = None
    front = bool(lines) and lines[0].strip() == "---"
    html = generated = False
    for number, line in enumerate(lines, 1):
        if front:
            if number > 1 and line.strip() == "---":
                front = False
            continue
        fence_match = FENCE_RE.match(line)
        if fence_match:
            token = fence_match.group(1)
            if fence is None:
                fence = token
            elif token[0] == fence[0] and len(token) >= len(fence) \
                    and line.strip().lstrip(">").strip() == token:
                fence = None
            continue
        if fence:
            continue
        if EM_DASH in mask(line, CODE_RE, "C"):
            problems.append(f"{rel}:{number}: em dash; use a plain dash")
        stripped = line.strip()
        if "BEGIN GENERATED" in stripped:
            generated = True
            continue
        if "END GENERATED" in stripped:
            generated = False
            continue
        if generated:
            continue
        if html:
            html = "-->" not in stripped
            continue
        if stripped.startswith("<!--") and "-->" not in stripped:
            html = True
            continue
        if (not stripped or stripped[0] in "#|<" or LINK_DEF_RE.match(stripped)):
            continue
        if sentence_end(line) is not None:
            problems.append(f"{rel}:{number}: more than one sentence on one line; "
                            "put each sentence on its own line")
    return problems


def raw_words(segment: str) -> list[str]:
    try:
        lexer = shlex.shlex(segment, posix=False, punctuation_chars=False)
        lexer.whitespace_split = True
        return list(lexer)
    except ValueError:
        return segment.split()


def unquote(word: str) -> str:
    if len(word) >= 2 and word[0] == word[-1] and word[0] in "\"'":
        return word[1:-1]
    return word


def reads_bin(segment: str, bin_vars: set[str]) -> bool:
    tokens = [unquote(w) for w in raw_words(segment)]
    index = 0
    while index < len(tokens) and (re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", tokens[index])
                                   or tokens[index] in {"!", "if", "then", "elif", "while",
                                                        "until", "do", "command", "exec"}):
        index += 1
    if index >= len(tokens):
        return False
    command = tokens[index].rsplit("/", 1)[-1]
    if command not in READERS:
        return False
    args = tokens[index + 1:]
    pattern_pending = command in PATTERN_FIRST and not any(
        a in {"-e", "-f", "--file", "--regexp"} or a.startswith(("--regexp=", "--file="))
        for a in args)
    for arg in args:
        if arg.startswith("-") and arg != "-":
            continue
        if pattern_pending:
            pattern_pending = False
            continue
        if BIN_PATH_RE.match(arg):
            return True
        var = VAR_RE.match(arg)
        if var and var.group(1) in bin_vars:
            return True
    return False


def check_test(root: Path, rel: str) -> list[str]:
    flagged: list[str] = []
    bin_vars: set[str] = set()
    terminator = None
    for number, line in enumerate((root / rel).read_text(encoding="utf-8").split("\n"), 1):
        if terminator is not None:
            if line.strip() == terminator:
                terminator = None
            continue
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        heredoc = HEREDOC_RE.search(line)
        if heredoc:
            terminator = heredoc.group(2)
        assign = ASSIGN_RE.match(line)
        if assign:
            value = unquote(assign.group(2))
            if BIN_PATH_RE.match(value):
                bin_vars.add(assign.group(1))
            else:
                bin_vars.discard(assign.group(1))
        code = line.split(" #", 1)[0]
        if REDIRECT_RE.search(code) or any(
                reads_bin(segment, bin_vars) for segment in SEGMENT_SPLIT_RE.split(code)):
            flagged.append(f"{rel}\t{stripped}")
    return flagged


def load_allowlist(root: Path) -> list[str]:
    path = root / ALLOWLIST
    if not path.is_file():
        return []
    entries = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#"):
            entries.append(line)
    return entries


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Check one sentence per line and no em dash in Markdown, "
                    "and no implementation source-byte reads in tests."
    )
    parser.add_argument("--root", type=Path, default=Path.cwd())
    args = parser.parse_args()
    root = args.root.resolve()
    try:
        markdown = listed(root, "*.md")
        tests = listed(root, "tests/*.test.sh")
    except subprocess.CalledProcessError as exc:
        print(f"fm-style-check: cannot list files in {root}: {exc.stderr.strip()}", file=sys.stderr)
        return 1
    problems: list[str] = []
    for rel in markdown:
        problems.extend(check_markdown(root, rel))
    allowed = load_allowlist(root)
    flagged: list[str] = []
    for rel in tests:
        flagged.extend(check_test(root, rel))
    allowed_set = set(allowed)
    for entry in flagged:
        if entry not in allowed_set:
            rel, text = entry.split("\t", 1)
            problems.append(f"{rel}: reads implementation source bytes from bin/; "
                            f"assert the subject's behavior instead: {text}")
    flagged_set = set(flagged)
    for entry in allowed:
        if entry not in flagged_set:
            problems.append(f"{ALLOWLIST}: entry no longer matches a flagged line; remove it: "
                            f"{entry.replace(chr(9), ' | ', 1)}")
    if problems:
        for problem in problems:
            print(f"fm-style-check: {problem}", file=sys.stderr)
        print(f"fm-style-check: {len(problems)} problem(s); "
              "see the rules in bin/fm-style-check.sh's header", file=sys.stderr)
        return 1
    print(f"fm-style-check: ok markdown={len(markdown)} tests={len(tests)} "
          f"allowlisted_source_reads={len(allowed)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
