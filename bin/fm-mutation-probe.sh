#!/usr/bin/env bash
# fm-mutation-probe.sh - periodic mutation probe for firstmate's safety guards:
# weaken one refusal branch at a time and confirm a behavior suite notices.
#
# Usage:
#   fm-mutation-probe.sh [--mutant <id>]... [--timeout-secs <n>]
#                        [--work-dir <dir>] [--keep]
#   fm-mutation-probe.sh --check [--mutant <id>]...
#   fm-mutation-probe.sh --list
#   fm-mutation-probe.sh -h | --help
#
# Testing options (the probe's own suite uses them):
#   --catalog <file>  read mutants from <file> instead of the built-in catalog
#   --root <dir>      probe the git tree at <dir> instead of this repository
#
# This is not a per-pull-request check. It runs only when invoked, or from the
# opt-in .github/workflows/mutation-probe.yml schedule, and its dated results
# live in docs/verification/safety-guard-mutation.md.
#
# The catalog below is the single owner of which guards are probed and which
# suites must catch each one. A record is a block of `key value` lines, blocks
# separated by a blank line:
#   mutant <id>      unique id, [a-z0-9-] only
#   file <path>      repository-relative file to mutate
#   suite <path>     repository-relative suite that must fail; repeatable
#   find <text>      one line's text to replace; must occur exactly once
#   replace <text>   what replaces it
#   guard <text>     one-line description of the weakened guard
# Lines starting with # are comments. Keep each find anchor to one physical
# line, and make the replacement remove the refusal rather than break syntax.
#
# A run clones the tree into a scratch directory at its HEAD commit, sharing
# its objects, and lays the working tree's tracked and untracked-but-not-ignored
# files over the clone, so uncommitted edits are probed too; it never writes
# the source tree. A shallow source cannot serve the suites that check history.
# Suites run without FM_TASK_ID: the runner refuses a task worker's run in a
# repository's primary checkout, and the scratch clone is a primary checkout
# that nothing else resolves against. It first runs every named suite against
# the unmutated copy through the copy's bin/fm-test-run.sh: a suite that fails
# or gate-skips there proves nothing, so its mutants are reported unproven.
# Then, for each mutant, it rewrites the copied file, runs that mutant's suites
# in catalog order until one fails, and restores the file.
#
# Verdicts, one line per mutant on stdout:
#   killed     a named suite failed against the mutant (the guard is tested)
#   SURVIVED   every named suite passed against the mutant
#   STALE      the find anchor occurs zero or several times: update the catalog
#   INVALID    the mutated .sh file fails `bash -n`: fix the replacement
#   UNPROVEN   a named suite failed or gate-skipped on the unmutated copy
# --check stops after the STALE and INVALID preflight and runs no suite.
#
# --timeout-secs bounds each suite run (default 1800; passed to
# fm-test-run.sh --per-script-timeout-secs). A suite stopped by that bound
# exits nonzero and so counts as a kill, reported with exit=124.
# --work-dir names the parent of the scratch directory (default: TMPDIR or
# /tmp). The scratch directory is removed after a run where every mutant was
# killed, and kept with its suite logs otherwise or with --keep.
#
# Exit status: 0 when every selected mutant is killed (or, with --check,
# passes preflight); 1 when any is not; 2 on a usage or catalog error.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  sed -n '2,/^set -eu$/s/^# \{0,1\}//p' "$0"
}

die_usage() {
  echo "fm-mutation-probe: $*" >&2
  exit 2
}

default_catalog() {
  cat <<'CATALOG'
mutant teardown-dirty-refusal
file bin/fm-teardown.sh
suite tests/fm-teardown.test.sh
find elif [ -n "$dirty" ]; then
replace elif false; then
guard teardown refuses a ship worktree with uncommitted changes

mutant teardown-unlanded-refusal
file bin/fm-teardown.sh
suite tests/fm-teardown.test.sh
find if ! work_is_landed "$branch"; then
replace if false; then
guard teardown refuses a ship worktree whose commits are on no remote and not landed

mutant spawn-primary-checkout
file bin/fm-spawn.sh
suite tests/fm-spawn-worktree-settle.test.sh
suite tests/fm-tangle-guard.test.sh
find if [ "$wt_git_dir" = "$proj_common" ]; then
replace if false; then
guard spawn rejects a worktree whose git dir is the project's common git dir (the primary checkout)

mutant spawn-isolation-assert
file bin/fm-spawn.sh
suite tests/fm-backend-orca.test.sh
suite tests/fm-spawn-pool-base-freshen.test.sh
find if ! spawn_worktree_isolated "$WT"; then
replace if false; then
guard spawn refuses to launch when an Orca, leased, or relaunch worktree is not isolated

mutant pr-merge-red-check
file bin/fm-pr-merge.sh
suite tests/fm-pr-merge.test.sh
find [ "$covered" -eq 1 ] || {
replace true || {
guard GitHub merge refuses a check that is not green and not waived

mutant pr-merge-draft
file bin/fm-pr-merge.sh
suite tests/fm-pr-merge.test.sh
find if [ "$draft" != false ]; then
replace if false; then
guard GitHub merge refuses a draft pull request

mutant pr-merge-unreported-required
file bin/fm-pr-merge.sh
suite tests/fm-pr-merge.test.sh
find [ "${#ALLOW_MISSING[@]}" -gt 0 ] && [ "${ALLOW_MISSING[0]}" = "$name" ] && continue
replace continue
guard GitHub merge refuses while a required check has not reported at the head

mutant send-fm-home-required
file bin/fm-send.sh
suite tests/fm-send-strict.test.sh
find if [ -z "${FM_HOME+x}" ] || [ -z "${FM_HOME:-}" ]; then
replace if false; then
guard fm-send refuses to resolve a target without an explicit FM_HOME

mutant send-dead-explicit-target
file bin/fm-send.sh
suite tests/fm-send-strict.test.sh
find if ! fm_backend_target_exists "$assumed" "$raw"; then
replace if false; then
guard fm-send refuses an explicit backend target whose endpoint is not live
CATALOG
}

CATALOG_FILE=
ROOT_SRC=
WORK_PARENT=${TMPDIR:-/tmp}
TIMEOUT_SECS=1800
KEEP=0
MODE=run
SELECTED=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --list) MODE=list; shift ;;
    --check) MODE=check; shift ;;
    --keep) KEEP=1; shift ;;
    --catalog|--root|--work-dir|--timeout-secs|--mutant)
      [ "$#" -ge 2 ] && [ -n "$2" ] || die_usage "$1 needs a value"
      case "$1" in
        --catalog) CATALOG_FILE=$2 ;;
        --root) ROOT_SRC=$2 ;;
        --work-dir) WORK_PARENT=$2 ;;
        --timeout-secs)
          case "$2" in *[!0-9]*|0) die_usage "--timeout-secs needs a positive integer" ;; esac
          TIMEOUT_SECS=$2
          ;;
        --mutant) SELECTED+=("$2") ;;
      esac
      shift 2
      ;;
    *) die_usage "unknown argument '$1' (see --help)" ;;
  esac
done

# --- catalog ----------------------------------------------------------------

M_ID=()
M_FILE=()
M_SUITES=()
M_FIND=()
M_REPLACE=()
M_GUARD=()

cur_any=0 cur_id='' cur_file='' cur_suites='' cur_find='' cur_replace='' cur_guard='' cur_has_find=0 cur_has_replace=0
flush_record() {
  [ "$cur_any" = 1 ] || return 0
  [ -n "$cur_id" ] || die_usage "catalog record without a mutant line"
  [ -n "$cur_file" ] || die_usage "mutant $cur_id has no file"
  [ -n "$cur_suites" ] || die_usage "mutant $cur_id has no suite"
  [ "$cur_has_find" = 1 ] && [ -n "$cur_find" ] || die_usage "mutant $cur_id has no find text"
  [ "$cur_has_replace" = 1 ] || die_usage "mutant $cur_id has no replace line"
  [ "$cur_find" != "$cur_replace" ] || die_usage "mutant $cur_id replaces its find text with itself"
  local i
  for ((i = 0; i < ${#M_ID[@]}; i++)); do
    [ "${M_ID[$i]}" != "$cur_id" ] || die_usage "duplicate mutant id $cur_id"
  done
  M_ID+=("$cur_id")
  M_FILE+=("$cur_file")
  M_SUITES+=("$cur_suites")
  M_FIND+=("$cur_find")
  M_REPLACE+=("$cur_replace")
  M_GUARD+=("$cur_guard")
  cur_any=0 cur_id='' cur_file='' cur_suites='' cur_find='' cur_replace='' cur_guard='' cur_has_find=0 cur_has_replace=0
}

safe_relpath() {  # <path>: repository-relative, no traversal, no whitespace
  case "$1" in
    ''|/*|*..*|*[[:space:]]*) return 1 ;;
  esac
}

parse_catalog() {
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '') flush_record; continue ;;
      '#'*) continue ;;
    esac
    cur_any=1
    key=${line%% *}
    if [ "$key" = "$line" ]; then
      value=
    else
      value=${line#* }
    fi
    case "$key" in
      mutant)
        [ -z "$cur_id" ] || die_usage "mutant $cur_id: second mutant line without a blank line between records"
        case "$value" in ''|*[!a-z0-9-]*) die_usage "invalid mutant id '$value'" ;; esac
        cur_id=$value
        ;;
      file)
        safe_relpath "$value" || die_usage "mutant $cur_id: invalid file '$value'"
        cur_file=$value
        ;;
      suite)
        safe_relpath "$value" || die_usage "mutant $cur_id: invalid suite '$value'"
        cur_suites="${cur_suites:+$cur_suites }$value"
        ;;
      find) cur_find=$value; cur_has_find=1 ;;
      replace) cur_replace=$value; cur_has_replace=1 ;;
      guard) cur_guard=$value ;;
      *) die_usage "unknown catalog key '$key'" ;;
    esac
  done
  flush_record
}

if [ -n "$CATALOG_FILE" ]; then
  [ -r "$CATALOG_FILE" ] || die_usage "cannot read catalog $CATALOG_FILE"
  parse_catalog < "$CATALOG_FILE"
else
  parse_catalog < <(default_catalog)
fi
[ "${#M_ID[@]}" -gt 0 ] || die_usage "the catalog names no mutant"

if [ "$MODE" = list ]; then
  for ((i = 0; i < ${#M_ID[@]}; i++)); do
    printf '%s\t%s\t%s\t%s\n' "${M_ID[$i]}" "${M_FILE[$i]}" "${M_SUITES[$i]}" "${M_GUARD[$i]}"
  done
  exit 0
fi

# Indexes of the mutants this run probes, in catalog order.
RUN_IDX=()
if [ "${#SELECTED[@]}" -eq 0 ]; then
  for ((i = 0; i < ${#M_ID[@]}; i++)); do RUN_IDX+=("$i"); done
else
  for sel in "${SELECTED[@]}"; do
    found=
    for ((i = 0; i < ${#M_ID[@]}; i++)); do
      [ "${M_ID[$i]}" != "$sel" ] || found=$i
    done
    [ -n "$found" ] || die_usage "unknown mutant '$sel' (see --list)"
  done
  for ((i = 0; i < ${#M_ID[@]}; i++)); do
    for sel in "${SELECTED[@]}"; do
      if [ "${M_ID[$i]}" = "$sel" ]; then RUN_IDX+=("$i"); break; fi
    done
  done
fi

# --- source tree and scratch copy -------------------------------------------

[ -n "$ROOT_SRC" ] || ROOT_SRC="$SCRIPT_DIR/.."
ROOT_SRC=$(cd "$ROOT_SRC" 2>/dev/null && pwd -P) || die_usage "cannot enter root $ROOT_SRC"
git -C "$ROOT_SRC" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
  || die_usage "root $ROOT_SRC is not a git work tree"
COMMIT=$(git -C "$ROOT_SRC" rev-parse HEAD 2>/dev/null || echo none)
TREE_STATE=clean
[ -z "$(git -C "$ROOT_SRC" status --porcelain 2>/dev/null)" ] || TREE_STATE=dirty

[ -d "$WORK_PARENT" ] || die_usage "work dir $WORK_PARENT does not exist"
WORK=$(mktemp -d "$WORK_PARENT/fm-mutation-probe.XXXXXX")
COPY="$WORK/tree"
LOGS="$WORK/logs"
PRISTINE="$WORK/pristine"
mkdir -p "$COPY" "$LOGS" "$PRISTINE"

# Restore any file left mutated if the run is interrupted; the copy is scratch
# either way, but a kept work dir must never hold a silently mutated tree.
ACTIVE_FILE=
restore_active() {
  [ -n "$ACTIVE_FILE" ] || return 0
  cat "$PRISTINE/current" > "$COPY/$ACTIVE_FILE"
  ACTIVE_FILE=
}
trap 'restore_active' EXIT
trap 'restore_active; exit 130' INT TERM

# A clone, not a bare file copy: the probed suites read the code root's git
# history (fm-spawn's lineage check, for one). It shares the source's objects
# and starts at the source HEAD; the working tree is then laid over it.
rmdir "$COPY"
if ! git clone -q --shared --no-checkout "$ROOT_SRC" "$COPY" 2>"$WORK/clone.err" ||
  { [ "$COMMIT" != none ] && ! git -C "$COPY" checkout -q --detach "$COMMIT" 2>>"$WORK/clone.err"; }; then
  echo "fm-mutation-probe: cannot clone $ROOT_SRC into $COPY:" >&2
  cat "$WORK/clone.err" >&2
  rm -rf "$WORK"
  exit 2
fi
git -C "$ROOT_SRC" ls-files -z --deleted \
  | while IFS= read -r -d '' f; do rm -f "$COPY/$f"; done
git -C "$ROOT_SRC" ls-files -z --cached --others --exclude-standard \
  | while IFS= read -r -d '' f; do
      [ -e "$ROOT_SRC/$f" ] || [ -L "$ROOT_SRC/$f" ] || continue
      printf '%s\0' "$f"
    done \
  | tar -cf - -C "$ROOT_SRC" --null -T - \
  | tar -C "$COPY" -xf -
[ -x "$COPY/bin/fm-test-run.sh" ] || {
  echo "fm-mutation-probe: $ROOT_SRC has no executable bin/fm-test-run.sh to run suites with" >&2
  rm -rf "$WORK"
  exit 2
}

# count_anchor <file> <text>: occurrences of <text> in <file>, as plain text.
count_anchor() {
  FM_MP_NEEDLE=$2 awk '
    BEGIN { n = ENVIRON["FM_MP_NEEDLE"]; c = 0 }
    { s = $0; while ((i = index(s, n)) > 0) { c++; s = substr(s, i + length(n)) } }
    END { print c }' "$1"
}

# mutate_to <file> <find> <replace> <out>: <file> with <find> replaced once.
mutate_to() {
  FM_MP_NEEDLE=$2 FM_MP_REPL=$3 awk '
    BEGIN { n = ENVIRON["FM_MP_NEEDLE"]; r = ENVIRON["FM_MP_REPL"]; done = 0 }
    {
      if (!done && (i = index($0, n)) > 0) {
        $0 = substr($0, 1, i - 1) r substr($0, i + length(n)); done = 1
      }
      print
    }' "$1" > "$4"
}

finish() {  # <exit-code>
  local rc=$1
  if [ "$KEEP" = 1 ] || [ "$rc" -ne 0 ]; then
    echo "work dir kept: $WORK"
  else
    rm -rf "$WORK"
  fi
  exit "$rc"
}

echo "fm-mutation-probe: commit=$COMMIT tree=$TREE_STATE mutants=${#RUN_IDX[@]} started=$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# --- preflight: anchors and syntax ------------------------------------------

V_STATE=()  # per catalog index: ok | stale | invalid
n_stale=0 n_invalid=0
for i in "${RUN_IDX[@]}"; do
  id=${M_ID[$i]} file=${M_FILE[$i]}
  V_STATE[i]=ok
  if [ ! -f "$COPY/$file" ]; then
    echo "mutant $id STALE $file does not exist"
    V_STATE[i]=stale; n_stale=$((n_stale + 1)); continue
  fi
  count=$(count_anchor "$COPY/$file" "${M_FIND[$i]}")
  if [ "$count" != 1 ]; then
    echo "mutant $id STALE find text occurs $count times in $file"
    V_STATE[i]=stale; n_stale=$((n_stale + 1)); continue
  fi
  case "$file" in
    *.sh)
      mutate_to "$COPY/$file" "${M_FIND[$i]}" "${M_REPLACE[$i]}" "$WORK/syntax-check.sh"
      if ! bash -n "$WORK/syntax-check.sh" 2>"$LOGS/$id.syntax"; then
        echo "mutant $id INVALID mutated $file fails bash -n (log $LOGS/$id.syntax)"
        V_STATE[i]=invalid; n_invalid=$((n_invalid + 1)); continue
      fi
      ;;
  esac
  for suite in ${M_SUITES[$i]}; do
    if [ ! -f "$COPY/$suite" ]; then
      echo "mutant $id STALE suite $suite does not exist"
      V_STATE[i]=stale; n_stale=$((n_stale + 1)); break
    fi
  done
done

if [ "$MODE" = check ]; then
  n_ok=$(( ${#RUN_IDX[@]} - n_stale - n_invalid ))
  echo "summary checked=${#RUN_IDX[@]} ok=$n_ok stale=$n_stale invalid=$n_invalid"
  if [ "$n_ok" -eq "${#RUN_IDX[@]}" ]; then finish 0; else finish 1; fi
fi

# --- suite runs --------------------------------------------------------------

# run_suite <suite> <log>: sets RUN_EXIT, RUN_SKIP, RUN_MS from the runner.
RUN_EXIT='' RUN_SKIP='' RUN_MS=''
run_suite() {
  local suite=$1 log=$2 rc=0 end
  env -u FM_TASK_ID "$COPY/bin/fm-test-run.sh" --per-script-timeout-secs "$TIMEOUT_SECS" "$COPY/$suite" >"$log" 2>&1 || rc=$?
  end=$(grep '^FM_TEST_END ' "$log" | tail -1 || true)
  RUN_EXIT=$rc RUN_SKIP=false RUN_MS='?'
  if [ -n "$end" ]; then
    RUN_EXIT=$(printf '%s\n' "$end" | sed -n 's/.* exit=\([0-9]*\).*/\1/p')
    RUN_SKIP=$(printf '%s\n' "$end" | sed -n 's/.* gate_skip=\([a-z]*\).*/\1/p')
    RUN_MS=$(printf '%s\n' "$end" | sed -n 's/.* duration_ms=\([0-9]*\).*/\1/p')
    [ -n "$RUN_EXIT" ] || RUN_EXIT=$rc
  fi
  # A runner that failed without reporting the script still failed the run.
  [ "$RUN_EXIT" != 0 ] || [ "$rc" = 0 ] || RUN_EXIT=$rc
}

log_name() {  # <prefix> <suite>
  printf '%s/%s-%s.log' "$LOGS" "$1" "$(basename "$2" .test.sh)"
}

# Baseline: every suite a runnable mutant names, once, on the unmutated copy.
BASE_SUITES=()
BASE_OK=()
for i in "${RUN_IDX[@]}"; do
  [ "${V_STATE[$i]}" = ok ] || continue
  for suite in ${M_SUITES[$i]}; do
    seen=0
    for s in ${BASE_SUITES[@]+"${BASE_SUITES[@]}"}; do [ "$s" != "$suite" ] || seen=1; done
    [ "$seen" = 1 ] || BASE_SUITES+=("$suite")
  done
done
for ((b = 0; b < ${#BASE_SUITES[@]}; b++)); do
  suite=${BASE_SUITES[$b]}
  log=$(log_name baseline "$suite")
  run_suite "$suite" "$log"
  if [ "$RUN_EXIT" = 0 ] && [ "$RUN_SKIP" != true ]; then
    BASE_OK[b]=1
    echo "baseline $suite pass duration_ms=$RUN_MS"
  elif [ "$RUN_EXIT" = 0 ]; then
    BASE_OK[b]=0
    echo "baseline $suite GATE-SKIPPED (log $log)"
  else
    BASE_OK[b]=0
    echo "baseline $suite FAIL exit=$RUN_EXIT (log $log)"
  fi
done

base_ok() {  # <suite>
  local b
  for ((b = 0; b < ${#BASE_SUITES[@]}; b++)); do
    if [ "${BASE_SUITES[$b]}" = "$1" ]; then [ "${BASE_OK[$b]}" = 1 ]; return; fi
  done
  return 1
}

n_killed=0 n_survived=0 n_unproven=0
for i in "${RUN_IDX[@]}"; do
  [ "${V_STATE[$i]}" = ok ] || continue
  id=${M_ID[$i]} file=${M_FILE[$i]}
  unproven=
  for suite in ${M_SUITES[$i]}; do
    base_ok "$suite" || unproven="${unproven:+$unproven,}$suite"
  done
  if [ -n "$unproven" ]; then
    echo "mutant $id UNPROVEN baseline did not pass for $unproven"
    n_unproven=$((n_unproven + 1)); continue
  fi

  cp "$COPY/$file" "$PRISTINE/current"
  mutate_to "$PRISTINE/current" "${M_FIND[$i]}" "${M_REPLACE[$i]}" "$WORK/mutated"
  ACTIVE_FILE=$file
  cat "$WORK/mutated" > "$COPY/$file"

  killer='' killer_exit='' killer_ms=''
  for suite in ${M_SUITES[$i]}; do
    log=$(log_name "$id" "$suite")
    run_suite "$suite" "$log"
    if [ "$RUN_EXIT" != 0 ]; then
      killer=$suite killer_exit=$RUN_EXIT killer_ms=$RUN_MS
      break
    fi
  done
  restore_active

  if [ -n "$killer" ]; then
    echo "mutant $id killed suite=$killer exit=$killer_exit duration_ms=$killer_ms"
    n_killed=$((n_killed + 1))
  else
    echo "mutant $id SURVIVED suites=$(printf '%s' "${M_SUITES[$i]}" | tr ' ' ',') guard: ${M_GUARD[$i]}"
    n_survived=$((n_survived + 1))
  fi
done

echo "summary mutants=${#RUN_IDX[@]} killed=$n_killed survived=$n_survived stale=$n_stale invalid=$n_invalid unproven=$n_unproven finished=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
if [ "$n_killed" -eq "${#RUN_IDX[@]}" ]; then finish 0; else finish 1; fi
