#!/usr/bin/env bash
# Behavioral coverage for the house style check: one sentence per line and no
# em dash in Markdown, and no implementation source-byte reads in tests.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/bin/fm-style-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-style-check)
EM_DASH=$(printf '\342\200\224')

run_expect_failure() {  # <expected> <command...>
  local expected=$1 out rc=0
  shift
  out=$("$@" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "expected failure containing '$expected', got success: $out"
  assert_contains "$out" "$expected" "failure did not explain '$expected'"
}

make_repo() {  # <name>
  local repo="$TMP_ROOT/$1"
  mkdir -p "$repo/tests" "$repo/bin"
  git -C "$repo" init -q || fail "fixture repository could not be initialized"
  printf '%s\n' "$repo"
}

test_repository_passes() {
  local out
  out=$("$CHECK") || fail "repository style check failed: $out"
  assert_contains "$out" "fm-style-check: ok markdown=" "style check did not report its file counts"
  pass "every repository Markdown file and test follows the checked house style"
}

test_markdown_lines_that_open_with_a_label_pass() {
  local repo out
  repo=$(make_repo markdown-pass)
  cat > "$repo/doc.md" <<EOF
---
description: Front matter. Is not prose.
---

# 1. A heading. Is a label

One sentence, e.g. with an abbreviation, i.e. still one.
A code span \`ends here. Then\` stays one sentence, as does a [link](a.md#x.Y).
A plain dash - not an em dash in prose, and \`a ${EM_DASH} span\` is code.

- A list item.
  Its second sentence sits on its own line.
1. A numbered item.
   c. A lettered step.
- R1. An ID label opens the line.
- **Bold label.** Then the sentence.
: A definition line.
> A quoted line.
{claude,cursor} 3. A per-harness line.

| Table. | Cells. |
|---|---|
| One. Two. | Three. |

<!-- An HTML comment. Spanning
lines. Is skipped. -->

\`\`\`
Fenced code. Is not prose ${EM_DASH} at all.
\`\`\`

<!-- BEGIN GENERATED INDEX -->
- Generated. Lines are skipped.
<!-- END GENERATED INDEX -->
EOF
  out=$("$CHECK" --root "$repo" 2>&1) || fail "label-opened and non-prose lines were rejected: $out"
  assert_contains "$out" "markdown=1" "the fixture Markdown file was not checked"
  pass "list, definition, quote, harness-tag, ID, and bold labels open a line, and non-prose lines are skipped"
}

test_markdown_violations_fail_naming_the_line() {
  local repo
  repo=$(make_repo markdown-fail)
  printf '%s\n' 'First line.' 'One sentence. Another sentence.' > "$repo/doc.md"
  run_expect_failure "doc.md:2: more than one sentence on one line" "$CHECK" --root "$repo"

  printf '%s\n' '- A list item. Then another.' > "$repo/doc.md"
  run_expect_failure "doc.md:1: more than one sentence on one line" "$CHECK" --root "$repo"

  printf '%s\n' 'Is it done? Yes.' > "$repo/doc.md"
  run_expect_failure "doc.md:1: more than one sentence on one line" "$CHECK" --root "$repo"

  printf 'A clause %s then more.\n' "$EM_DASH" > "$repo/doc.md"
  run_expect_failure "doc.md:1: em dash; use a plain dash" "$CHECK" --root "$repo"

  printf '# Heading %s with a dash\n' "$EM_DASH" > "$repo/doc.md"
  run_expect_failure "doc.md:1: em dash; use a plain dash" "$CHECK" --root "$repo"
  pass "a multi-sentence prose line and an em dash outside code fail naming the file and line"
}

test_source_byte_reads_fail() {
  local repo case
  repo=$(make_repo tests-fail)
  while IFS= read -r case; do
    printf '%s\n' "$case" > "$repo/tests/fm-subject.test.sh"
    run_expect_failure "tests/fm-subject.test.sh: reads implementation source bytes from bin/" \
      "$CHECK" --root "$repo"
  done <<'CASES'
grep -q needle "$ROOT/bin/fm-subject.sh" || fail "missing"
sed -n 1p bin/fm-subject.sh
body=$(cat "$ROOT/bin/fm-subject.sh")
body=$(<"$ROOT/bin/fm-subject.sh")
awk "/x/" "$ROOT/bin/fm-subject.sh" | wc -l
CASES

  cat > "$repo/tests/fm-subject.test.sh" <<'EOF'
SRC="$ROOT/bin/fm-subject.sh"
grep -c needle "$SRC"
EOF
  # shellcheck disable=SC2016 # the expected message quotes a literal variable reference.
  run_expect_failure 'behavior instead: grep -c needle "$SRC"' "$CHECK" --root "$repo"
  pass "grep, sed, cat, input redirects, and variables naming a bin/ file are rejected as source reads"
}

test_behavior_assertions_pass() {
  local repo out
  repo=$(make_repo tests-pass)
  cat > "$repo/tests/fm-subject.test.sh" <<'EOF'
# grep -q needle "$ROOT/bin/fm-subject.sh" in a comment is not code.
out=$("$ROOT/bin/fm-subject.sh" --help | grep -c usage)
"$ROOT/bin/fm-subject.sh" list | sed -n 1p
grep -F 'run bin/fm-subject.sh first' "$out" >/dev/null
SUBJECT="$ROOT/bin/fm-subject.sh"
"$SUBJECT" run
. "$ROOT/bin/fm-subject-lib.sh"
cat > "$TMP/fixture.sh" <<FIXTURE
grep -q needle bin/fm-subject.sh
FIXTURE
EOF
  out=$("$CHECK" --root "$repo" 2>&1) || fail "behavior assertions were rejected: $out"
  pass "running a bin/ script, sourcing it, grepping its output, comments, and heredoc fixtures are not source reads"
}

test_allowlist_only_shrinks() {
  # shellcheck disable=SC2016 # the fixture line is literal test source.
  local repo out line='grep -q needle "$ROOT/bin/fm-subject.sh"'
  repo=$(make_repo allowlist)
  printf '%s\n' "$line" > "$repo/tests/fm-subject.test.sh"
  printf '# header\ntests/fm-subject.test.sh\t%s\n' "$line" > "$repo/tests/source-byte-allowlist.tsv"
  out=$("$CHECK" --root "$repo" 2>&1) || fail "an allowlisted source read was rejected: $out"
  assert_contains "$out" "allowlisted_source_reads=1" "the allowlist entry was not counted"

  printf '%s\n' 'true' > "$repo/tests/fm-subject.test.sh"
  run_expect_failure "entry no longer matches a flagged line; remove it" "$CHECK" --root "$repo"
  pass "an allowlisted read passes and a stale allowlist entry fails"
}

fm_test_run \
  test_repository_passes \
  test_markdown_lines_that_open_with_a_label_pass \
  test_markdown_violations_fail_naming_the_line \
  test_source_byte_reads_fail \
  test_behavior_assertions_pass \
  test_allowlist_only_shrinks
