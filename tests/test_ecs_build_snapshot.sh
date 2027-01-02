#!/usr/bin/env bash

# Tests for bin/ecs_build_snapshot.py: reconcile the current ECS snapshot (empty
# on the first run) with this run's fresh facts (new or changed repos) into the
# next version 1 environment report. Black-box: run the script, assert on its
# JSON stdout with jq.

readonly my_dir="$(cd "$(dirname "${0}")" && pwd)"
readonly BUILDER="${my_dir}/../bin/ecs_build_snapshot.py"

readonly IMAGE_REF="ghcr.io/kosli-demo/risk-service:aabbccd"
readonly DIGEST="a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4a1b2c3d4"
readonly TASK_ARN="arn:aws:ecs:eu-central-1:111122223333:task/beta/2f698d3b9c3c4a16912df9c23d6f6508"

# risk-service's outgoing (blue) version in two-repo-current-snapshot.json.
readonly BLUE_REF="ghcr.io/kosli-demo/risk-service:0011223"
readonly BLUE_DIGEST="0011223300112233001122330011223300112233001122330011223300112233"
readonly BLUE_TASK_ARN="arn:aws:ecs:eu-central-1:111122223333:task/beta/00112233445566778899aabbccddeeff"

# risk-service's newest prior version in one-repo-two-artifacts-current-snapshot.json,
# which also holds an older, stale one.
readonly PRIOR_REF="ghcr.io/kosli-demo/risk-service:bbb1111"
readonly PRIOR_DIGEST="bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111"

# one-repo-two-artifacts-newest-first-current-snapshot.json lists this NEWER version
# first and an older one second, to expose any reliance on readback array order.
readonly NEWER_REF="ghcr.io/kosli-demo/risk-service:c0ffee0"
readonly NEWER_DIGEST="c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00"

readonly CURRENT_REF="ghcr.io/kosli-demo/market-feed:d4e5f6a"
readonly CURRENT_DIGEST="b2c3d4e5b2c3d4e5b2c3d4e5b2c3d4e5b2c3d4e5b2c3d4e5b2c3d4e5b2c3d4e5"
readonly CURRENT_TASK_ARN="arn:aws:ecs:eu-central-1:111122223333:task/beta/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d"

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Bootstrap case: no current snapshot, so every fresh repo is introduced, as the
# workload of its service with its task as the one instance.

test_fresh_repo_with_no_current_snapshot_produces_one_workload()
{
  build --fresh "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json"
  assert_status_0
  assert_report_equals <<EOF
{
  "schema_version": "1",
  "scope": {"all": true},
  "claims": [
    {
      "type": "workload.observed",
      "workload": {
        "name": "risk-service",
        "kind": "service",
        "metadata": {"aws.ecs.cluster.name": "beta"},
        "components": [
          {"name": "risk-service", "artifact": {"name": "${IMAGE_REF}", "fingerprint": "${DIGEST}"}}
        ],
        "instances": [{"id": "${TASK_ARN}", "started_at": "2026-07-08T08:40:00Z"}]
      }
    }
  ]
}
EOF
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# A repo present in the current snapshot (and not in fresh) is copied verbatim.

test_repo_in_current_snapshot_only_is_copied_verbatim()
{
  build --current "${my_dir}/fixtures/ecs/one-repo-current-snapshot.json"
  assert_status_0
  assert_report_equals <<EOF
{
  "schema_version": "1",
  "scope": {"all": true},
  "claims": [
    {
      "type": "workload.observed",
      "workload": {
        "name": "market-feed",
        "kind": "service",
        "metadata": {"aws.ecs.cluster.name": "beta"},
        "components": [
          {"name": "market-feed", "artifact": {"name": "${CURRENT_REF}", "fingerprint": "${CURRENT_DIGEST}"}}
        ],
        "instances": [{"id": "${CURRENT_TASK_ARN}", "started_at": "2026-07-08T22:33:20Z"}]
      }
    }
  ]
}
EOF
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# An exited artifact (annotation.now == 0) in the current snapshot must NOT be
# carried forward -- otherwise re-reporting would resurrect it (e.g. the rogue
# artifact after a reset-to-green).

test_exited_artifact_in_current_snapshot_is_not_carried_forward()
{
  build --current "${my_dir}/fixtures/ecs/current-snapshot-with-exited-artifact.json"
  assert_status_0
  assert_running_images_equal "${CURRENT_REF} ${CURRENT_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Steady state, multiple repos: an unchanged repo is copied verbatim while a
# repo also present in fresh is replaced by the fresh (new digest) fact.

test_reconcile_keeps_unchanged_verbatim_and_replaces_the_changed_repo()
{
  build --current "${my_dir}/fixtures/ecs/two-repo-current-snapshot.json" \
        --fresh   "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json"
  assert_status_0
  assert_running_images_equal \
    "${IMAGE_REF} ${DIGEST}" \
    "${CURRENT_REF} ${CURRENT_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Services with the same name in different clusters are different services, so
# each is a workload of its own, in its own cluster.

test_same_service_name_in_two_clusters_is_two_workloads()
{
  jq '. + [.[0] | .repo_name = "risk-service-gamma" | .cluster_name = "gamma"]' \
    "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json" > "${SHUNIT_TMPDIR}/two-clusters.json"
  build --fresh "${SHUNIT_TMPDIR}/two-clusters.json"
  assert_status_0
  local -r expected=$'beta risk-service 1\ngamma risk-service 1'
  local -r actual="$(jq --raw-output '
    .claims[].workload
    | "\(.metadata["aws.ecs.cluster.name"]) \(.name) \(.instances | length)"
  ' "${stdoutF}")"
  assertEquals "cluster, service, instance count" "${expected}" "${actual}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# A malformed digest (not 64 lowercase hex, e.g. a sha256: prefix) must be
# rejected with a non-zero exit, not emitted into the payload.

test_rejects_a_fact_with_an_invalid_digest()
{
  build --fresh "${my_dir}/fixtures/ecs/bad-digest-fresh-facts.json"
  assert_status_equals 1
  assert_stdout_empty
  assert_stderr_equals "error: digest for '${IMAGE_REF}' must be 64 lowercase hex chars (no 'sha256:' prefix), got 'sha256:${DIGEST}'"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# --drop removes a named artifact from the output (used by reset-to-green to
# remove the rogue-task artifact from the readback).

test_drop_removes_a_named_artifact()
{
  build --current "${my_dir}/fixtures/ecs/current-snapshot-with-rogue.json" --drop rogue-task
  assert_status_0
  assert_running_images_equal "${CURRENT_REF} ${CURRENT_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# --blue-green keeps the superseded (old/blue) artifact alongside the new (green)
# one for a repo that changed this run -- the overlap snapshot of a blue-green
# deploy. risk-service changed (0011223 -> aabbccd), so it is one service with two
# instances: its components are green's, and the blue instance has its own.

test_blue_green_keeps_both_old_and_new_for_a_changed_repo()
{
  build --current "${my_dir}/fixtures/ecs/two-repo-current-snapshot.json" \
        --fresh   "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json" \
        --blue-green
  assert_status_0
  assert_report_equals <<EOF
{
  "schema_version": "1",
  "scope": {"all": true},
  "claims": [
    {
      "type": "workload.observed",
      "workload": {
        "name": "risk-service",
        "kind": "service",
        "metadata": {"aws.ecs.cluster.name": "beta"},
        "components": [
          {"name": "risk-service", "artifact": {"name": "${IMAGE_REF}", "fingerprint": "${DIGEST}"}}
        ],
        "instances": [
          {"id": "${TASK_ARN}", "started_at": "2026-07-08T08:40:00Z"},
          {
            "id": "${BLUE_TASK_ARN}",
            "started_at": "2026-07-08T19:46:40Z",
            "components": [
              {"name": "risk-service", "artifact": {"name": "${BLUE_REF}", "fingerprint": "${BLUE_DIGEST}"}}
            ]
          }
        ]
      }
    },
    {
      "type": "workload.observed",
      "workload": {
        "name": "market-feed",
        "kind": "service",
        "metadata": {"aws.ecs.cluster.name": "beta"},
        "components": [
          {"name": "market-feed", "artifact": {"name": "${CURRENT_REF}", "fingerprint": "${CURRENT_DIGEST}"}}
        ],
        "instances": [{"id": "${CURRENT_TASK_ARN}", "started_at": "2026-07-08T22:33:20Z"}]
      }
    }
  ]
}
EOF
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Self-heal: if a prior blue-green's cutover PUT failed, the env is stuck with two
# artifacts for the repo. A redeploy under --blue-green must keep only the NEWEST
# prior as blue (dropping the stale oldest), so the overlap caps at 2, not 3.

test_blue_green_from_a_stuck_two_artifact_state_keeps_only_the_newest_prior()
{
  build --current "${my_dir}/fixtures/ecs/one-repo-two-artifacts-current-snapshot.json" \
        --fresh   "${my_dir}/fixtures/ecs/one-repo-fresh-facts.json" \
        --blue-green
  assert_status_0
  assert_running_images_equal \
    "${IMAGE_REF} ${DIGEST}" \
    "${PRIOR_REF} ${PRIOR_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Self-heal (no redeploy): a stuck two-artifact repo re-reported with no fresh
# collapses to the NEWEST version by creationTimestamp, regardless of the order
# the artifacts appear in the readback.

test_stuck_two_artifact_state_collapses_to_newest_without_a_redeploy()
{
  build --current "${my_dir}/fixtures/ecs/one-repo-two-artifacts-newest-first-current-snapshot.json"
  assert_status_0
  assert_running_images_equal "${NEWER_REF} ${NEWER_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

build()
{
  "${BUILDER}" "$@" >"${stdoutF}" 2>"${stderrF}"
  echo $? >"${statusF}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

echo "::${0##*/}"
. ${my_dir}/shunit2_helpers.sh
. ${my_dir}/environment_report_v1_helpers.sh
. ${my_dir}/shunit2
