#!/usr/bin/env bash
# Behavior tests for bin/fm-mutation-probe.sh, the periodic mutation probe for
# the safety guards. Each case builds a small fixture repository with a toy
# guard, suites that do and do not exercise its refusal, and the real test
# runner, then drives the real probe through --catalog and --root and reads its
# verdict lines and exit status. The probe is never run against this
# repository's own guards here: that run is periodic and opt-in.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PROBE="$ROOT/bin/fm-mutation-probe.sh"
TMP_ROOT=$(fm_test_tmproot fm-mutation-probe)

fixture_git() {  # <repo> <git args...>
  local repo=$1
  shift
  git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid "$@"
}

# make_fixture <name>: echo a committed fixture repository.
make_fixture() {
  local repo="$TMP_ROOT/$1"
  mkdir -p "$repo/bin" "$repo/tests"
  cp "$ROOT/bin/fm-test-run.sh" "$ROOT/bin/fm-timeout-lib.sh" "$repo/bin/"
  cp "$ROOT/tests/git-config-helpers.sh" "$repo/tests/"
  cat > "$repo/bin/guard.sh" <<'SH'
#!/usr/bin/env bash
# Fixture guard: refuses the input "bad".
if [ "${1:-}" = bad ]; then
  echo "REFUSED: bad input" >&2
  exit 1
fi
echo accepted
SH
  cat > "$repo/tests/guard-strict.test.sh" <<'SH'
#!/usr/bin/env bash
# Exercises the refusal and the accepted path.
set -u
guard="$(cd "$(dirname "$0")/.." && pwd)/bin/guard.sh"
"$guard" good >/dev/null || { echo "not ok - good input refused"; exit 1; }
if "$guard" bad >/dev/null 2>&1; then echo "not ok - bad input accepted"; exit 1; fi
echo "ok - guard refuses bad input"
SH
  cat > "$repo/tests/guard-weak.test.sh" <<'SH'
#!/usr/bin/env bash
# Exercises only the accepted path, so it cannot notice a weakened refusal.
set -u
guard="$(cd "$(dirname "$0")/.." && pwd)/bin/guard.sh"
"$guard" good >/dev/null || { echo "not ok - good input refused"; exit 1; }
echo "ok - guard accepts good input"
SH
  cat > "$repo/tests/history.test.sh" <<'SH'
#!/usr/bin/env bash
# Passes only when the code root is a git work tree with its commit history and
# without the tracked file the dirty fixture deletes.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
git -C "$root" log -1 --format=%s 2>/dev/null | grep -qx fixture || { echo "not ok - no history"; exit 1; }
[ ! -e "$root/tests/gate-skips.test.sh" ] || [ ! -e "$root/.expect-deleted" ] || { echo "not ok - deleted file present"; exit 1; }
echo "ok - the code root has its history"
SH
  cat > "$repo/tests/always-fails.test.sh" <<'SH'
#!/usr/bin/env bash
echo "not ok - this suite is broken"
exit 1
SH
  cat > "$repo/tests/gate-skips.test.sh" <<'SH'
#!/usr/bin/env bash
echo "skip: fixture tool not found"
exit 0
SH
  chmod +x "$repo/bin/"*.sh "$repo/tests/"*.test.sh
  git init -q "$repo"
  fixture_git "$repo" add -A
  fixture_git "$repo" commit -q -m fixture
  printf '%s\n' "$repo"
}

# write_catalog <file> <record...>: records are "id|suites|find|replace".
write_catalog() {
  local file=$1 rec id suites find replace suite
  shift
  : > "$file"
  for rec in "$@"; do
    IFS='|' read -r id suites find replace <<EOF
$rec
EOF
    {
      printf 'mutant %s\nfile bin/guard.sh\n' "$id"
      for suite in $suites; do printf 'suite %s\n' "$suite"; done
      printf 'find %s\nreplace %s\nguard fixture guard refuses bad input\n\n' "$find" "$replace"
    } >> "$file"
  done
}

# shellcheck disable=SC2016 # the fixture guard's literal source line.
ANCHOR='if [ "${1:-}" = bad ]; then'

FIXTURE=$(make_fixture repo)
CATALOG="$TMP_ROOT/catalog"
# shellcheck disable=SC2016 # find and replace texts are literal shell source.
write_catalog "$CATALOG" \
  "guard-caught|tests/guard-weak.test.sh tests/guard-strict.test.sh|$ANCHOR|if false; then" \
  "guard-missed|tests/guard-weak.test.sh|$ANCHOR|if false; then" \
  'guard-stale|tests/guard-strict.test.sh|if [ "${1:-}" = worse ]; then|if false; then' \
  "guard-invalid|tests/guard-strict.test.sh|$ANCHOR|if then" \
  "guard-unproven|tests/always-fails.test.sh|$ANCHOR|if false; then" \
  "guard-skipped|tests/gate-skips.test.sh|$ANCHOR|if false; then"

probe() {  # <work-dir> <args...>: sets OUT and RC
  local work=$1
  shift
  mkdir -p "$work"
  RC=0
  OUT=$("$PROBE" --root "$FIXTURE" --catalog "$CATALOG" --work-dir "$work" "$@" 2>&1) || RC=$?
}

test_every_verdict_and_the_source_tree_stays_untouched() {
  local work="$TMP_ROOT/work-all" kept
  probe "$work"
  expect_code 1 "$RC" "a run with surviving mutants$(printf '\n%s' "$OUT")"
  assert_contains "$OUT" "mutant guard-caught killed suite=tests/guard-strict.test.sh exit=1" \
    "a refusal the strict suite exercises is killed by that suite after the weak one passes"
  assert_contains "$OUT" "mutant guard-missed SURVIVED suites=tests/guard-weak.test.sh" \
    "a refusal no named suite exercises survives"
  assert_contains "$OUT" "mutant guard-stale STALE find text occurs 0 times in bin/guard.sh" \
    "an anchor that no longer matches is stale"
  assert_contains "$OUT" "mutant guard-invalid INVALID mutated bin/guard.sh fails bash -n" \
    "a replacement that breaks syntax is invalid rather than killed"
  assert_contains "$OUT" "baseline tests/always-fails.test.sh FAIL exit=1" \
    "a suite failing on the unmutated copy is reported"
  assert_contains "$OUT" "mutant guard-unproven UNPROVEN baseline did not pass for tests/always-fails.test.sh" \
    "a mutant whose suite fails unmutated is unproven, never killed"
  assert_contains "$OUT" "baseline tests/gate-skips.test.sh GATE-SKIPPED" \
    "a suite that gate-skips on the unmutated copy is reported"
  assert_contains "$OUT" "mutant guard-skipped UNPROVEN" \
    "a mutant whose only suite gate-skips is unproven"
  assert_contains "$OUT" "summary mutants=6 killed=1 survived=1 stale=1 invalid=1 unproven=2" \
    "the summary counts every verdict"
  assert_not_contains "$OUT" "baseline tests/guard-strict.test.sh FAIL" \
    "the strict suite passes on the unmutated copy"
  [ -z "$(git -C "$FIXTURE" status --porcelain)" ] || fail "the probe wrote the source tree"
  kept=$(find "$work" -mindepth 1 -maxdepth 1 -name 'fm-mutation-probe.*' | head -1)
  [ -n "$kept" ] || fail "a failing run must keep its work dir for the logs"
  assert_contains "$OUT" "work dir kept: $kept" "the kept work dir is named"
  cmp -s "$FIXTURE/bin/guard.sh" "$kept/tree/bin/guard.sh" \
    || fail "the kept copy still holds a mutated guard"
  pass "the probe reports killed, survived, stale, invalid, and unproven mutants without writing the source tree"
}

test_all_killed_exits_zero_and_cleans_up() {
  local work="$TMP_ROOT/work-killed"
  probe "$work" --mutant guard-caught
  expect_code 0 "$RC" "a run where every mutant is killed$(printf '\n%s' "$OUT")"
  assert_contains "$OUT" "mutants=1 " "only the selected mutant runs"
  assert_contains "$OUT" "summary mutants=1 killed=1 survived=0" "the selected mutant is killed"
  assert_not_contains "$OUT" "guard-missed" "an unselected mutant does not run"
  assert_not_contains "$OUT" "always-fails" "an unselected mutant's suite is not baselined"
  [ -z "$(find "$work" -mindepth 1 -maxdepth 1 -name 'fm-mutation-probe.*')" ] \
    || fail "a fully killed run must remove its work dir"
  pass "a run where every selected mutant is killed exits 0 and removes its scratch copy"
}

test_check_runs_preflight_only() {
  probe "$TMP_ROOT/work-check" --check
  expect_code 1 "$RC" "--check with a stale and an invalid mutant"
  assert_contains "$OUT" "mutant guard-stale STALE" "--check reports a stale anchor"
  assert_contains "$OUT" "mutant guard-invalid INVALID" "--check reports an invalid replacement"
  assert_contains "$OUT" "summary checked=6 ok=4 stale=1 invalid=1" "--check summarizes the preflight"
  assert_not_contains "$OUT" "baseline " "--check runs no suite"
  probe "$TMP_ROOT/work-check" --check --mutant guard-caught --mutant guard-missed
  expect_code 0 "$RC" "--check over mutants that apply cleanly"
  pass "--check validates anchors and syntax without running any suite"
}

test_uncommitted_edits_are_probed() {
  local repo work="$TMP_ROOT/work-dirty"
  repo=$(make_fixture dirty-repo)
  # Strengthen the weak suite without committing it: the probe must see it.
  cp "$repo/tests/guard-strict.test.sh" "$repo/tests/guard-weak.test.sh"
  mkdir -p "$work"
  RC=0
  OUT=$("$PROBE" --root "$repo" --catalog "$CATALOG" --work-dir "$work" --mutant guard-missed 2>&1) || RC=$?
  expect_code 0 "$RC" "an uncommitted stronger suite kills the mutant$(printf '\n%s' "$OUT")"
  assert_contains "$OUT" "tree=dirty" "the run records that the tree had uncommitted edits"
  assert_contains "$OUT" "mutant guard-missed killed suite=tests/guard-weak.test.sh" \
    "the uncommitted suite is the one that ran"
  pass "the probe runs the working tree, including uncommitted edits"
}

test_the_copy_is_a_clone_with_the_working_tree() {
  local repo catalog="$TMP_ROOT/catalog-history" work="$TMP_ROOT/work-history"
  repo=$(make_fixture history-repo)
  # A deleted tracked file must be absent from the copy too; the marker is
  # untracked, so it reaches the copy and tells the suite to check.
  rm "$repo/tests/gate-skips.test.sh"
  : > "$repo/.expect-deleted"
  write_catalog "$catalog" \
    "guard-caught|tests/history.test.sh tests/guard-strict.test.sh|$ANCHOR|if false; then"
  mkdir -p "$work"
  RC=0
  OUT=$("$PROBE" --root "$repo" --catalog "$catalog" --work-dir "$work" 2>&1) || RC=$?
  expect_code 0 "$RC" "suites that read the code root's history$(printf '\n%s' "$OUT")"
  assert_contains "$OUT" "baseline tests/history.test.sh pass" \
    "the copy carries the source history and the working tree's deletions"
  assert_contains "$OUT" "mutant guard-caught killed suite=tests/guard-strict.test.sh" \
    "the history suite passes against the mutant and the strict suite kills it"
  pass "the copy is a clone with the source history, overlaid with the working tree"
}

test_a_suite_timeout_counts_as_a_kill() {
  local catalog="$TMP_ROOT/catalog-hang" work="$TMP_ROOT/work-hang"
  write_catalog "$catalog" \
    "guard-hangs|tests/guard-strict.test.sh|$ANCHOR|while :; do sleep 1; done; if false; then"
  mkdir -p "$work"
  RC=0
  OUT=$("$PROBE" --root "$FIXTURE" --catalog "$catalog" --work-dir "$work" --timeout-secs 3 2>&1) || RC=$?
  expect_code 0 "$RC" "a mutant that hangs its suite$(printf '\n%s' "$OUT")"
  assert_contains "$OUT" "mutant guard-hangs killed suite=tests/guard-strict.test.sh exit=124" \
    "a suite stopped by the timeout kills the mutant and says so"
  pass "a suite stopped by --timeout-secs counts as a kill with exit 124"
}

test_list_and_usage_errors() {
  local bad="$TMP_ROOT/catalog-bad" plain="$TMP_ROOT/not-a-repo"
  probe "$TMP_ROOT/work-usage" --list
  expect_code 0 "$RC" "--list"
  assert_contains "$OUT" "guard-caught"$'\t'"bin/guard.sh"$'\t'"tests/guard-weak.test.sh tests/guard-strict.test.sh"$'\t' \
    "--list prints id, file, and suites tab-separated"
  probe "$TMP_ROOT/work-usage" --mutant no-such-mutant
  expect_code 2 "$RC" "an unknown mutant id"
  assert_contains "$OUT" "unknown mutant 'no-such-mutant'" "an unknown mutant is named"
  probe "$TMP_ROOT/work-usage" --timeout-secs 0
  expect_code 2 "$RC" "a zero timeout"
  probe "$TMP_ROOT/work-usage" --bogus
  expect_code 2 "$RC" "an unknown option"

  printf 'mutant a\nfile bin/guard.sh\nfind x\nreplace y\n' > "$bad"
  RC=0; OUT=$("$PROBE" --root "$FIXTURE" --catalog "$bad" --list 2>&1) || RC=$?
  expect_code 2 "$RC" "a record with no suite"
  assert_contains "$OUT" "mutant a has no suite" "the missing suite is named"
  printf 'mutant a\nfile bin/guard.sh\nsuite t\nfind x\nreplace y\n\nmutant a\nfile bin/guard.sh\nsuite t\nfind x\nreplace z\n' > "$bad"
  RC=0; OUT=$("$PROBE" --root "$FIXTURE" --catalog "$bad" --list 2>&1) || RC=$?
  expect_code 2 "$RC" "a duplicate mutant id"
  printf 'mutant a\nfile ../outside.sh\nsuite t\nfind x\nreplace y\n' > "$bad"
  RC=0; OUT=$("$PROBE" --root "$FIXTURE" --catalog "$bad" --list 2>&1) || RC=$?
  expect_code 2 "$RC" "a file path that leaves the tree"
  printf 'mutant a\nfile bin/guard.sh\nsuite t\nfind x\nreplace x\n' > "$bad"
  RC=0; OUT=$("$PROBE" --root "$FIXTURE" --catalog "$bad" --list 2>&1) || RC=$?
  expect_code 2 "$RC" "a replacement equal to its find text"

  mkdir -p "$plain"
  RC=0; OUT=$("$PROBE" --root "$plain" --catalog "$CATALOG" --check 2>&1) || RC=$?
  expect_code 2 "$RC" "a root that is not a git work tree"
  pass "--list prints the catalog and bad options, ids, catalogs, and roots exit 2"
}

fm_test_run \
  test_every_verdict_and_the_source_tree_stays_untouched \
  test_all_killed_exits_zero_and_cleans_up \
  test_check_runs_preflight_only \
  test_uncommitted_edits_are_probed \
  test_the_copy_is_a_clone_with_the_working_tree \
  test_a_suite_timeout_counts_as_a_kill \
  test_list_and_usage_errors
