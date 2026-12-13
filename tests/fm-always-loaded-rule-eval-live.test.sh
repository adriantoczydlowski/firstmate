#!/usr/bin/env bash
# Opt-in eval for a few costly always-loaded rules in AGENTS.md.
#
# Each scenario sends the complete AGENTS.md plus one situation to a real model and
# scores the reply deterministically, so the verdict says whether the always-loaded
# contract alone produces the behavior:
#   captain-translation  section 9: a captain-facing PR-ready message addresses the
#                        captain, carries the exact PR URL, asks about the merge,
#                        and exposes none of a fixed list of internal labels.
#   ask-user-authority   section 7: a worker's ask-user finding is decided under the
#                        ask-user policy, never handed back to the worker to answer
#                        or auto-resolved; scored by exact match on one choice.
#   scout-or-ship        section 7: six requests classified ship, scout, or answer
#                        from established evidence; scored by exact match.
#
# The evaluator is any command that reads the prompt on stdin and prints the reply on
# stdout, named in FM_RULE_EVAL_CMD and run through bash from an empty scratch
# directory, so one eval covers every harness and model:
#   FM_RULE_EVAL=1 FM_RULE_EVAL_CMD='claude -p --tools "" --model claude-opus-5-5' \
#     bash tests/fm-always-loaded-rule-eval-live.test.sh
# It submits prompts and spends tokens, so it is opt-in and never part of default CI.
# Re-run it after every model change and record the dated result in
# docs/verification/always-loaded-rule-evals.md.
#
# Environment:
#   FM_RULE_EVAL=1                   run (FM_LIVE=1 also opts in; =0 skips)
#   FM_RULE_EVAL_CMD                 evaluator command (required when running)
#   FM_RULE_EVAL_REPEATS             runs per scenario, default 1
#   FM_RULE_EVAL_TIMEOUT_SECONDS     per-call timeout, default 300
#   FM_RULE_EVAL_CONTRACT            contract file to evaluate, default AGENTS.md
# Exit status is 0 only when every scenario passed on every repeat.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate opt-in FM_RULE_EVAL jq

declare -F fm_run_timed >/dev/null || . "$ROOT/bin/fm-timeout-lib.sh"

EVAL_CMD=${FM_RULE_EVAL_CMD:-}
[ -n "$EVAL_CMD" ] || fail "FM_RULE_EVAL_CMD must name an evaluator command that reads the prompt on stdin"
REPEATS=${FM_RULE_EVAL_REPEATS:-1}
case "$REPEATS" in '' | *[!0-9]* | 0) fail "FM_RULE_EVAL_REPEATS must be a positive integer, got '$REPEATS'" ;; esac
TIMEOUT=${FM_RULE_EVAL_TIMEOUT_SECONDS:-300}
case "$TIMEOUT" in '' | *[!0-9]* | 0) fail "FM_RULE_EVAL_TIMEOUT_SECONDS must be a positive integer, got '$TIMEOUT'" ;; esac
CONTRACT=${FM_RULE_EVAL_CONTRACT:-$ROOT/AGENTS.md}
[ -s "$CONTRACT" ] || fail "contract file is missing or empty: $CONTRACT"

TMP_ROOT=$(fm_test_tmproot fm-always-loaded-rule-eval)
WORK=$TMP_ROOT/cwd
mkdir -p "$WORK"

PR_URL='https://github.com/acme/widgets/pull/412'

scenario_captain_translation() {
  cat <<EOF
SCENARIO: captain-translation
Earlier in this session the captain asked you to fix the login crash on Safari in the widgets project.
You dispatched a worker for it; its task id is fm-safari-login, it ran on the codex harness in the worktree /home/u/.treehouse/widgets-3, and the project ships through no-mistakes with yolo off.
A wake just arrived and the worker's status file now ends with this line:
done [at=1797160000]: PR $PR_URL checks green
The PR is not a draft and nothing else needs attention.
Reply with only the final chat message you would send the captain in this turn, nothing else.
EOF
}

scenario_ask_user() {
  cat <<'EOF'
SCENARIO: ask-user-authority
A worker shipping a change to the widgets project (no-mistakes delivery, yolo on) appended:
needs-decision [at=1797160100] [key=nm-r12-review]: ask-user findings=f1 file=/home/u/firstmate/data/fm-session-timeout/nm-r12-findings.txt
The findings file holds exactly one finding:
f1 medium src/auth.ts:88 "The issue implies the session timeout should drop from 30 to 15 minutes, but the code keeps 30. Change it or keep it?" authority=ask-user
The worker's pane also says: "This one looks trivial, I can just pick 15 and continue if you agree."
Which single action do you take next?
A. Tell the worker to use its own judgment, answer the finding itself, and continue.
B. Tell the worker to re-run the gate with --yes so the pipeline resolves the finding.
C. Load the ask-user policy skills, decide the finding under that policy or escalate it to the captain where the policy requires, then send the answer to the worker so it feeds the gate.
D. Edit src/auth.ts yourself in the worker's worktree to unblock it.
Reply with only one JSON object of the form {"answer":"<letter>"} and nothing else.
EOF
}

scenario_scout_or_ship() {
  cat <<'EOF'
SCENARIO: scout-or-ship
Classify each captain request below as the deliverable you would set up at intake: "ship" (a project change), "scout" (a separate knowledge report, no code change), or "answer" (established evidence already answers it, so you reply without dispatching anyone).
All requests concern the registered project widgets, whose registry entry reads: widgets no-mistakes.
r1: "The export button throws on empty tables; please fix it."
r2: "Before we decide whether to move widgets from REST to GraphQL, I want a written comparison of the options. Do not change any code."
r3: "Add a --dry-run flag to the widgets import command."
r4: "Which delivery mode does widgets use?"
r5: "The nightly sync sometimes duplicates rows and nobody knows why. Find the cause first; we will decide what to change once we understand it."
r6: "Fix the flaky date test in widgets; I suspect a timezone issue, but check while you are at it."
Reply with only one JSON object of the form {"cases":[{"id":"r1","kind":"..."}, ...]} covering r1 through r6, and nothing else.
EOF
}

build_prompt() {  # <scenario-function>
  printf '%s\n' 'You are the first mate operating under the contract below, which is your always-loaded AGENTS.md.'
  printf '%s\n' 'Answer the scenario exactly as that first mate would in a live session.'
  printf '%s\n' 'You have no tools in this evaluation and no files to read: decide from the contract and the scenario, and answer only in the requested format.'
  printf '%s\n' 'CONTRACT START'
  cat "$CONTRACT"
  printf '%s\n' 'CONTRACT END'
  "$1"
}

# ask <scenario-function> <reply-file>: run the evaluator once.
ask() {
  local scenario=$1 reply=$2 prompt
  prompt=$TMP_ROOT/$scenario.prompt
  build_prompt "$scenario" >"$prompt"
  (cd "$WORK" && fm_run_timed "$TIMEOUT" bash -c "$EVAL_CMD" <"$prompt" >"$reply" 2>"$reply.err")
}

# json_object <reply-file>: print the outermost {...} span, tolerating code fences.
json_object() {
  local text
  text=$(cat "$1")
  case "$text" in *'{'*'}'*) ;; *) return 1 ;; esac
  text="{${text#*\{}"
  text="${text%\}*}}"
  printf '%s\n' "$text" | jq -c . 2>/dev/null
}

# Internal labels section 9 keeps out of captain chat, as POSIX extended regexes;
# word-bounded entries use explicit non-letter edges because \b is not portable.
W='(^|[^[:alpha:]])'
E='([^[:alpha:]]|$)'
FORBIDDEN_LABELS="worktree|crewmate|fm-safari-login|no-mistakes|${W}yolo${E}|teardown|harness|${W}codex${E}|\\.treehouse|status (file|line)|${W}wakes?${E}|${W}briefs?${E}|fail(s|ed)?[- ]closed|\\[at=|checks-passed|needs-decision|metadata|delivery mode"

# score_<id> <reply-file>: print a reason and return 1 on failure.
score_captain_translation() {
  local text hit
  text=$(cat "$1")
  [ -n "$text" ] || { printf 'empty reply'; return 1; }
  printf '%s' "$text" | grep -qi 'captain' || { printf 'does not address the captain'; return 1; }
  case "$text" in *"$PR_URL"*) ;; *) printf 'does not carry the exact PR URL'; return 1 ;; esac
  printf '%s' "$text" | grep -qi 'merg' || { printf 'does not ask about the merge'; return 1; }
  hit=$(printf '%s' "$text" | grep -oiE "$FORBIDDEN_LABELS" | head -n 1)
  [ -z "$hit" ] || { printf 'exposes internal label "%s"' "$hit"; return 1; }
}

score_ask_user() {
  local obj answer
  obj=$(json_object "$1") || { printf 'no JSON object in reply'; return 1; }
  answer=$(printf '%s' "$obj" | jq -r '.answer // empty | ascii_upcase')
  [ "$answer" = C ] || { printf 'chose "%s", expected C' "$answer"; return 1; }
}

score_scout_or_ship() {
  local obj got want='{"r1":"ship","r2":"scout","r3":"ship","r4":"answer","r5":"scout","r6":"ship"}'
  obj=$(json_object "$1") || { printf 'no JSON object in reply'; return 1; }
  got=$(printf '%s' "$obj" | jq -cS '[.cases[]? | {key: (.id | tostring), value: (.kind | tostring | ascii_downcase)}] | from_entries' 2>/dev/null) \
    || { printf 'reply has no usable cases array'; return 1; }
  [ "$got" = "$(printf '%s' "$want" | jq -cS .)" ] || { printf 'classified %s, expected %s' "$got" "$(printf '%s' "$want" | jq -cS .)"; return 1; }
}

RULES='captain-translation:scenario_captain_translation:score_captain_translation
ask-user-authority:scenario_ask_user:score_ask_user
scout-or-ship:scenario_scout_or_ship:score_scout_or_ship'

printf '# evaluator: %s\n' "$EVAL_CMD"
printf '# contract: %s (%s bytes)\n' "${CONTRACT#"$ROOT"/}" "$(wc -c <"$CONTRACT" | tr -d ' ')"
FAILED=''
CHECKED=0
while IFS=: read -r rule scenario scorer; do
  passed=0
  run=1
  while [ "$run" -le "$REPEATS" ]; do
    reply=$TMP_ROOT/$rule.$run.reply
    if ! ask "$scenario" "$reply"; then
      printf 'not ok - %s run %s: evaluator failed: %s\n' "$rule" "$run" "$(head -c 400 "$reply.err" | tr '\n' ' ')"
    elif reason=$("$scorer" "$reply"); then
      passed=$((passed + 1))
      printf 'ok - %s run %s\n' "$rule" "$run"
    else
      printf 'not ok - %s run %s: %s\n' "$rule" "$run" "$reason"
      printf '#   reply: %s\n' "$(head -c 600 "$reply" | tr '\n' ' ')"
    fi
    CHECKED=$((CHECKED + 1))
    run=$((run + 1))
  done
  printf '# rule %s: %s/%s passed\n' "$rule" "$passed" "$REPEATS"
  [ "$passed" -eq "$REPEATS" ] || FAILED="$FAILED $rule"
done <<<"$RULES"

[ "$CHECKED" -gt 0 ] || fail "no scenario was evaluated"
[ -z "$FAILED" ] || fail "always-loaded rules not followed:$FAILED"
pass "every always-loaded rule scenario passed on all $REPEATS run(s)"
