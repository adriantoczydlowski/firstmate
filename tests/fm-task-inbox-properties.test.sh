#!/usr/bin/env bash
# tests/fm-task-inbox-properties.test.sh - property-based checks of the steering
# inbox record format owned by bin/fm-task-inbox-lib.sh. Generated message texts
# mix newlines, carriage returns, header-shaped lines (--, schema=,
# body-terminator=1, delivery=fire-and-forget), multibyte and invalid UTF-8
# bytes, and zero to three trailing newlines, including the empty text. The
# properties: any text written comes back byte for byte from the record reader,
# with the delivery mode it was written with; and over generated runs of plain
# writes, idempotent writes, and acknowledgements, a sequence number is never
# reused, an idempotent write lands on an existing record exactly when one with
# the same body and mode exists, and a plain write always adds a record.
# Example cases live in tests/fm-task-inbox.test.sh; tests/lib.sh owns the
# generator and how to replay a falsified case.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=bin/fm-task-inbox-lib.sh
. "$ROOT/bin/fm-task-inbox-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-task-inbox-properties-tests)

TEXT_ATOMS=(a b z 0 ' ' $'\t' $'\r' "\\" '%s' "\$x" '*' $'\n' $'\n' $'\n' -- $'\n--\n'
  'schema=fm-task-inbox.v1' 'body-terminator=1' $'\nbody-terminator=1\n'
  'delivery=fire-and-forget' 'at=2026-12-13T10:30:00Z' $'\xc3\xa9' $'\xe2\x9c\x93' $'\xff'
  '[key=k]' 'needs-decision: x')

gen_text() {  # <out-var>
  local body trail
  fm_prop_string body 12 "${TEXT_ATOMS[@]}"
  fm_prop_pick trail '' '' $'\n' $'\n\n' $'\n\n\n'
  printf -v "$1" '%s%s' "$body" "$trail"
}

# assert_record <record> <text> <mode>: the reader returns exactly <text>, and
# the record carries <mode>.
assert_record() {
  local rec=$1 text=$2 mode=$3 dir
  dir=${rec%/*}
  printf '%s' "$text" > "$dir/../want.bin"
  fm_task_inbox_body "$rec" > "$dir/../got.bin" || fail "reader refused record $rec"
  cmp -s "$dir/../want.bin" "$dir/../got.bin" \
    || fail "record $rec read back as $(od -c "$dir/../got.bin" | head -5), want $(od -c "$dir/../want.bin" | head -5)"
  if [ "$mode" = fire-and-forget ]; then
    fm_task_inbox_is_fire_and_forget "$rec" || fail "fire-and-forget record $rec lost its mode"
  else
    ! fm_task_inbox_is_fire_and_forget "$rec" || fail "ordinary record $rec read as fire-and-forget"
  fi
}

prop_record_round_trip() {
  local state text mode rec
  state=$(mktemp -d "$TMP_ROOT/round-trip.XXXXXX")
  gen_text text
  fm_prop_pick mode '' fire-and-forget
  rec=$(fm_task_inbox_write "$state" t "$text" "$mode") || fail "write failed"
  assert_record "$rec" "$text" "$mode"
}

# The model: one "<seq>\t<mode>\t<pool-index>" line per record written, with an
# ordinary record's empty mode spelled "ordinary" so a TAB split keeps the
# field. Every record stays on disk, pending or under handled/, for the run.
prop_sequences_and_dedup() {
  local state dir pool=() i n op idx mode rec seq max=0 want_existing found m_mode m_idx
  local -a pending=()
  local model=''
  state=$(mktemp -d "$TMP_ROOT/seq.XXXXXX")
  dir=$(fm_task_inbox_dir "$state" t)
  # A small text pool, so idempotent writes meet their duplicates. The pool
  # always holds a pair that differs only by a trailing newline.
  gen_text 'pool[0]'
  pool[1]="${pool[0]}"$'\n'
  gen_text 'pool[2]'
  pool[3]=''
  fm_prop_int n 12
  n=$((n + 2))
  i=0
  while [ "$i" -lt "$n" ]; do
    i=$((i + 1))
    fm_prop_pick op write idempotent idempotent ack
    if [ "$op" = ack ]; then
      [ "${#pending[@]}" -gt 0 ] || continue
      fm_prop_int idx "${#pending[@]}"
      mv "${pending[$idx]}" "$dir/handled/" || fail "acknowledgement move failed"
      pending=("${pending[@]:0:$idx}" "${pending[@]:$((idx + 1))}")
      continue
    fi
    fm_prop_int idx 4
    fm_prop_pick mode '' fire-and-forget
    # Pool entries can hold equal texts, so the model compares texts rather
    # than pool positions.
    want_existing=0
    while IFS=$'\t' read -r _ m_mode m_idx; do
      [ -n "$m_idx" ] || continue
      [ "$m_mode" = "${mode:-ordinary}" ] && [ "${pool[$m_idx]}" = "${pool[$idx]}" ] && want_existing=1
    done <<EOF
$model
EOF
    if [ "$op" = write ]; then
      rec=$(fm_task_inbox_write "$state" t "${pool[$idx]}" "$mode") || fail "write failed"
    else
      rec=$(fm_task_inbox_write_idempotent "$state" t "${pool[$idx]}" "$mode") || fail "idempotent write failed"
    fi
    assert_record "$rec" "${pool[$idx]}" "$mode"
    seq=$(fm_task_inbox_seq_of "${rec##*/}") || fail "record name ${rec##*/} is not a sequence"
    if [ "$op" = idempotent ] && [ "$want_existing" -eq 1 ]; then
      [ "$seq" -le "$max" ] || fail "idempotent write of an existing body and mode added record $rec"
      continue
    fi
    [ "$seq" -eq $((max + 1)) ] \
      || fail "$op write took sequence $seq after $max (reused or skipped; existing=$want_existing)"
    max=$seq
    model="$model$seq"$'\t'"${mode:-ordinary}"$'\t'"$idx"$'\n'
    pending+=("$rec")
  done
  found=0
  for rec in "$dir"/*.msg "$dir"/handled/*.msg; do
    [ -e "$rec" ] && found=$((found + 1))
  done
  [ "$found" -eq "$max" ] || fail "$found records on disk after $max sequence(s) were issued"
}

test_record_round_trip() {
  fm_prop_check prop_record_round_trip 120
  pass "every generated text round-trips byte for byte with its delivery mode"
}

test_sequences_and_dedup() {
  fm_prop_check prop_sequences_and_dedup 25
  pass "sequences are never reused, idempotent writes dedup exactly on body and mode"
}

fm_test_run \
  test_record_round_trip \
  test_sequences_and_dedup
