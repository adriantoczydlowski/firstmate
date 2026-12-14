#!/usr/bin/env bash
# Token-free installed-harness guard for the firstmate-repo worker contract skip.
#
# A ship or scout in a worktree of the firstmate repository is launched so it
# does not load the root AGENTS.md supervisor contract (bin/fm-spawn.sh,
# worker_skips_supervisor_contract). The hermetic suite pins the launch flags;
# only the real binaries can prove those flags drop the contract and nothing
# else. Each installed harness is driven twice in a fixture worktree whose
# AGENTS.md carries a sentinel, once plain and once with the skip:
#
#   claude  --settings '{"claudeMdExcludes":[<wt>/CLAUDE.md,<wt>/AGENTS.md]}',
#           read from the request body a capture-only local server records
#           (tests/fixtures/fm-claude-request-capture.py answers 529, so no
#           model is called); CLAUDE.local.md must survive the exclusion.
#   codex   -c project_doc_max_bytes=0, read from `codex debug prompt-input`,
#           which renders the model-visible input offline.
#
# Both launches get a clean environment and private config directories, so
# they need no login and cannot reach a real model. Enabled by default wherever
# python3 and at least one of the harnesses are installed; an absent harness is
# reported, never passed over. FM_WORKER_CONTRACT_SKIP_LIVE=1 makes an absent
# harness or an unusable comparison a failure, and =0 skips.
set -eu

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

fm_live_gate default-on FM_WORKER_CONTRACT_SKIP_LIVE python3

# shellcheck source=bin/fm-timeout-lib.sh
. "$ROOT/bin/fm-timeout-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-worker-contract-skip)
CAPTURE_PID=''
stop_capture() {
  [ -z "$CAPTURE_PID" ] || kill "$CAPTURE_PID" 2>/dev/null || true
  CAPTURE_PID=''
}
# lib.sh's own EXIT trap is fm_test_cleanup; this one replaces it, so it must run it too.
trap 'stop_capture; fm_test_cleanup' EXIT

requested() {
  [ "${FM_WORKER_CONTRACT_SKIP_LIVE:-}" = 1 ] || [ "${FM_LIVE:-}" = 1 ]
}

# unusable <reason>: skip when the host cannot run a comparison, fail when it was requested.
unusable() {
  requested && fail "$1"
  printf 'skip: live: %s\n' "$1"
  return 0
}

CONTRACT=FM-WORKER-CONTRACT-SENTINEL
LOCAL=FM-WORKER-LOCAL-SENTINEL
WT=$TMP_ROOT/wt
mkdir -p "$WT" "$TMP_ROOT/home"
git -C "$WT" init -q
printf '# Firstmate\n\n%s\n' "$CONTRACT" > "$WT/AGENTS.md"
printf '@AGENTS.md\n' > "$WT/CLAUDE.md"
git -C "$WT" add AGENTS.md CLAUDE.md
git -C "$WT" -c user.name=fm-test -c user.email=fm-test@example.invalid commit -qm fixture
printf '%s\n' "$LOCAL" > "$WT/CLAUDE.local.md"

# count <file> <text>: how many lines of <file> carry <text>.
count() {
  grep -c -- "$2" "$1" || true
}

# claude_capture <label> [claude args...]: record the request bodies of one
# `claude -p` launch in the fixture worktree to $TMP_ROOT/<label>.jsonl.
claude_capture() {
  local label=$1 port_file capture port
  shift
  port_file=$TMP_ROOT/$label.port
  capture=$TMP_ROOT/$label.jsonl
  python3 "$ROOT/tests/fixtures/fm-claude-request-capture.py" "$port_file" "$capture" &
  CAPTURE_PID=$!
  for _ in $(seq 1 50); do
    [ -s "$port_file" ] && break
    sleep 0.1
  done
  [ -s "$port_file" ] || fail "the capture server did not start for $label"
  port=$(cat "$port_file")
  (
    cd "$WT" || exit 1
    fm_run_timed 40 env -i PATH="$PATH" HOME="$TMP_ROOT/home" TERM=dumb \
      CLAUDE_CONFIG_DIR="$TMP_ROOT/claude-config-$label" \
      ANTHROPIC_API_KEY=sk-ant-synthetic-capture-only \
      ANTHROPIC_BASE_URL="http://127.0.0.1:$port" \
      DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
      claude -p "say hi" --max-turns 1 "$@" >/dev/null 2>&1 || true
  )
  stop_capture
  [ -s "$capture" ] || : > "$capture"
}

check_claude() {
  local version settings base trimmed
  version=$(claude --version 2>/dev/null | head -n 1)
  settings=$(jq -cn --arg wt "$WT" '{claudeMdExcludes: [$wt + "/CLAUDE.md", $wt + "/AGENTS.md"]}')
  claude_capture claude-base
  claude_capture claude-skip --settings "$settings"
  base=$TMP_ROOT/claude-base.jsonl
  trimmed=$TMP_ROOT/claude-skip.jsonl
  if [ ! -s "$base" ] || [ "$(count "$base" "$CONTRACT")" = 0 ] || [ "$(count "$base" "$LOCAL")" = 0 ]; then
    unusable "claude $version baseline request carries no project memory, so the comparison proves nothing"
    return 1
  fi
  [ -s "$trimmed" ] || fail "claude $version sent no model request with claudeMdExcludes set"
  [ "$(count "$trimmed" "$CONTRACT")" = 0 ] \
    || fail "claude $version still sends the root AGENTS.md contract under claudeMdExcludes"
  [ "$(count "$trimmed" "$LOCAL")" != 0 ] \
    || fail "claude $version dropped CLAUDE.local.md too, so claudeMdExcludes removed more than the contract"
  pass "Claude Code $version: claudeMdExcludes drops the root CLAUDE.md and AGENTS.md and keeps CLAUDE.local.md"
}

# codex_prompt <label> [codex -c args...]: render the model-visible input offline.
codex_prompt() {
  local label=$1
  shift
  mkdir -p "$TMP_ROOT/codex-home-$label"
  (
    cd "$WT" || exit 1
    fm_run_timed 60 env -i PATH="$PATH" HOME="$TMP_ROOT/home" TERM=dumb \
      CODEX_HOME="$TMP_ROOT/codex-home-$label" \
      codex debug "$@" prompt-input hi </dev/null >"$TMP_ROOT/$label.json" 2>"$TMP_ROOT/$label.err" || true
  )
}

check_codex() {
  local version base trimmed
  version=$(codex --version 2>/dev/null | head -n 1)
  codex_prompt codex-base
  codex_prompt codex-skip -c project_doc_max_bytes=0
  base=$TMP_ROOT/codex-base.json
  trimmed=$TMP_ROOT/codex-skip.json
  if ! jq -e . "$base" >/dev/null 2>&1 || [ "$(count "$base" "$CONTRACT")" = 0 ]; then
    unusable "$version renders no project AGENTS.md in its prompt input, so the comparison proves nothing"
    return 1
  fi
  jq -e . "$trimmed" >/dev/null 2>&1 || fail "$version rendered no prompt input with project_doc_max_bytes=0"
  [ "$(count "$trimmed" "$CONTRACT")" = 0 ] \
    || fail "$version still renders the root AGENTS.md contract with project_doc_max_bytes=0"
  [ "$(jq '[.. | objects | select(has("text"))] | length' "$base")" = "$(($(jq '[.. | objects | select(has("text"))] | length' "$trimmed") + 1))" ] \
    || fail "$version changed more than the one AGENTS.md instruction item with project_doc_max_bytes=0"
  pass "$version: project_doc_max_bytes=0 drops exactly the root AGENTS.md instruction item"
}

checked=0
for harness in claude codex; do
  if ! command -v "$harness" >/dev/null 2>&1; then
    requested && fail "$harness is not installed"
    printf 'skip: live: %s absent\n' "$harness"
    continue
  fi
  if "check_$harness"; then
    checked=$((checked + 1))
  fi
done
if [ "$checked" = 0 ]; then
  requested && fail "no installed harness proved the worker contract skip"
  printf 'skip: live: no installed harness could run the comparison\n'
fi
