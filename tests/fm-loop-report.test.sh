#!/usr/bin/env bash
# Behavior tests for bin/fm-loop-report.sh: the read-only loop-trust report over
# a home's fleet activity ledger and pipeline spend ledger. Each case writes a
# ledger in the record format docs/fleet-ledger.md owns, runs the real script,
# and reads its JSON or text output.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-loop-report)
REPORT="$ROOT/bin/fm-loop-report.sh"
NOW=$(date +%s)

# make_case <name>: echo a fresh home with empty state/ and data/.
make_case() {
  local dir="$TMP_ROOT/$1"
  mkdir -p "$dir/state" "$dir/data"
  printf '%s\n' "$dir"
}

# rec <ts> <event> <task> [<extra-members-json>]: one ledger line.
rec() {
  jq -cn --argjson ts "$1" --arg event "$2" --arg task "$3" --argjson extra "${4:-{\}}" \
    '{v: 1, ts: $ts, event: $event, task: $task} + $extra'
}

dispatched() {  # <ts> <task> <project> [<kind>]
  rec "$1" task.dispatched "$2" "{\"kind\":\"${4:-ship}\",\"project\":\"$3\",\"harness\":\"claude\",\"model\":null}"
}

status() {  # <ts> <task> <state> [<key>]
  local key=null
  [ -z "${4:-}" ] || key="\"$4\""
  rec "$1" task.status "$2" "{\"state\":\"$3\",\"key\":$key,\"text\":\" note\"}"
}

report() {  # <home> <args...>
  local home=$1
  shift
  env -u FM_HOME FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" "$REPORT" "$@"
}

project_field() {  # <json> <project> <jq-filter>
  printf '%s\n' "$1" | jq -c --arg p "$2" ".projects[] | select(.project == \$p) | $3"
}

task_field() {  # <json> <task> <jq-filter>
  printf '%s\n' "$1" | jq -c --arg t "$2" "[.tasks[] | select(.task == \$t)] | map($3)"
}

test_measures_one_project_from_the_ledger_and_spend_records() {
  local d out
  d=$(make_case measures)
  {
    # a: steered only after its first done (the validation kickoff), one
    # ask-user escalation answered after 300 s, red after ready, then a
    # captain-approved merge 1200 s after its latest ready PR.
    dispatched 1000 a web
    status 1100 a 'done'
    rec 1110 task.steered a '{"keys":[]}'
    status 1200 a needs-decision nm-r1-review
    rec 1200 task.ask_user a '{"key":"nm-r1-review","findings":["x","y"]}'
    status 1500 a resolved nm-r1-review
    rec 1500 task.steered a '{"keys":["nm-r1-review"]}'
    rec 1600 task.pr_ready a '{"pr":"https://example.test/pull/1"}'
    rec 1700 task.pr_degraded a '{"pr":"https://example.test/pull/1","detail":"head=1"}'
    rec 1800 task.pr_ready a '{"pr":"https://example.test/pull/1"}'
    rec 3000 task.merged a '{"via":"pr","pr":"https://example.test/pull/1","yolo":false}'
    printf 'not json\n'
    # b: first pass, merged by yolo authority, so no captain merge wait.
    dispatched 4000 b web
    status 4100 b 'done'
    rec 4200 task.pr_ready b '{"pr":"https://example.test/pull/2"}'
    rec 4300 task.merged b '{"via":"pr","pr":"https://example.test/pull/2","yolo":true}'
    rec 4310 task.future_event b '{}'
  } > "$d/state/fleet-ledger.jsonl"
  printf '%s\n' \
    '{"task":"a","recorded_at":"1970-01-01T00:50:01Z","source":"no-mistakes-state","runs":[{"id":"r1","fix_rounds":2},{"id":"r2","fix_rounds":0}]}' \
    '{"task":"b","recorded_at":"1970-01-01T01:12:00Z","source":"unavailable","runs":[]}' \
    > "$d/data/pipeline-spend.jsonl"

  out=$(report "$d" --json) || fail "the report failed on a valid ledger"
  assert_equals '[false]' "$(task_field "$out" a .first_pass)" 'a needs-decision before ready is not a first pass'
  assert_equals '[true]' "$(task_field "$out" b .first_pass)" 'a task with no help before ready is a first pass'
  assert_equals '[1200]' "$(task_field "$out" a .merge_wait)" \
    'the merge wait runs from the latest ready PR before the merge'
  assert_equals '[null]' "$(task_field "$out" b .merge_wait)" 'a yolo merge is not a captain merge wait'
  assert_equals '[null]' "$(task_field "$out" b .validation_runs)" 'an unavailable spend record is unknown, not zero'
  assert_equals '{"tasks":2,"ready":2,"first_pass":1,"first_pass_pct":50}' \
    "$(project_field "$out" web '{tasks, ready, first_pass, first_pass_pct}')" 'first-pass success'
  assert_equals '{"validated_tasks":1,"validation_runs":2,"fix_rounds":2}' \
    "$(project_field "$out" web '{validated_tasks, validation_runs, fix_rounds}')" 'validation runs and fix rounds'
  assert_equals '{"ask_user_escalations":1,"ask_user_findings":2,"ask_user_open":0,"ask_user_wait_minutes":5}' \
    "$(project_field "$out" web '{ask_user_escalations, ask_user_findings, ask_user_open, ask_user_wait_minutes}')" \
    'ask-user findings and their wait'
  assert_equals '{"red_after_ready":1,"red_after_ready_pct":50}' \
    "$(project_field "$out" web '{red_after_ready, red_after_ready_pct}')" 'red after ready'
  assert_equals '{"merged":2,"captain_merges":1,"merge_wait_minutes":20,"captain_wait_minutes":25,"captain_minutes_per_merge":12.5}' \
    "$(project_field "$out" web '{merged, captain_merges, merge_wait_minutes, captain_wait_minutes, captain_minutes_per_merge}')" \
    'captain wait minutes per merge'

  out=$(report "$d") || fail "the text report failed"
  assert_contains "$out" 'project web: 2 tasks, 2 ready' 'the text report names the project'
  assert_contains "$out" 'first-pass success    1/2 (50%)' 'the text report shows first-pass success'
  assert_contains "$out" 'captain wait          25 min, 12.5 min per merge' 'the text report shows captain wait'
  pass 'one project: first pass, validation rounds, ask-user findings, red after ready, and captain wait are measured'
}

test_first_pass_counts_steers_before_the_first_done_only() {
  local d out
  d=$(make_case first-pass)
  {
    dispatched 1000 early p
    rec 1050 task.steered early '{"keys":[]}'
    status 1100 early 'done'
    rec 1200 task.pr_ready early '{"pr":"https://example.test/pull/3"}'
    dispatched 2000 kickoff p
    status 2100 kickoff 'done'
    rec 2150 task.steered kickoff '{"keys":[]}'
    rec 2200 task.pr_ready kickoff '{"pr":"https://example.test/pull/4"}'
    dispatched 3000 stuck p
    status 3050 stuck blocked
    status 3100 stuck 'done'
    rec 3200 task.pr_ready stuck '{"pr":"https://example.test/pull/5"}'
    dispatched 4000 unfinished p
    status 4050 unfinished working
  } > "$d/state/fleet-ledger.jsonl"
  out=$(report "$d" --json) || fail "the report failed"
  assert_equals '[false]' "$(task_field "$out" early .first_pass)" 'a steer before the first done is a correction'
  assert_equals '[true]' "$(task_field "$out" kickoff .first_pass)" 'a steer after the first done does not count'
  assert_equals '[false]' "$(task_field "$out" stuck .first_pass)" 'a blocked line before ready is help'
  assert_equals '[null]' "$(task_field "$out" unfinished .first_pass)" 'a task not yet ready has no verdict'
  assert_equals '{"tasks":4,"ready":3,"first_pass":1}' "$(project_field "$out" p '{tasks, ready, first_pass}')" \
    'first-pass success is counted over ready tasks'
  pass 'first-pass success counts only steers before the first done and help before ready'
}

test_incarnations_kinds_local_landing_and_the_days_window() {
  local d out old=$((NOW - 10 * 86400)) recent=$((NOW - 100))
  d=$(make_case incarnations)
  {
    # Records from before the ledger saw a dispatch, with a PR: unknown project.
    status 500 pre 'done'
    rec 600 task.pr_ready pre '{"pr":"https://example.test/pull/6"}'
    # A reused task id: an old incarnation and a recent local-only landing.
    dispatched "$old" reuse p
    status "$((old + 10))" reuse 'done'
    status "$((old + 20))" reuse needs-decision nm-r2-review
    rec "$((old + 20))" task.ask_user reuse '{"key":"nm-r2-review","findings":["z"]}'
    dispatched "$recent" reuse p
    status "$((recent + 10))" reuse 'done'
    rec "$((recent + 70))" task.merged reuse '{"via":"local","yolo":false}'
    # Scouts and second mates are not ship work.
    dispatched "$recent" look p scout
    status "$((recent + 5))" look 'done'
    dispatched "$recent" mate null secondmate
  } > "$d/state/fleet-ledger.jsonl"
  printf '%s\n' \
    "{\"task\":\"reuse\",\"recorded_at\":\"$(jq -rn --argjson t "$((recent + 80))" '$t | todate')\",\"source\":\"no-mistakes-state\",\"runs\":[{\"id\":\"r3\",\"fix_rounds\":1}]}" \
    > "$d/data/pipeline-spend.jsonl"

  out=$(report "$d" --json) || fail "the report failed"
  assert_equals '["pre","reuse","reuse"]' "$(printf '%s\n' "$out" | jq -c '[.tasks[].task]')" \
    'each dispatch starts an incarnation, and scouts and second mates are left out'
  assert_equals '[1,0]' "$(task_field "$out" reuse .ask_user_open)" \
    'an unanswered ask-user escalation stays with its own incarnation as open'
  assert_equals '[null,1]' "$(task_field "$out" reuse .fix_rounds)" \
    'a spend record belongs to the incarnation it was recorded in'
  assert_equals '[null,60]' "$(task_field "$out" reuse .merge_wait)" \
    'a local landing waits from the last done before it'
  assert_equals '"unknown"' "$(project_field "$out" unknown .project)" 'records with no dispatch fall under unknown'

  out=$(report "$d" --days 1 --json) || fail "the windowed report failed"
  assert_equals '["reuse"]' "$(printf '%s\n' "$out" | jq -c '[.tasks[].task]')" '--days keeps recent incarnations only'
  pass 'incarnations, task kinds, local landings, and the --days window'
}

test_read_only_and_refusals() {
  local d before after rc out
  d=$(make_case read-only)
  dispatched 1000 a p > "$d/state/fleet-ledger.jsonl"
  before=$(cd "$d" && find . -type f -exec cksum {} + | sort)
  report "$d" >/dev/null || fail "the report failed"
  report "$d" --json >/dev/null || fail "the JSON report failed"
  after=$(cd "$d" && find . -type f -exec cksum {} + | sort)
  assert_equals "$before" "$after" 'the report writes nothing in the home'

  rm -f "$d/state/fleet-ledger.jsonl"
  rc=0
  out=$(report "$d" 2>&1) || rc=$?
  assert_equals 1 "$rc" 'an absent ledger exits 1'
  assert_contains "$out" 'config/fleet-ledger' 'an absent ledger names how to turn it on'
  rc=0
  report "$d" --days soon >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" 'a malformed --days is a usage error'
  rc=0
  report "$d" --bogus >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" 'an unknown option is a usage error'
  pass 'the report is read-only and refuses an absent ledger and bad usage'
}

test_measures_one_project_from_the_ledger_and_spend_records
test_first_pass_counts_steers_before_the_first_done_only
test_incarnations_kinds_local_landing_and_the_days_window
test_read_only_and_refusals
