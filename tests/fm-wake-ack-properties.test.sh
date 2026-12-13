#!/usr/bin/env bash
# tests/fm-wake-ack-properties.test.sh - property-based checks of the durable
# wake queue row format and its sequence-bound acknowledgement, driving the real
# bin/fm-wake-lib.sh append and bin/fm-wake-drain.sh. Each generated case runs
# rounds of appends whose keys and payloads carry tabs, carriage returns,
# newlines, and multibyte bytes; a presentation drain; more appends arriving
# after presentation; and an acknowledgement through the cutoff just printed or
# an earlier one, sometimes replayed. The properties: every append is one
# five-field row whose sequence exceeds every sequence issued before it, with
# tab, carriage return, and newline cleaned to spaces; a drain presents exactly
# the queued rows and prints their highest sequence as the cutoff; and an
# acknowledgement, first or replayed, removes exactly the rows at or below its
# cutoff and leaves every other row byte for byte, so a replayed
# acknowledgement never consumes a wake appended after it was printed. A
# presentation drain is slow, so the default case count is small. Example
# cases live in tests/fm-wake-queue.test.sh; tests/lib.sh owns the generator
# and how to replay a falsified case.
set -u

# shellcheck source=tests/wake-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/wake-helpers.sh"

DRAIN="$ROOT/bin/fm-wake-drain.sh"
TMP_ROOT=$(fm_test_tmproot fm-wake-ack-properties-tests)

FIELD_ATOMS=(a b 7 ' ' : - $'\t' $'\r' $'\n' "\\" '%s' $'\xc3\xa9')

# Clean a field the way the queue's documented row format requires.
clean_field() {  # <out-var> <text>
  local s=$2
  s=${s//$'\t'/ }
  s=${s//$'\r'/ }
  s=${s//$'\n'/ }
  printf -v "$1" '%s' "$s"
}

# The row lines currently queued, without their epoch field: "<seq>\t<kind>\t<key>\t<payload>".
queued_rows() {  # <state>
  [ -f "$1/.wake-queue" ] || return 0
  cut -f 2- "$1/.wake-queue"
}

# append_rows <count>: append generated rows and check each one landed as a
# single cleaned five-field row with a sequence above every earlier one.
append_rows() {
  local count=$1 key payload ckey cpayload tail_row seq want
  while [ "$count" -gt 0 ]; do
    count=$((count - 1))
    SERIAL=$((SERIAL + 1))
    fm_prop_string key 5 "${FIELD_ATOMS[@]}"
    fm_prop_string payload 6 "${FIELD_ATOMS[@]}"
    key="prop-$SERIAL$key"
    payload="check: prop $SERIAL$payload"
    append_wake "$STATE_DIR" check "$key" "$payload" || fail "append of key '$key' failed"
    clean_field ckey "$key"
    clean_field cpayload "$payload"
    tail_row=$(tail -n 1 "$STATE_DIR/.wake-queue")
    [ "$(printf '%s\n' "$tail_row" | awk -F '\t' '{ print NF }')" -eq 5 ] \
      || fail "appended row '$tail_row' does not have five fields"
    seq=$(printf '%s\n' "$tail_row" | cut -f 2)
    case "$seq" in ''|*[!0-9]*) fail "appended row '$tail_row' has no numeric sequence" ;; esac
    [ "$seq" -gt "$MAX_ISSUED" ] || fail "sequence $seq issued after $MAX_ISSUED"
    MAX_ISSUED=$seq
    want="$seq"$'\t'check$'\t'"$ckey"$'\t'"$cpayload"
    [ "$(printf '%s\n' "$tail_row" | cut -f 2-)" = "$want" ] \
      || fail "appended row '$tail_row' is not the cleaned '$want'"
  done
}

# drain_and_record: present the queue, check it shows exactly the queued rows,
# and record the printed acknowledgement as "<cutoff> <generation>" in ACKS.
drain_and_record() {
  local out err presented want printed cutoff last
  out=$(mktemp "$CASE_DIR/drain.out.XXXXXX")
  err=$(mktemp "$CASE_DIR/drain.err.XXXXXX")
  FM_STATE_OVERRIDE="$STATE_DIR" "$DRAIN" > "$out" 2> "$err" || fail "drain failed: $(cat "$err")"
  presented=$(awk -F '\t' 'NF == 5' "$out" | cut -f 2-)
  want=$(queued_rows "$STATE_DIR")
  [ "$presented" = "$want" ] || fail "drain presented '$presented', queue holds '$want'"
  [ -n "$want" ] || return 0
  printed=$(sed -n 's/^WAKE_ACK_REQUIRED:.*--ack-through \([0-9][0-9]*\) --recovery-generation \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1 \2/p' "$err" | tail -1)
  [ -n "$printed" ] || fail "drain of a non-empty queue printed no acknowledgement"
  cutoff=${printed%% *}
  last=$(printf '%s\n' "$want" | tail -n 1)
  [ "$cutoff" = "${last%%$'\t'*}" ] || fail "drain printed cutoff $cutoff for a queue ending at '$last'"
  ACKS+=("$printed")
}

# acknowledge <cutoff> <generation>: run the acknowledgement and check it
# removed exactly the rows at or below the cutoff, leaving the rest intact.
acknowledge() {
  local cutoff=$1 generation=$2 before after want err
  err=$(mktemp "$CASE_DIR/ack.err.XXXXXX")
  before=$(queued_rows "$STATE_DIR")
  FM_STATE_OVERRIDE="$STATE_DIR" "$DRAIN" --ack-through "$cutoff" --recovery-generation "$generation" \
    > /dev/null 2> "$err" || fail "acknowledgement through $cutoff failed: $(cat "$err")"
  after=$(queued_rows "$STATE_DIR")
  want=$(printf '%s' "$before" | awk -F '\t' -v cutoff="$cutoff" 'NF && $1 > cutoff')
  [ "$after" = "$want" ] \
    || fail "acknowledgement through $cutoff left '$after', want only the rows above it: '$want'"
}

# One case is one to three rounds. A round appends rows, presents them, may
# append more that arrive after presentation, acknowledges either the cutoff
# just printed or an earlier one (a stale or replayed acknowledgement), and
# may then replay the acknowledgement it just ran.
prop_append_drain_ack() {
  local rounds count pick ack
  CASE_DIR=$(mktemp -d "$TMP_ROOT/case.XXXXXX")
  STATE_DIR="$CASE_DIR/state"
  mkdir -p "$STATE_DIR"
  SERIAL=0
  MAX_ISSUED=0
  ACKS=()
  fm_prop_int rounds 3
  rounds=$((rounds + 1))
  while [ "$rounds" -gt 0 ]; do
    rounds=$((rounds - 1))
    fm_prop_int count 4
    append_rows "$count"
    drain_and_record
    [ "${#ACKS[@]}" -gt 0 ] || continue
    if fm_prop_chance 50; then
      fm_prop_int count 3
      append_rows "$((count + 1))"
    fi
    if fm_prop_chance 70; then
      pick=$((${#ACKS[@]} - 1))
    else
      fm_prop_int pick "${#ACKS[@]}"
    fi
    ack=${ACKS[$pick]}
    acknowledge "${ack%% *}" "${ack#* }"
    if fm_prop_chance 40; then
      acknowledge "${ack%% *}" "${ack#* }"
    fi
  done
}

test_append_drain_ack() {
  fm_prop_check prop_append_drain_ack 3
  pass "appends issue rising cleaned rows; drains present them; acks remove exactly through their cutoff"
}

fm_test_run test_append_drain_ack
