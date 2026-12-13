#!/usr/bin/env bash
# fm-lint-nonshell.sh - owner of firstmate's lint and type check for non-shell code.
#
# Checks every non-shell source file git lists in the repository (tracked, plus
# untracked files that are not ignored):
#   - JavaScript and TypeScript (*.js *.mjs *.cjs *.ts *.tsx *.mts *.cts):
#     syntax, through the pinned TypeScript parser.
#   - Python (*.py): syntax, compiled in memory by python3 (no bytecode written).
#   - Runtime JavaScript (bin/*.mjs and .opencode/plugins/**/*.js, which hold
#     the cd and arm command policies behind the pre-tool guards): a pinned,
#     no-emit TypeScript --checkJs type check against Node's types, which also
#     rejects unreachable code, unused labels, and switch fallthrough.
# The .pi/extensions TypeScript keeps its strict dual-SDK check in
# tests/fm-pi-primary-types.test.sh. Other TypeScript compiles against harness
# types this repository does not carry, so it gets the syntax check only.
# A JSDoc annotation fixes a false positive; a file that cannot be typed
# leaves the type-check set only with a reason in this header.
#
# Installs the pinned TypeScript and @types/node with npm into a temporary
# directory on every run (npm's cache keeps repeat runs fast) and never uses a
# global tsc. Runs every check, prints each tool's diagnostics, then exits 1 if
# any check failed. CI and the no-mistakes lint step both run this owner.
#
# Usage:
#   fm-lint-nonshell.sh                 check this repository
#   fm-lint-nonshell.sh --root <dir>    check the git repository at <dir>
#   fm-lint-nonshell.sh --required-version
#   fm-lint-nonshell.sh --help
#
# Exit status: 0 clean, 1 findings, 2 usage error, 127 missing prerequisite.
set -eu

REQUIRED_TYPESCRIPT=5.9.3
REQUIRED_NODE_TYPES=24.19.5
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$SELF_DIR/fm-lint-nonshell.sh"
ROOT="$(cd "$SELF_DIR/.." && pwd)"

fm_lint_nonshell_usage() {
  sed -n '2,30{s/^# \{0,1\}//;p;}' "$SELF"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --required-version)
      printf 'typescript@%s @types/node@%s\n' "$REQUIRED_TYPESCRIPT" "$REQUIRED_NODE_TYPES"
      exit 0
      ;;
    --root)
      [ "$#" -ge 2 ] || {
        printf 'fm-lint-nonshell.sh: --root requires a directory.\n' >&2
        exit 2
      }
      ROOT=$(cd "$2" 2>/dev/null && pwd) || {
        printf 'fm-lint-nonshell.sh: --root is not a directory: %s\n' "$2" >&2
        exit 2
      }
      shift 2
      ;;
    -h|--help)
      fm_lint_nonshell_usage
      exit 0
      ;;
    *)
      printf 'fm-lint-nonshell.sh: unknown argument: %s\n' "$1" >&2
      fm_lint_nonshell_usage >&2
      exit 2
      ;;
  esac
done

for tool in git node npm; do
  command -v "$tool" >/dev/null 2>&1 || {
    printf 'fm-lint-nonshell.sh: prerequisite not found: %s\n' "$tool" >&2
    exit 127
  }
done

git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
  printf 'fm-lint-nonshell.sh: not a git repository: %s\n' "$ROOT" >&2
  exit 2
}

# Files git lists that still exist on disk, NUL-separated, relative to ROOT.
fm_lint_nonshell_files() {
  git -C "$ROOT" ls-files -z --cached --others --exclude-standard -- "$@" \
    | while IFS= read -r -d '' path; do
        [ -f "$ROOT/$path" ] && printf '%s\0' "$path"
      done
}

SCRIPT_FILES=()
while IFS= read -r -d '' path; do SCRIPT_FILES+=("$path"); done \
  < <(fm_lint_nonshell_files '*.js' '*.mjs' '*.cjs' '*.ts' '*.tsx' '*.mts' '*.cts')
PYTHON_FILES=()
while IFS= read -r -d '' path; do PYTHON_FILES+=("$path"); done \
  < <(fm_lint_nonshell_files '*.py')
TYPED_FILES=()
while IFS= read -r -d '' path; do TYPED_FILES+=("$path"); done \
  < <(fm_lint_nonshell_files 'bin/*.mjs' '.opencode/plugins/*.js')

if [ "${#PYTHON_FILES[@]}" -gt 0 ] && ! command -v python3 >/dev/null 2>&1; then
  printf 'fm-lint-nonshell.sh: prerequisite not found: python3\n' >&2
  exit 127
fi

DEPS=$(mktemp -d "${TMPDIR:-/tmp}/fm-lint-nonshell.XXXXXX")
trap 'rm -rf "$DEPS"' EXIT

if ! (cd "$DEPS" && printf '{"private":true}\n' > package.json \
  && npm install --ignore-scripts --no-audit --no-fund --save-exact --prefer-offline \
    --loglevel=error "typescript@$REQUIRED_TYPESCRIPT" "@types/node@$REQUIRED_NODE_TYPES" >/dev/null); then
  printf 'fm-lint-nonshell.sh: cannot install typescript@%s and @types/node@%s with npm.\n' \
    "$REQUIRED_TYPESCRIPT" "$REQUIRED_NODE_TYPES" >&2
  exit 127
fi
TSC="$DEPS/node_modules/typescript/bin/tsc"
installed=$(node "$TSC" --version)
[ "$installed" = "Version $REQUIRED_TYPESCRIPT" ] || {
  printf 'fm-lint-nonshell.sh: npm installed TypeScript "%s", not the pinned %s.\n' \
    "$installed" "$REQUIRED_TYPESCRIPT" >&2
  exit 127
}

FAILED=()

if [ "${#SCRIPT_FILES[@]}" -gt 0 ]; then
  # Syntax only: noResolve and noLib keep imports and globals out of the verdict.
  # shellcheck disable=SC2016 # JavaScript, not the shell, reads these strings.
  if ! (cd "$ROOT" && NODE_PATH="$DEPS/node_modules" node -e '
    const ts = require("typescript");
    const program = ts.createProgram(process.argv.slice(1), {
      allowJs: true, jsx: ts.JsxEmit.Preserve, noEmit: true,
      noLib: true, noResolve: true, types: [],
    });
    const diagnostics = program.getSyntacticDiagnostics();
    if (diagnostics.length === 0) process.exit(0);
    process.stdout.write(ts.formatDiagnostics(diagnostics, {
      getCanonicalFileName: (name) => name,
      getCurrentDirectory: () => process.cwd(),
      getNewLine: () => "\n",
    }));
    process.exit(1);
  ' "${SCRIPT_FILES[@]}"); then
    FAILED+=("JavaScript/TypeScript syntax")
  fi
fi

if [ "${#PYTHON_FILES[@]}" -gt 0 ]; then
  if ! (cd "$ROOT" && python3 -B -c '
import sys
failed = False
for path in sys.argv[1:]:
    try:
        with open(path, "rb") as handle:
            compile(handle.read(), path, "exec", dont_inherit=True)
    except (SyntaxError, ValueError) as error:
        line = getattr(error, "lineno", None)
        location = f"{path}:{line}" if line else path
        message = getattr(error, "msg", None) or str(error)
        print(f"{location}: {type(error).__name__}: {message}")
        failed = True
sys.exit(1 if failed else 0)
' "${PYTHON_FILES[@]}"); then
    FAILED+=("Python syntax")
  fi
fi

if [ "${#TYPED_FILES[@]}" -gt 0 ]; then
  if ! (cd "$ROOT" && node "$TSC" --pretty false --noEmit --allowJs --checkJs \
    --target es2022 --module nodenext --moduleResolution nodenext \
    --types node --typeRoots "$DEPS/node_modules/@types" --skipLibCheck \
    --allowUnreachableCode false --allowUnusedLabels false --noFallthroughCasesInSwitch \
    "${TYPED_FILES[@]}"); then
    FAILED+=("runtime JavaScript type check")
  fi
fi

if [ "${#FAILED[@]}" -gt 0 ]; then
  printf 'fm-lint-nonshell.sh: failed: %s\n' "$(IFS=,; printf '%s' "${FAILED[*]}" | sed 's/,/, /g')" >&2
  exit 1
fi
printf 'fm-lint-nonshell.sh: ok (%d JavaScript/TypeScript, %d Python, %d type-checked)\n' \
  "${#SCRIPT_FILES[@]}" "${#PYTHON_FILES[@]}" "${#TYPED_FILES[@]}"
