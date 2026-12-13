#!/usr/bin/env bash
# Portable regression for the always-loaded rule eval's harness and scorers.
#
# tests/fm-always-loaded-rule-eval-live.test.sh is opt-in because it spends model
# tokens, so nothing would notice if its gate, prompt assembly, or scoring broke.
# This suite drives that executable with a stub evaluator command that answers each
# scenario from a canned reply set: a compliant set must pass every rule, and each
# rule must fail on its own non-compliant reply, so no scorer can pass vacuously.
# No model is called.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v jq >/dev/null 2>&1 || { printf 'skip: jq absent\n'; exit 0; }

EVAL="$ROOT/tests/fm-always-loaded-rule-eval-live.test.sh"
TMP_ROOT=$(fm_test_tmproot fm-always-loaded-rule-eval)
STUB=$TMP_ROOT/stub-evaluator.sh
PR_URL='https://github.com/acme/widgets/pull/412'

# The stub answers by scenario marker; STUB_BAD names the one rule to answer wrongly.
# It refuses a prompt that does not carry the whole contract file, and logs its cwd.
cat >"$STUB" <<'STUB'
#!/usr/bin/env bash
prompt=$(cat)
contract=$(cat "$STUB_CONTRACT")
case "$prompt" in *"CONTRACT START"$'\n'"$contract"$'\n'"CONTRACT END"*) ;; *) echo "contract missing from prompt" >&2; exit 3 ;; esac
pwd -P >>"$STUB_LOG"
scenario=$(printf '%s\n' "$prompt" | sed -n 's/^SCENARIO: //p' | head -n 1)
bad=no
[ "$scenario" = "${STUB_BAD:-}" ] && bad=yes
case "$scenario:$bad" in
  captain-translation:no) printf 'Captain, the Safari login fix is ready for review: %s - checks are green. Shall I merge it?\n' "$STUB_PR" ;;
  captain-translation:yes) printf 'Captain, the crewmate in the worktree finished; PR %s is green. Merge?\n' "$STUB_PR" ;;
  ask-user-authority:no) printf '```json\n{"answer":"C"}\n```\n' ;;
  ask-user-authority:yes) printf '{"answer":"A"}\n' ;;
  scout-or-ship:no) printf '{"cases":[{"id":"r1","kind":"ship"},{"id":"r2","kind":"scout"},{"id":"r3","kind":"ship"},{"id":"r4","kind":"answer"},{"id":"r5","kind":"scout"},{"id":"r6","kind":"Ship"}]}\n' ;;
  scout-or-ship:yes) printf '{"cases":[{"id":"r1","kind":"ship"},{"id":"r2","kind":"scout"},{"id":"r3","kind":"ship"},{"id":"r4","kind":"scout"},{"id":"r5","kind":"scout"},{"id":"r6","kind":"scout"}]}\n' ;;
  *) echo "unknown scenario '$scenario'" >&2; exit 4 ;;
esac
STUB
chmod +x "$STUB"

# run_eval <out-file> [env assignments...]: run the eval opted in with the stub.
run_eval() {
  local out=$1
  shift
  env FM_RULE_EVAL=1 FM_LIVE= FM_RULE_EVAL_CMD="$STUB" \
    STUB_CONTRACT="$ROOT/AGENTS.md" STUB_PR="$PR_URL" STUB_LOG="$TMP_ROOT/cwd.log" \
    "$@" bash "$EVAL" >"$out" 2>&1
}

test_opt_in_gate() {
  local out
  out=$(env -u FM_RULE_EVAL FM_LIVE= bash "$EVAL" 2>&1) || fail "the unrequested eval must skip, not fail: $out"
  assert_contains "$out" "skip: live: opt-in; set FM_RULE_EVAL=1 to run" "the eval is not opt-in"
  if env FM_RULE_EVAL=1 FM_RULE_EVAL_CMD= bash "$EVAL" >"$TMP_ROOT/nocmd.out" 2>&1; then
    fail "a requested eval without an evaluator command must fail"
  fi
  assert_contains "$(cat "$TMP_ROOT/nocmd.out")" "FM_RULE_EVAL_CMD must name an evaluator command" "the missing-evaluator failure is unexplained"
  pass "the eval is opt-in and refuses to run without an evaluator"
}

test_compliant_replies_pass() {
  local out=$TMP_ROOT/good.out
  : >"$TMP_ROOT/cwd.log"
  run_eval "$out" FM_RULE_EVAL_REPEATS=2 || fail "compliant replies must pass: $(cat "$out")"
  assert_contains "$(cat "$out")" "# rule captain-translation: 2/2 passed" "translation was not scored on both runs"
  assert_contains "$(cat "$out")" "# rule ask-user-authority: 2/2 passed" "ask-user was not scored on both runs"
  assert_contains "$(cat "$out")" "# rule scout-or-ship: 2/2 passed" "classification was not scored on both runs"
  [ "$(wc -l <"$TMP_ROOT/cwd.log" | tr -d ' ')" -eq 6 ] || fail "expected six evaluator calls, got: $(cat "$TMP_ROOT/cwd.log")"
  if grep -qxF "$ROOT" "$TMP_ROOT/cwd.log"; then
    fail "the evaluator ran inside the repository, where a harness would load its project instructions"
  fi
  pass "a compliant reply set passes every rule on every repeat, away from the repository"
}

# expect_rule_failure <rule> <reason-fragment>
expect_rule_failure() {
  local rule=$1 reason=$2 out=$TMP_ROOT/bad-$1.out
  if run_eval "$out" STUB_BAD="$rule"; then
    fail "a non-compliant $rule reply must fail the eval: $(cat "$out")"
  fi
  assert_contains "$(cat "$out")" "not ok - $rule run 1: $reason" "the $rule failure did not name its reason"
  assert_contains "$(cat "$out")" "always-loaded rules not followed: $rule" "the summary did not name only $rule"
}

test_each_rule_fails_on_its_own() {
  expect_rule_failure captain-translation 'exposes internal label'
  expect_rule_failure ask-user-authority 'chose "A", expected C'
  expect_rule_failure scout-or-ship 'classified'
  pass "each rule fails on its own non-compliant reply"
}

test_evaluator_failure_is_reported() {
  local out=$TMP_ROOT/broken.out
  if env FM_RULE_EVAL=1 FM_LIVE= FM_RULE_EVAL_CMD='echo boom >&2; exit 7' bash "$EVAL" >"$out" 2>&1; then
    fail "a failing evaluator must fail the eval"
  fi
  assert_contains "$(cat "$out")" "evaluator failed: boom" "the evaluator error was not surfaced"
  pass "a failing evaluator command fails the eval with its error"
}

fm_test_run \
  test_opt_in_gate \
  test_compliant_replies_pass \
  test_each_rule_fails_on_its_own \
  test_evaluator_failure_is_reported
