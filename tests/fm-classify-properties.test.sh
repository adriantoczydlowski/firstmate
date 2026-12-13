#!/usr/bin/env bash
# tests/fm-classify-properties.test.sh - property-based checks of the status-line
# wire format read by bin/fm-classify-lib.sh. Generated lines vary the verb, the
# decision key and its two accepted positions, the note text (which mixes in
# colons, brackets, captain tokens, key and time tags, correlation tokens, and
# multibyte characters), a time stamp in every shape a worker writes, and an
# unbracketed correlation token. The properties: decoration never changes what
# a reader takes from a line; captain relevance follows the verb, never the
# note; an unrecognized prefix always surfaces and is never hidden behind an
# earlier recognized line; and the whole-file and incremental decision folds
# both equal a small reference model of the open/close rule over generated
# logs. Example cases for each rule live in tests/fm-classify-decision-key.test.sh
# and tests/fm-classify-corr-token.test.sh; tests/lib.sh owns the generator and
# how to replay a falsified case.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=bin/fm-classify-lib.sh
. "$ROOT/bin/fm-classify-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-classify-properties-tests)
TAB=$'\t'

RECOGNIZED_VERBS='working needs-decision blocked done failed paused resolved captain-held note'

# Note atoms never hold a tab or newline: a status line is one line, and the
# fold's output is tab-separated.
NOTE_ATOMS=(x y 42 ' ' '  ' : :: '[' ']' '=' - . "\\" '$' '*' '?' "'" '"' '%s'
  merged 'PR ready' 'checks green' 'ready in branch' 'done:' 'blocked:'
  'needs-decision:' '[key=zz]' '[key=a]' '[at=10:30]' '[at=1797000000]'
  'corr=0123456789abcdef' 'https://host/p' '10:30' $'\xc3\xa9' $'\xe2\x9c\x93')
SLUG_ATOMS=(a b c 0 1 9 . _ -)

# gen_note <out-var>: note text whose first byte is not whitespace and that
# does not open with a key token, so the expected note is exactly the bytes.
gen_note() {
  local tail
  fm_prop_string tail 8 "${NOTE_ATOMS[@]}"
  printf -v "$1" 'n%s' "$tail"
}

gen_slug() {
  local tail
  fm_prop_string tail 6 "${SLUG_ATOMS[@]}"
  printf -v "$1" 'k%s' "$tail"
}

gen_time_tag() {
  local epoch
  fm_prop_int epoch 2000000000
  fm_prop_pick "$1" "[at=$epoch]" '[at=<epoch>]' '[at=10:30]' '[at=2026-12-13T10:30Z]' '[at=]'
}

# build_line <verb> <key-form> <key> <note> <decoration>, setting G_LINE.
# key-form is none, head (documented position, before the colon), or note
# (complete token at the head of the note). decoration is plain, stamped
# (the production stamper), tag-first or tag-last (a worker-written time tag
# before or after the key tag), or corr (an unbracketed correlation token).
build_line() {
  local verb=$1 form=$2 key=$3 note=$4 deco=$5 tag head ktag='' body
  case "$form" in
    head) ktag=" [key=$key]" ;;
  esac
  body=" $note"
  [ "$form" != note ] || body=" [key=$key] $note"
  head=$verb
  case "$deco" in
    plain|stamped) head="$verb$ktag" ;;
    tag-first) gen_time_tag tag; head="$verb $tag$ktag" ;;
    tag-last) gen_time_tag tag; head="$verb$ktag $tag" ;;
    corr) head="$verb corr=0123456789abcdef$ktag" ;;
  esac
  if [ "$deco" = stamped ]; then
    G_LINE=$(status_stamp_line "$head:$body")
  else
    G_LINE="$head:$body"
  fi
}

# gen_line: draw a recognized verb plus key, note, and decoration; set G_VERB,
# G_KEY (the effective key, "default" when keyless), G_NOTE, and G_LINE.
gen_line() {  # [<verb-choice>...]
  local form deco slug
  if [ "$#" -gt 0 ]; then
    fm_prop_pick G_VERB "$@"
  else
    # shellcheck disable=SC2086 # Word splitting of the verb list is intended.
    fm_prop_pick G_VERB $RECOGNIZED_VERBS
  fi
  fm_prop_pick form none head note
  fm_prop_pick deco plain stamped tag-first tag-last corr
  gen_note G_NOTE
  if [ "$form" = none ]; then
    G_KEY=default
    slug=
  else
    gen_slug slug
    G_KEY=$slug
  fi
  build_line "$G_VERB" "$form" "$slug" "$G_NOTE" "$deco"
}

is_terminal() {
  case "$1" in done|needs-decision|blocked|failed) return 0 ;; esac
  return 1
}

prop_readers_ignore_decoration() {
  local verb note
  gen_line
  status_line_verb "$G_LINE" verb
  [ "$verb" = "$G_VERB" ] || fail "verb of '$G_LINE' read as '$verb', want '$G_VERB'"
  status_line_note "$G_LINE" note
  [ "$note" = "$G_NOTE" ] || fail "note of '$G_LINE' read as '$note', want '$G_NOTE'"
  ! status_prefix_unrecognized "$G_LINE" || fail "recognized line '$G_LINE' read as an unrecognized prefix"
  if [ "$G_VERB" = paused ]; then
    status_is_paused "$G_LINE" || fail "'$G_LINE' not read as paused"
  else
    ! status_is_paused "$G_LINE" || fail "'$G_LINE' read as paused"
  fi
  if is_terminal "$G_VERB"; then
    status_is_terminal_verb "$G_LINE" || fail "'$G_LINE' not read as terminal"
  else
    ! status_is_terminal_verb "$G_LINE" || fail "'$G_LINE' read as terminal"
  fi
}

prop_captain_relevance_follows_the_verb() {
  gen_line working paused resolved captain-held 'done' needs-decision blocked failed
  if is_terminal "$G_VERB"; then
    status_is_captain_relevant "$G_LINE" || fail "terminal line '$G_LINE' not captain-relevant"
  else
    ! status_is_captain_relevant "$G_LINE" \
      || fail "nonterminal line '$G_LINE' became captain-relevant from its note"
  fi
}

prop_unrecognized_prefix_surfaces() {
  local word note tag line dir f last
  # The leading q keeps the word off every recognized verb.
  fm_prop_string word 9 a b c d e k p r s t z -
  word="q$word"
  gen_note note
  if fm_prop_chance 50; then
    gen_time_tag tag
    line="$word $tag: $note"
  else
    line="$word: $note"
  fi
  status_prefix_unrecognized "$line" || fail "'$line' not read as an unrecognized prefix"
  status_is_captain_relevant "$line" || fail "unrecognized prefix '$line' not surfaced"
  dir=$(mktemp -d "$TMP_ROOT/unrecognized.XXXXXX")
  f="$dir/t.status"
  gen_line
  printf '%s\n%s\n' "$G_LINE" "$line" > "$f"
  last=$(last_status_line "$f")
  [ "$last" = "$line" ] \
    || fail "unrecognized declaration hidden behind earlier '$G_LINE': latest read as '$last'"
}

# Reference model of the decision fold: needs-decision and blocked open their
# key (moving it to most-recently-opened), resolved and captain-held close it,
# a ship's or scout's done or failed clears every record, and every other
# verb leaves the set alone. MODEL_OPEN holds "<key>\t<verb>\t<note>" lines.
model_apply() {  # <verb> <key> <note> <kind>
  local verb=$1 key=$2 note=$3 kind=$4 line kept=''
  case "$verb:$kind" in
    done:ship|done:scout|failed:ship|failed:scout) MODEL_OPEN=''; return 0 ;;
  esac
  case "$verb" in
    needs-decision|blocked|resolved|captain-held) ;;
    *) return 0 ;;
  esac
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in "$key$TAB"*) continue ;; esac
    kept="$kept$line"$'\n'
  done <<EOF
$MODEL_OPEN
EOF
  case "$verb" in
    needs-decision|blocked) kept="$kept$key$TAB$verb$TAB$note"$'\n' ;;
  esac
  MODEL_OPEN=$kept
}

# A small shared key pool so generated logs reopen, close, and interleave the
# same decisions instead of touching each key once.
gen_fold_line() {
  local form deco slug
  fm_prop_pick G_VERB needs-decision needs-decision blocked resolved resolved \
    captain-held working paused note 'done' failed
  fm_prop_pick form none head head note
  fm_prop_pick deco plain stamped tag-first tag-last corr
  gen_note G_NOTE
  if [ "$form" = none ]; then
    G_KEY=default
    slug=
  else
    fm_prop_pick slug alpha beta gamma
    G_KEY=$slug
  fi
  build_line "$G_VERB" "$form" "$slug" "$G_NOTE" "$deco"
}

prop_folds_match_the_model() {
  local kind dir f n i chunk full incr want
  fm_prop_pick kind ship scout secondmate
  dir=$(mktemp -d "$TMP_ROOT/fold.XXXXXX")
  f="$dir/t.status"
  printf 'kind=%s\n' "$kind" > "$dir/t.meta"
  : > "$f"
  MODEL_OPEN=''
  fm_prop_int n 24
  n=$((n + 1))
  i=0
  while [ "$i" -lt "$n" ]; do
    fm_prop_int chunk 4
    chunk=$((chunk + 1))
    while [ "$chunk" -gt 0 ] && [ "$i" -lt "$n" ]; do
      gen_fold_line
      printf '%s\n' "$G_LINE" >> "$f"
      model_apply "$G_VERB" "$G_KEY" "$G_NOTE" "$kind"
      chunk=$((chunk - 1))
      i=$((i + 1))
    done
    want=$(printf '%s' "$MODEL_OPEN")
    full=$(status_open_decisions "$f" "$kind")
    [ "$full" = "$want" ] \
      || fail "whole-file fold of $kind log $f after $i line(s) is '$full', model says '$want'"
    incr=$(status_open_decisions_incremental "$f")
    [ "$incr" = "$want" ] \
      || fail "incremental fold of $kind log $f after $i line(s) is '$incr', model says '$want'"
  done
}

test_readers_ignore_decoration() {
  fm_prop_check prop_readers_ignore_decoration 300
  pass "verb, note, pause, and terminal readers ignore stamps, key position, and correlation tokens"
}

test_captain_relevance_follows_the_verb() {
  fm_prop_check prop_captain_relevance_follows_the_verb 300
  pass "captain relevance follows the verb, never captain tokens in the note"
}

test_unrecognized_prefix_surfaces() {
  fm_prop_check prop_unrecognized_prefix_surfaces 150
  pass "an unrecognized status prefix surfaces and is never hidden behind an earlier line"
}

test_folds_match_the_model() {
  fm_prop_check prop_folds_match_the_model 60
  pass "whole-file and incremental decision folds equal the open/close model on generated logs"
}

fm_test_run \
  test_readers_ignore_decoration \
  test_captain_relevance_follows_the_verb \
  test_unrecognized_prefix_surfaces \
  test_folds_match_the_model
