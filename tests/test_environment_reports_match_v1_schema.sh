#!/usr/bin/env bash

# The reports the bin/ builders make are valid against Kosli's version 1
# environment report schema, which the generic report end-point checks them with.
#
# fixtures/shared/environment_report_v1.schema.json is a copy of Kosli's schema.
# Keep it the same as Kosli's. Needs uv, which fetches the validator.

readonly my_dir="$(cd "$(dirname "${0}")" && pwd)"
readonly ECS_BUILDER="${my_dir}/../bin/ecs_build_snapshot.py"
readonly K8S_BUILDER="${my_dir}/../bin/k8s_build_snapshot.py"
readonly SCHEMA="${my_dir}/fixtures/shared/environment_report_v1.schema.json"
readonly VALIDATOR="check-jsonschema@0.33.0"

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

test_ecs_report_of_unchanged_and_changed_repos_is_valid()
{
  "${ECS_BUILDER}" \
    --current "${my_dir}/fixtures/ecs/two-repo-current-snapshot.json" \
    --fresh   "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json" > "${SHUNIT_TMPDIR}/report.json"
  validate "${SHUNIT_TMPDIR}/report.json"
  assert_status_0
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# A blue-green overlap is the one report whose instances have their own components.

test_ecs_blue_green_overlap_report_is_valid()
{
  "${ECS_BUILDER}" \
    --current "${my_dir}/fixtures/ecs/two-repo-current-snapshot.json" \
    --fresh   "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json" \
    --blue-green > "${SHUNIT_TMPDIR}/report.json"
  validate "${SHUNIT_TMPDIR}/report.json"
  assert_status_0
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Blue and green K8S pods are separate workloads, so an overlap report has the same
# shape as any other.

test_k8s_report_of_unchanged_and_changed_repos_is_valid()
{
  "${K8S_BUILDER}" \
    --current "${my_dir}/fixtures/k8s/two-repo-current-snapshot.json" \
    --fresh   "${my_dir}/fixtures/k8s/one-repo-fresh-facts.json" \
    --blue-green > "${SHUNIT_TMPDIR}/report.json"
  validate "${SHUNIT_TMPDIR}/report.json"
  assert_status_0
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Proves the tests above can fail: a report with one extra key is refused.

test_report_with_an_unknown_key_is_refused()
{
  "${ECS_BUILDER}" --fresh "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json" \
    | jq '.type = "ECS"' > "${SHUNIT_TMPDIR}/report.json"
  validate "${SHUNIT_TMPDIR}/report.json"
  assert_status_equals 1
  assert_stdout_includes "Additional properties are not allowed ('type' was unexpected)"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

validate()
{
  uvx "${VALIDATOR}" --schemafile "${SCHEMA}" "${1}" >"${stdoutF}" 2>"${stderrF}"
  echo $? >"${statusF}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

echo "::${0##*/}"
. ${my_dir}/shunit2_helpers.sh
. ${my_dir}/shunit2
