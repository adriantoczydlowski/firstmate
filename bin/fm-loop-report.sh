#!/usr/bin/env bash
# fm-loop-report.sh - read-only loop-trust report: how often this home's ship
# tasks reach a ready PR without help, and how much human time they cost.
#
# Usage:
#   fm-loop-report.sh [--days <n>] [--json]
#
# docs/fleet-ledger.md "Loop report" owns what each measure means. This header
# owns only the mechanics.
#
# Sources, read and never written:
#   state/fleet-ledger.jsonl    the opt-in fleet activity ledger (required)
#   data/pipeline-spend.jsonl   the opt-in pipeline spend ledger, for validation
#                               runs and fix rounds (optional)
# A line that is not a JSON object is skipped, and so is an unknown event.
#
# A task's records are split into incarnations at each task.dispatched record,
# because a task id can be reused; records before a task's first dispatch form
# an incarnation of unknown project and kind. Only ship incarnations are
# reported, plus unknown-kind ones that reached a PR or a merge. Records are
# ordered by their position in the ledger, not their second-resolution ts. A
# pipeline spend record belongs to the incarnation whose time span contains
# its recorded_at.
#
# --days <n> keeps incarnations that started within the last n days.
# --json prints {"projects": [...], "tasks": [...]} instead of the text summary.
#
# Environment: FM_HOME, FM_STATE_OVERRIDE, and FM_DATA_OVERRIDE resolve the home
# exactly as the other bin/ scripts do.
#
# Exit status: 0 on success, 1 when the ledger is absent or unreadable, 2 on a
# usage error.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
LEDGER="$STATE/fleet-ledger.jsonl"
SPEND="$DATA/pipeline-spend.jsonl"

usage() {
  sed -n '2,/^set -eu$/s/^# \{0,1\}//p' "$0"
}

DAYS=
JSON=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --json) JSON=1; shift ;;
    --days)
      case "${2:-}" in ''|*[!0-9]*) usage >&2; exit 2 ;; esac
      DAYS=$2
      shift 2
      ;;
    *) usage >&2; exit 2 ;;
  esac
done

[ -f "$LEDGER" ] || {
  echo "fm-loop-report: no fleet ledger at $LEDGER; create config/fleet-ledger to start recording (docs/fleet-ledger.md)" >&2
  exit 1
}
spend_file=/dev/null
[ ! -f "$SPEND" ] || spend_file=$SPEND

# shellcheck disable=SC2016 # $names below are jq variables, not shell ones.
report=$(jq -R -n -c --arg days "$DAYS" --slurpfile spend <(jq -R -c 'fromjson? | objects' "$spend_file") '
  def count(f): map(select(f)) | length;
  def total(f): map(f // 0) | add // 0;
  def minutes: if . == null then null else (. / 60 | floor) end;
  def pct($n; $d): if $d > 0 then ($n * 100 / $d | round) else null end;

  [inputs | fromjson? | objects | select((.task | type) == "string" and (.ts | type) == "number")]
  | to_entries | map(.value + {i: .key}) as $records
  | (now | floor) as $now
  | ($spend | map(select((.task | type) == "string")
      | {task, at: (.recorded_at | try fromdateiso8601 catch null),
         runs: (if .source == "no-mistakes-state" then (.runs | length) else null end),
         fix_rounds: (if .source == "no-mistakes-state" and all(.runs[]; .fix_rounds != null)
                      then (.runs | map(.fix_rounds) | add // 0) else null end)})) as $spends

  # Split each task into incarnations at task.dispatched.
  | [$records | group_by(.task)[] | sort_by(.i)
      | reduce .[] as $r ([];
          if length == 0 or $r.event == "task.dispatched" then . + [[$r]] else .[-1] += [$r] end)
      | . as $incs
      | range(0; length) as $n
      | {records: $incs[$n], end: ($incs[$n + 1][0].ts // null)}]

  | map(. as $inc | .records as $x
      | ($x | map(select(.event == "task.dispatched")) | first) as $d
      | ($x[0].ts) as $start
      | ($x | map(select(.event == "task.status" and .state == "done")) | first) as $done
      | ($x | map(select(.event == "task.merged")) | first) as $merged
      | ($x | map(select(.event == "task.pr_ready")) | first) as $pr
      | (if $pr != null then $pr
         elif $merged != null and $merged.via == "local"
         then ($x | map(select(.event == "task.status" and .state == "done" and .i < $merged.i)) | last)
         else null end) as $ready
      | (if $merged == null then null
         elif $merged.via == "pr" then ($x | map(select(.event == "task.pr_ready" and .i < $merged.i)) | last)
         else $ready end) as $merge_ready
      | ($x | map(select(.event == "task.ask_user")
          | . as $a
          | ($x | map(select(.event == "task.status" and .state == "resolved" and .key == $a.key and .i > $a.i)) | first) as $res
          | {findings: (.findings | length), wait: (if $res != null then $res.ts - $a.ts else null end)})) as $asks
      | ($spends | map(select(.task == $x[0].task and .at != null and .at >= $start
          and ($inc.end == null or .at < $inc.end))) | last) as $sp
      | {task: $x[0].task,
         project: ($d.project // null),
         kind: ($d.kind // null),
         started: $start,
         ready: ($ready != null),
         first_pass: (if $ready == null then null else
           ($x | count(.event == "task.steered" and .i < (($done // $ready).i))) == 0
           and ($x | count(.event == "task.status" and (.state == "needs-decision" or .state == "blocked") and .i < $ready.i)) == 0
           end),
         steers: ($x | count(.event == "task.steered")),
         validation_runs: ($sp.runs // null),
         fix_rounds: ($sp.fix_rounds // null),
         ask_user: ($asks | length),
         ask_user_findings: ($asks | total(.findings)),
         ask_user_open: ($asks | count(.wait == null)),
         ask_user_wait: ($asks | total(.wait)),
         red_after_ready: ($ready != null and ($x | any(.event == "task.pr_degraded" and .i > $ready.i))),
         merged: ($merged != null),
         yolo: $merged.yolo,
         merge_wait: (if $merged != null and $merged.yolo == false and $merge_ready != null
                      then $merged.ts - $merge_ready.ts else null end)})
  | map(select(.kind == "ship" or (.kind == null and (.ready or .merged))))
  | map(select($days == "" or .started >= $now - ($days | tonumber) * 86400))
  | . as $tasks
  | {projects: (group_by(.project) | map(
      (map(select(.ready)) | length) as $ready
      | (map(select(.merged)) | length) as $merged
      | (map(select(.validation_runs != null))) as $validated
      | (total(.merge_wait) + total(.ask_user_wait)) as $human
      | {project: (.[0].project // "unknown"),
         tasks: length,
         ready: $ready,
         first_pass: count(.first_pass == true),
         first_pass_pct: pct(count(.first_pass == true); $ready),
         validated_tasks: ($validated | length),
         validation_runs: ($validated | total(.validation_runs)),
         fix_rounds: ($validated | map(select(.fix_rounds != null)) | total(.fix_rounds)),
         ask_user_escalations: total(.ask_user),
         ask_user_findings: total(.ask_user_findings),
         ask_user_open: total(.ask_user_open),
         red_after_ready: count(.red_after_ready),
         red_after_ready_pct: pct(count(.red_after_ready); $ready),
         merged: $merged,
         captain_merges: count(.merge_wait != null),
         merge_wait_minutes: (total(.merge_wait) | minutes),
         ask_user_wait_minutes: (total(.ask_user_wait) | minutes),
         captain_wait_minutes: ($human | minutes),
         captain_minutes_per_merge: (if $merged > 0 then ($human / 60 / $merged * 10 | round / 10) else null end)})),
     tasks: $tasks}
' "$LEDGER") || {
  echo "fm-loop-report: could not read $LEDGER" >&2
  exit 1
}

if [ "$JSON" = 1 ]; then
  printf '%s\n' "$report"
  exit 0
fi

# shellcheck disable=SC2016 # $names below are jq variables, not shell ones.
printf '%s\n' "$report" | jq -r '
  def n($v): if $v == null then "n/a" else ($v | tostring) end;
  def ratio($a; $b; $p): "\($a)/\($b)" + (if $p == null then "" else " (\($p)%)" end);
  if (.projects | length) == 0 then "No ship tasks in the fleet ledger for this period."
  else .projects[] |
    "project \(.project): \(.tasks) tasks, \(.ready) ready",
    "  first-pass success    \(ratio(.first_pass; .ready; .first_pass_pct))",
    "  validation            " + (if .validated_tasks == 0 then "n/a (no pipeline spend records)"
                                  else "\(.validation_runs) runs and \(.fix_rounds) fix rounds across \(.validated_tasks) measured task(s)" end),
    "  ask-user findings     \(.ask_user_findings) in \(.ask_user_escalations) escalations, \(.ask_user_open) still open, waited \(.ask_user_wait_minutes) min",
    "  red after ready       \(ratio(.red_after_ready; .ready; .red_after_ready_pct))",
    "  merged                \(.merged); captain-approved \(.captain_merges), waited \(.merge_wait_minutes) min",
    "  captain wait          \(.captain_wait_minutes) min, \(n(.captain_minutes_per_merge)) min per merge",
    ""
  end'
