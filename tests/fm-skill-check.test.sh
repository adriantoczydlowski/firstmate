#!/usr/bin/env bash
# Behavioral coverage for the skill metadata, description ceiling, and
# generated trigger-index check.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/bin/fm-skill-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-skill-check)

run_expect_failure() {  # <expected> <command...>
  local expected=$1 out rc=0
  shift
  out=$("$@" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "expected failure containing '$expected', got success: $out"
  assert_contains "$out" "$expected" "failure did not explain '$expected'"
}

write_skill() {  # <root> <name> <front-matter-body>
  mkdir -p "$1/.agents/skills/$2"
  printf -- '---\n%s\n---\n\n# %s\n' "$3" "$2" > "$1/.agents/skills/$2/SKILL.md"
}

valid_front_matter() {  # <name> <description-line> [user-invocable]
  printf 'name: %s\ndescription: %s\nuser-invocable: %s\nmetadata:\n  internal: true' \
    "$1" "$2" "${3:-false}"
}

make_repo() {  # <name> <max-bytes>
  local repo="$TMP_ROOT/$1"
  mkdir -p "$repo/docs" "$repo/.agents/skills"
  printf '{"version": 1, "skillDescriptionByteBudget": {"maxBytes": %s}}\n' "$2" \
    > "$repo/docs/documentation-audiences.json"
  write_skill "$repo" agent-skill-trigger-index \
    "$(valid_front_matter agent-skill-trigger-index 'Load only when auditing the index.')"
  printf '%s\n' '<!-- BEGIN GENERATED SKILL INDEX: bin/fm-skill-check.sh --write-index -->' \
    '<!-- END GENERATED SKILL INDEX -->' >> "$repo/.agents/skills/agent-skill-trigger-index/SKILL.md"
  write_skill "$repo" demo "$(printf 'name: demo\ndescription: >-\n  Demo skill.\n  Load before a demo runs.\nuser-invocable: true\nmetadata:\n  internal: true')"
  "$CHECK" --root "$repo" --write-index >/dev/null || fail "fixture index could not be generated"
  printf '%s\n' "$repo"
}

test_repository_skills_pass() {
  local out
  out=$("$CHECK") || fail "repository skill check failed: $out"
  assert_contains "$out" "fm-skill-check: ok skills=" "skill check did not report its skill count"
  assert_contains "$out" "description_ceiling=" "skill check did not report the description ceiling"
  pass "every repository skill has valid metadata, fits the description ceiling, and is indexed"
}

test_description_bytes_measure_folded_descriptions() {
  local repo bytes
  repo=$(make_repo measure 1000) || fail "fixture repository could not be built"
  # "Load only when auditing the index." (34) + "\n" + "Demo skill. Load before a demo runs." (36)
  bytes=$("$CHECK" --root "$repo" --description-bytes) || fail "description measurement failed"
  [ "$bytes" = 71 ] || fail "joined folded descriptions should be 71 bytes, got $bytes"
  pass "description bytes are the folded descriptions joined with one newline"
}

test_description_ceiling_fails_with_remediation() {
  local repo
  repo=$(make_repo ceiling 71) || fail "fixture repository could not be built"
  "$CHECK" --root "$repo" >/dev/null || fail "descriptions exactly at the ceiling should pass"
  repo=$(make_repo over-ceiling 70) || fail "fixture repository could not be built"
  run_expect_failure "joined skill descriptions are 71 bytes" "$CHECK" --root "$repo"
  run_expect_failure "over their always-loaded ceiling of 70 bytes" "$CHECK" --root "$repo"
  run_expect_failure "move detail into the skill body" "$CHECK" --root "$repo"
  printf '{"version": 1}\n' > "$repo/docs/documentation-audiences.json"
  run_expect_failure "must declare skillDescriptionByteBudget" "$CHECK" --root "$repo"
  pass "joined descriptions over the inventory ceiling fail naming size, ceiling, and remediation"
}

test_required_metadata_fails_naming_the_skill() {
  local repo
  repo=$(make_repo metadata 10000) || fail "fixture repository could not be built"
  write_skill "$repo" demo "$(printf 'description: Load before a demo runs.\nuser-invocable: true\nmetadata:\n  internal: true')"
  run_expect_failure ".agents/skills/demo/SKILL.md: missing name" "$CHECK" --root "$repo"
  write_skill "$repo" demo "$(valid_front_matter other 'Load before a demo runs.')"
  run_expect_failure "does not match its directory 'demo'" "$CHECK" --root "$repo"
  write_skill "$repo" demo "$(printf 'name: demo\nuser-invocable: true\nmetadata:\n  internal: true')"
  run_expect_failure "demo/SKILL.md: missing description" "$CHECK" --root "$repo"
  write_skill "$repo" demo "$(valid_front_matter demo 'A helpful demo skill.')"
  run_expect_failure "description states no load trigger" "$CHECK" --root "$repo"
  write_skill "$repo" demo "$(printf 'name: demo\ndescription: Load before a demo runs.\nmetadata:\n  internal: true')"
  run_expect_failure "user-invocable must be true or false" "$CHECK" --root "$repo"
  write_skill "$repo" demo "$(printf 'name: demo\ndescription: Load before a demo runs.\nuser-invocable: true')"
  run_expect_failure "metadata.internal must be true" "$CHECK" --root "$repo"
  write_skill "$repo" demo "$(printf 'name: demo\ndescription: Load before a demo runs.\nuser-invocable: true\nmetadata:\n  internal: false')"
  run_expect_failure "metadata.internal must be true" "$CHECK" --root "$repo"
  printf 'no front matter\n' > "$repo/.agents/skills/demo/SKILL.md"
  run_expect_failure "must open with a '---' front-matter block" "$CHECK" --root "$repo"
  write_skill "$repo" demo "$(printf 'name: demo\ndescription: [Load before a demo runs.]\nuser-invocable: true\nmetadata:\n  internal: true')"
  run_expect_failure "unsupported front-matter value" "$CHECK" --root "$repo"
  pass "missing or malformed name, trigger, invocability, and internal metadata fail naming the skill"
}

test_skill_entries_without_skill_md() {
  local repo
  repo=$(make_repo entries 10000) || fail "fixture repository could not be built"
  mkdir -p "$TMP_ROOT/linked-mod"
  ln -s "$TMP_ROOT/linked-mod" "$repo/.agents/skills/linked-mod"
  "$CHECK" --root "$repo" >/dev/null || fail "a symlinked harness mod without SKILL.md should be ignored"
  mkdir -p "$repo/.agents/skills/orphan"
  run_expect_failure ".agents/skills/orphan: skill directory has no SKILL.md" "$CHECK" --root "$repo"
  pass "a real skill directory needs SKILL.md while a linked harness mod is ignored"
}

test_trigger_index_must_match_the_descriptions() {
  local repo index
  repo=$(make_repo index 10000) || fail "fixture repository could not be built"
  index="$repo/.agents/skills/agent-skill-trigger-index/SKILL.md"
  assert_grep "- \`demo\` - Demo skill." "$index" "index did not list the first description line"
  assert_grep '  Load before a demo runs.' "$index" "index did not keep one description sentence per line"
  assert_grep '## Captain-invocable skills' "$index" "index did not group captain-invocable skills"
  assert_grep "- \`agent-skill-trigger-index\` - Load only when auditing the index." "$index" \
    "index did not list the agent-only index skill"

  write_skill "$repo" added "$(valid_front_matter added 'Load when something is added.')"
  run_expect_failure "generated skill index is stale" "$CHECK" --root "$repo"
  "$CHECK" --root "$repo" --write-index >/dev/null || fail "--write-index did not repair a stale index"
  assert_grep "- \`added\` - Load when something is added." "$index" "regenerated index omitted the new skill"

  write_skill "$repo" added "$(valid_front_matter added 'Load when something else is added.')"
  run_expect_failure "generated skill index is stale" "$CHECK" --root "$repo"
  "$CHECK" --root "$repo" --write-index >/dev/null || fail "--write-index did not pick up a changed description"

  rm -rf "$repo/.agents/skills/added"
  run_expect_failure "generated skill index is stale" "$CHECK" --root "$repo"
  "$CHECK" --root "$repo" --write-index >/dev/null || fail "--write-index did not drop a removed skill"

  sed -i.bak '/END GENERATED SKILL INDEX/d' "$index"
  run_expect_failure "needs exactly one generated-index begin and end marker" "$CHECK" --root "$repo"
  pass "the trigger index lists exactly the current skills and descriptions and regenerates on demand"
}

fm_test_run \
  test_repository_skills_pass \
  test_description_bytes_measure_folded_descriptions \
  test_description_ceiling_fails_with_remediation \
  test_required_metadata_fails_naming_the_skill \
  test_skill_entries_without_skill_md \
  test_trigger_index_must_match_the_descriptions
