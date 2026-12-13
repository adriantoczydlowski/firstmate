#!/usr/bin/env bash
# Non-shell lint and type check owned by bin/fm-lint-nonshell.sh.
#
# Proves, against fixture repositories, that broken JavaScript, TypeScript,
# and Python syntax and a type error in the runtime JavaScript each fail the
# check with the file named, that type checking stays scoped to the runtime
# JavaScript, and that this repository's own non-shell code passes.
# Needs git, node, npm, and python3; npm may fetch the pinned compiler.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

LINT="$ROOT/bin/fm-lint-nonshell.sh"

for tool in git node npm python3; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "not ok - non-shell lint prerequisite not found: $tool" >&2
    exit 1
  }
done

# fm_nonshell_fixture <dir>: a git repository whose tracked non-shell files
# are all valid, including one runtime policy module and one plugin.
fm_nonshell_fixture() {
  local dir=$1
  mkdir -p "$dir/bin" "$dir/.opencode/plugins/lib" "$dir/mod/hooks" "$dir/tests"
  cat > "$dir/bin/policy.mjs" <<'JS'
import { realpathSync } from "node:fs";
/** @param {string} path */
export function decide(path) {
  return realpathSync(path).length > 0 ? "allow" : "deny";
}
JS
  cat > "$dir/.opencode/plugins/lib/helper.js" <<'JS'
export const helper = (value) => String(value).trim();
JS
  cat > "$dir/mod/hooks/register.tsx" <<'TS'
import type { Engine } from "engine-types-not-in-this-repo";
export default (engine: Engine) => <panel title={engine.name} />;
TS
  cat > "$dir/tests/tool.py" <<'PY'
def main() -> int:
    return 0
PY
  printf 'ignored/\n' > "$dir/.gitignore"
  mkdir -p "$dir/ignored"
  printf 'def broken(:\n' > "$dir/ignored/scratch.py"
  git -C "$dir" init -q
  git -C "$dir" add -A
}

test_clean_fixture_passes() {
  local tmp out rc
  tmp=$(fm_test_tmproot fm-lint-nonshell-ok)
  fm_nonshell_fixture "$tmp"
  out=$("$LINT" --root "$tmp" 2>&1) && rc=0 || rc=$?
  expect_code 0 "$rc" "valid non-shell fixture"$'\n'"$out"
  assert_contains "$out" "fm-lint-nonshell.sh: ok" "clean run did not report ok"
  assert_contains "$out" "1 Python" "the ignored Python file was counted"
  pass "valid JS, TSX, and Python pass; ignored files and unresolved harness imports do not fail"
}

test_each_defect_fails_with_file_named() {
  local tmp out rc
  tmp=$(fm_test_tmproot fm-lint-nonshell-bad)
  fm_nonshell_fixture "$tmp"
  printf 'export const broken = ;\n' > "$tmp/tests/broken.js"
  printf 'export default () => <panel title= />;\n' > "$tmp/mod/hooks/register.tsx"
  printf 'def broken(:\n    pass\n' > "$tmp/tests/tool.py"
  cat > "$tmp/bin/policy.mjs" <<'JS'
/** @param {string} path */
export function decide(path) {
  return path.lenght > 0 ? "allow" : "deny";
}
JS
  cat > "$tmp/bin/guard.mjs" <<'JS'
export function guard() {
  return "deny";
  console.log("unreachable");
}
JS
  # Untracked but not ignored: a new file is checked before it is committed.
  printf 'x = (\n' > "$tmp/tests/new_tool.py"
  # Outside the type-checked set, a type error is not a finding.
  printf 'export const n = "x".nope;\n' > "$tmp/tests/fixture.mjs"
  git -C "$tmp" add bin mod tests/broken.js tests/tool.py tests/fixture.mjs
  out=$("$LINT" --root "$tmp" 2>&1) && rc=0 || rc=$?
  expect_code 1 "$rc" "defective fixture"$'\n'"$out"
  assert_contains "$out" "tests/broken.js" "JavaScript syntax error not reported"
  assert_contains "$out" "mod/hooks/register.tsx" "TSX syntax error not reported"
  assert_contains "$out" "tests/tool.py:1" "Python syntax error not reported"
  assert_contains "$out" "tests/new_tool.py" "untracked Python file was not checked"
  assert_contains "$out" "bin/policy.mjs" "policy type error not reported"
  assert_contains "$out" "lenght" "policy type error did not name the bad property"
  assert_contains "$out" "bin/guard.mjs" "unreachable code in a policy not reported"
  assert_not_contains "$out" "tests/fixture.mjs" "type check reached outside the runtime JavaScript"
  assert_contains "$out" "failed: JavaScript/TypeScript syntax, Python syntax, runtime JavaScript type check" \
    "summary did not name every failed check"
  pass "syntax errors in JS, TSX, and Python and policy type errors each fail with the file named"
}

test_repository_passes() {
  local out rc
  out=$("$LINT" 2>&1) && rc=0 || rc=$?
  expect_code 0 "$rc" "this repository's non-shell code"$'\n'"$out"
  pass "this repository's non-shell code passes the lint and type check"
}

test_missing_python_fails_closed() {
  local tmp fakebin out rc tool
  tmp=$(fm_test_tmproot fm-lint-nonshell-nopy)
  fm_nonshell_fixture "$tmp/repo"
  fakebin="$tmp/bin"
  mkdir -p "$fakebin"
  for tool in dirname git node npm; do
    ln -s "$(command -v "$tool")" "$fakebin/$tool"
  done
  out=$(PATH="$fakebin" "$BASH" "$LINT" --root "$tmp/repo" 2>&1) && rc=0 || rc=$?
  expect_code 127 "$rc" "Python files without python3"$'\n'"$out"
  assert_contains "$out" "prerequisite not found: python3" "missing python3 was not named"
  pass "Python files without python3 refuse instead of passing unchecked"
}

test_usage_errors() {
  local out rc
  out=$("$LINT" --root /nonexistent/fm-lint-nonshell 2>&1) && rc=0 || rc=$?
  expect_code 2 "$rc" "missing --root directory"
  out=$("$LINT" --bogus 2>&1) && rc=0 || rc=$?
  expect_code 2 "$rc" "unknown argument"
  assert_contains "$out" "unknown argument: --bogus" "unknown argument was not named"
  pass "a missing --root directory and an unknown argument are usage errors"
}

fm_test_run test_usage_errors test_missing_python_fails_closed test_clean_fixture_passes \
  test_each_defect_fails_with_file_named test_repository_passes
