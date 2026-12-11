#!/usr/bin/env bash
# fm-skill-check.sh - validate agent skill metadata, the joined-description byte
# ceiling, and the generated skill trigger index.
#
# Usage:
#   bin/fm-skill-check.sh [--root <repo>]
#   bin/fm-skill-check.sh --write-index [--root <repo>]
#   bin/fm-skill-check.sh --description-bytes [--root <repo>]
#
# A skill is every entry under .agents/skills/ that holds a SKILL.md.  A real
# directory there without one fails; a symlinked entry without one (a linked
# harness mod, not a skill) is ignored.
#
# The default check fails, naming the skill, unless every SKILL.md opens with a
# front-matter block whose `name` equals its directory, whose `description` is
# trigger-phrased (it states a load condition with when, whenever, before,
# after, or on a/an/any/each/every), whose `user-invocable` is true or false,
# and whose `metadata.internal` is true.
#
# Skill descriptions are the always-loaded trigger index, so their joined size
# is capped like AGENTS.md: the descriptions, folded as a harness reads them and
# joined with one newline, must fit the UTF-8 byte ceiling in the
# `skillDescriptionByteBudget` key of docs/documentation-audiences.json
# (docs/documentation-audiences.md owns why the ceiling has its value).
#
# The agent-skill-trigger-index skill lists every skill with its description
# between the generated-index markers; the check fails when that list differs
# from the one the current descriptions generate.  --write-index only rewrites
# it in place after validating each skill's metadata; run the check afterwards.
# --description-bytes prints only the joined description byte count,
# the size bin/fm-startup-growth-check.sh watches.
#
# Front matter is read with a small parser for the subset the skills use: flat
# `key: value` pairs, one nested mapping, and `>`, `>-`, `|`, or `|-` block
# scalars.  Anything else fails rather than being guessed at.
set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
exec python3 - "$@" <<'PY'
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

SKILLS_DIR = ".agents/skills"
INVENTORY = "docs/documentation-audiences.json"
BUDGET_KEY = "skillDescriptionByteBudget"
INDEX_SKILL = "agent-skill-trigger-index"
INDEX_BEGIN = "<!-- BEGIN GENERATED SKILL INDEX: bin/fm-skill-check.sh --write-index -->"
INDEX_END = "<!-- END GENERATED SKILL INDEX -->"
NAME_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
TRIGGER_RE = re.compile(
    r"\b(?:when|whenever|before|after|on (?:a|an|any|each|every))\b", re.IGNORECASE
)
KEY_RE = re.compile(r"^([A-Za-z][A-Za-z0-9_-]*):(?:[ \t]+(.*))?$")
BUDGET_REMEDIATION = (
    "shorten descriptions to their load trigger and move detail into the skill body "
    "under the knowledge-placement tree in firstmate-coding-guidelines"
)


class CheckError(Exception):
    """One deterministic skill-check failure."""


def fail(message: str) -> None:
    raise CheckError(message)


class Skill:
    def __init__(self, name: str, path: Path, fields: dict, description_lines: list[str]):
        self.name = name
        self.path = path
        self.fields = fields
        self.description_lines = description_lines

    @property
    def description(self) -> str:
        return self.fields["description"]


def scalar(raw: str, where: str) -> object:
    value = raw.strip()
    if value in {"true", "false"}:
        return value == "true"
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        if value[0] == "'":
            return value[1:-1].replace("''", "'")
        try:
            return json.loads(value)
        except json.JSONDecodeError:
            fail(f"{where}: unsupported double-quoted scalar")
    if value[:1] in {"[", "{", "&", "*", "!", "|", ">"}:
        fail(f"{where}: unsupported front-matter value {value!r}")
    return value


def block_scalar(style: str, lines: list[str]) -> str:
    if style.startswith("|"):
        text = "\n".join(lines)
    else:
        parts: list[str] = []
        for line in lines:
            if not line:
                parts.append("\n")
            elif parts and not parts[-1].endswith("\n"):
                parts.append(" " + line)
            else:
                parts.append(line)
        text = "".join(parts)
    return text if style.endswith("-") else text + "\n"


def indent_of(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def parse_front_matter(path: Path, rel: str) -> tuple[dict, dict[str, list[str]]]:
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        fail(f"{rel}: unreadable: {exc}")
    if not lines or lines[0] != "---":
        fail(f"{rel}: must open with a '---' front-matter block")
    try:
        end = lines.index("---", 1)
    except ValueError:
        fail(f"{rel}: front-matter block is not closed with '---'")
    body = lines[1:end]
    fields: dict = {}
    raw_lines: dict[str, list[str]] = {}
    i = 0
    while i < len(body):
        line = body[i]
        where = f"{rel}:{i + 2}"
        if not line.strip() or line.lstrip().startswith("#"):
            i += 1
            continue
        if indent_of(line) != 0:
            fail(f"{where}: unexpected indented line")
        match = KEY_RE.match(line)
        if not match:
            fail(f"{where}: unsupported front-matter line")
        key, value = match.group(1), (match.group(2) or "").strip()
        if key in fields:
            fail(f"{where}: duplicate key {key!r}")
        i += 1
        children: list[str] = []
        while i < len(body) and (not body[i].strip() or indent_of(body[i]) > 0):
            children.append(body[i])
            i += 1
        while children and not children[-1].strip():
            children.pop()
        if value in {">", ">-", "|", "|-"}:
            if not children:
                fail(f"{where}: empty block scalar for {key!r}")
            depth = min(indent_of(c) for c in children if c.strip())
            block = [c[depth:] if c.strip() else "" for c in children]
            fields[key] = block_scalar(value, block)
            raw_lines[key] = block
        elif value:
            if children:
                fail(f"{where}: multi-line plain scalar for {key!r} is unsupported")
            fields[key] = scalar(value, where)
            raw_lines[key] = [str(fields[key])]
        else:
            mapping: dict = {}
            for offset, child in enumerate(children):
                if not child.strip():
                    continue
                child_where = f"{rel}:{i - len(children) + offset + 2}"
                child_match = KEY_RE.match(child.strip())
                if not child_match or not child_match.group(2):
                    fail(f"{child_where}: unsupported nested front-matter line")
                child_key = child_match.group(1)
                if child_key in mapping:
                    fail(f"{child_where}: duplicate key {child_key!r}")
                mapping[child_key] = scalar(child_match.group(2), child_where)
            fields[key] = mapping
    return fields, raw_lines


def load_skills(root: Path) -> list[Skill]:
    skills_dir = root / SKILLS_DIR
    if not skills_dir.is_dir():
        fail(f"skills directory is missing: {SKILLS_DIR}")
    skills: list[Skill] = []
    for entry in sorted(skills_dir.iterdir(), key=lambda p: p.name):
        rel = f"{SKILLS_DIR}/{entry.name}"
        skill_file = entry / "SKILL.md"
        if not skill_file.is_file():
            if entry.is_dir() and not entry.is_symlink():
                fail(f"{rel}: skill directory has no SKILL.md")
            continue
        fields, raw = parse_front_matter(skill_file, f"{rel}/SKILL.md")
        where = f"{rel}/SKILL.md"
        name = fields.get("name")
        if not isinstance(name, str) or not name:
            fail(f"{where}: missing name")
        if not NAME_RE.match(name):
            fail(f"{where}: name {name!r} must be lowercase words joined by hyphens")
        if name != entry.name:
            fail(f"{where}: name {name!r} does not match its directory {entry.name!r}")
        description = fields.get("description")
        if not isinstance(description, str) or not description.strip():
            fail(f"{where}: missing description")
        if not TRIGGER_RE.search(description):
            fail(
                f"{where}: description states no load trigger; phrase it as a condition "
                "such as 'Load before X' or 'Use when Y'"
            )
        if not isinstance(fields.get("user-invocable"), bool):
            fail(f"{where}: user-invocable must be true or false")
        metadata = fields.get("metadata")
        if not isinstance(metadata, dict) or metadata.get("internal") is not True:
            fail(f"{where}: metadata.internal must be true")
        skills.append(Skill(name, skill_file, fields, raw["description"]))
    if not skills:
        fail(f"no skills found under {SKILLS_DIR}")
    return skills


def description_bytes(skills: list[Skill]) -> int:
    return len("\n".join(s.description for s in skills).encode("utf-8"))


def estimated_tokens(size: int) -> int:
    # The same conservative ceil(UTF-8 bytes / 3) estimate the startup-memory
    # budget uses (docs/configuration.md "Startup memory budget").
    return -(-size // 3)


def check_budget(root: Path, size: int) -> int:
    path = root / INVENTORY
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"inventory is unreadable {INVENTORY}: {exc}")
    budget = data.get(BUDGET_KEY) if isinstance(data, dict) else None
    if not isinstance(budget, dict):
        fail(f"{INVENTORY} must declare {BUDGET_KEY} as an object")
    max_bytes = budget.get("maxBytes")
    if isinstance(max_bytes, bool) or not isinstance(max_bytes, int) or max_bytes <= 0:
        fail(f"{BUDGET_KEY}.maxBytes must be a positive integer")
    if size > max_bytes:
        fail(
            f"joined skill descriptions are {size} bytes (~{estimated_tokens(size)} estimated tokens), "
            f"over their always-loaded ceiling of {max_bytes} bytes "
            f"(~{estimated_tokens(max_bytes)} estimated tokens); {BUDGET_REMEDIATION}"
        )
    return max_bytes


def render_index(skills: list[Skill]) -> list[str]:
    out: list[str] = [""]
    groups = [
        ("Captain-invocable skills", [s for s in skills if s.fields["user-invocable"]]),
        ("Agent-only skills", [s for s in skills if not s.fields["user-invocable"]]),
    ]
    for heading, members in groups:
        if not members:
            continue
        if len(out) > 1:
            out.append("")
        out.append(f"## {heading}")
        out.append("")
        for skill in members:
            first, *rest = skill.description_lines
            out.append(f"- `{skill.name}` - {first}")
            out.extend(f"  {line}" if line else "" for line in rest)
    out.append("")
    return out


def index_parts(root: Path) -> tuple[Path, list[str], int, int]:
    path = root / SKILLS_DIR / INDEX_SKILL / "SKILL.md"
    rel = f"{SKILLS_DIR}/{INDEX_SKILL}/SKILL.md"
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        fail(f"trigger index is unreadable {rel}: {exc}")
    if lines.count(INDEX_BEGIN) != 1 or lines.count(INDEX_END) != 1:
        fail(f"{rel}: needs exactly one generated-index begin and end marker")
    begin, end = lines.index(INDEX_BEGIN), lines.index(INDEX_END)
    if end < begin:
        fail(f"{rel}: generated-index end marker precedes its begin marker")
    return path, lines, begin, end


def check_index(root: Path, skills: list[Skill]) -> None:
    _, lines, begin, end = index_parts(root)
    if lines[begin + 1:end] != render_index(skills):
        fail(
            f"{SKILLS_DIR}/{INDEX_SKILL}/SKILL.md: generated skill index is stale; "
            "run bin/fm-skill-check.sh --write-index"
        )


def write_index(root: Path, skills: list[Skill]) -> None:
    path, lines, begin, end = index_parts(root)
    updated = lines[: begin + 1] + render_index(skills) + lines[end:]
    path.write_text("\n".join(updated) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Validate skill metadata, the joined-description byte ceiling, and the generated trigger index."
    )
    parser.add_argument("--root", type=Path, default=Path.cwd())
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--write-index", action="store_true")
    mode.add_argument("--description-bytes", action="store_true")
    args = parser.parse_args()
    root = args.root.resolve()
    try:
        skills = load_skills(root)
        size = description_bytes(skills)
        if args.description_bytes:
            print(size)
            return 0
        if args.write_index:
            write_index(root, skills)
            print(f"fm-skill-check: wrote index skills={len(skills)}")
            return 0
        max_bytes = check_budget(root, size)
        check_index(root, skills)
    except CheckError as exc:
        print(f"fm-skill-check: {exc}", file=sys.stderr)
        return 1
    print(
        f"fm-skill-check: ok skills={len(skills)} description_bytes={size} "
        f"description_ceiling={max_bytes}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
