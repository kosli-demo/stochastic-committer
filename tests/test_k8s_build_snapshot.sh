#!/usr/bin/env bash

# Tests for bin/k8s_build_snapshot.py: reconcile the current K8S snapshot (empty
# on the first/bootstrap run) with this run's fresh facts (new or changed repos)
# into the next version 1 environment report. Black-box: run the script, assert on
# its JSON stdout with jq.

readonly my_dir="$(cd "$(dirname "${0}")" && pwd)"
readonly BUILDER="${my_dir}/../bin/k8s_build_snapshot.py"

readonly IMAGE_REF="ghcr.io/kosli-demo/golden-ledger:52ec808"
readonly DIGEST="d1a92f4f43c7c91c8bf5d1f938e2a3a8fa9ed88fce6bd4a3cdb5207ad2c99d3d"

# golden-ledger's outgoing (blue) version in two-repo-current-snapshot.json.
readonly BLUE_REF="ghcr.io/kosli-demo/golden-ledger:0011223"
readonly BLUE_DIGEST="beadfeed00112233445566778899aabbccddeeff00112233445566778899aabb"

# golden-ledger's newest prior version in one-repo-two-artifacts-current-snapshot.json,
# which also holds an older, stale one.
readonly PRIOR_REF="ghcr.io/kosli-demo/golden-ledger:bbb1111"
readonly PRIOR_DIGEST="bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111bbbb1111"

# one-repo-two-artifacts-newest-first-current-snapshot.json lists this NEWER version
# first and an older one second, to expose any reliance on readback array order.
readonly NEWER_REF="ghcr.io/kosli-demo/golden-ledger:c0ffee0"
readonly NEWER_DIGEST="c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00"

readonly PRICE_INDEX_REF="ghcr.io/kosli-demo/price-index:abc1234"
readonly PRICE_INDEX_DIGEST="3f0a1c5e9b2d4a6f8c1e0b7d5a9f2c4e6b8d0a1c3e5f7a9b1d3f5a7c9e1b3d5f"

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Bootstrap case: no current snapshot, so every fresh repo is introduced, as the
# workload of its pod with that pod as the one instance.

test_fresh_repo_with_no_current_snapshot_produces_one_workload()
{
  build --fresh "${my_dir}/fixtures/k8s/one-repo-fresh-facts.json"
  assert_status_0
  assert_report_equals <<EOF
{
  "schema_version": "1",
  "scope": {"all": true},
  "claims": [
    {"type": "workload.observed", "workload": $(golden_ledger_green_workload)}
  ]
}
EOF
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# A repo present in the current snapshot (and not in fresh) is copied verbatim.

test_repo_in_current_snapshot_only_is_copied_verbatim()
{
  build --current "${my_dir}/fixtures/k8s/one-repo-current-snapshot.json"
  assert_status_0
  assert_report_equals <<EOF
{
  "schema_version": "1",
  "scope": {"all": true},
  "claims": [
    {"type": "workload.observed", "workload": $(price_index_workload)}
  ]
}
EOF
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# Steady state, multiple repos: an unchanged repo is copied verbatim while a
# repo also present in fresh is replaced by the fresh (new digest) fact.

test_reconcile_keeps_unchanged_verbatim_and_replaces_the_changed_repo()
{
  build --current "${my_dir}/fixtures/k8s/two-repo-current-snapshot.json" \
        --fresh   "${my_dir}/fixtures/k8s/one-repo-fresh-facts.json"
  assert_status_0
  assert_running_images_equal \
    "${IMAGE_REF} ${DIGEST}" \
    "${PRICE_INDEX_REF} ${PRICE_INDEX_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# An exited artifact (annotation.now == 0) in the current snapshot must NOT be
# carried forward -- otherwise re-reporting would resurrect it (e.g. the rogue
# artifact after a reset-to-green).

test_exited_artifact_in_current_snapshot_is_not_carried_forward()
{
  build --current "${my_dir}/fixtures/k8s/current-snapshot-with-exited-artifact.json"
  assert_status_0
  assert_running_images_equal "${PRICE_INDEX_REF} ${PRICE_INDEX_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# A malformed digest (not 64 lowercase hex, e.g. a sha256: prefix) must be
# rejected with a non-zero exit, not emitted into the payload.

test_rejects_a_fact_with_an_invalid_digest()
{
  build --fresh "${my_dir}/fixtures/k8s/bad-digest-fresh-facts.json"
  assert_status_equals 1
  assert_stdout_empty
  assert_stderr_equals "error: digest for '${IMAGE_REF}' must be 64 lowercase hex chars (no 'sha256:' prefix), got 'sha256:${DIGEST}'"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# --drop removes a named artifact from the output (used by reset-to-green to
# remove the rogue-trader artifact from the readback).

test_drop_removes_a_named_artifact()
{
  build --current "${my_dir}/fixtures/k8s/current-snapshot-with-rogue.json" --drop rogue-trader
  assert_status_0
  assert_running_images_equal "${PRICE_INDEX_REF} ${PRICE_INDEX_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
# --blue-green keeps the superseded (old/blue) artifact alongside the new (green)
# one for a repo that changed this run -- the overlap snapshot of a blue-green
# deploy. golden-ledger changed (0011223 -> 52ec808). Blue and green are different
# pods, so each is a workload of its own.

test_blue_green_keeps_both_old_and_new_for_a_changed_repo()
{
  build --current "${my_dir}/fixtures/k8s/two-repo-current-snapshot.json" \
        --fresh   "${my_dir}/fixtures/k8s/one-repo-fresh-facts.json" \
        --blue-green
  assert_status_0
  assert_report_equals <<EOF
{
  "schema_version": "1",
  "scope": {"all": true},
  "claims": [
    {"type": "workload.observed", "workload": $(price_index_workload)},
    {"type": "workload.observed", "workload": $(golden_ledger_green_workload)},
    {"type": "workload.observed", "workload": $(golden_ledger_blue_workload)}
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
  build --current "${my_dir}/fixtures/k8s/one-repo-two-artifacts-current-snapshot.json" \
        --fresh   "${my_dir}/fixtures/k8s/one-repo-fresh-facts.json" \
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
  build --current "${my_dir}/fixtures/k8s/one-repo-two-artifacts-newest-first-current-snapshot.json"
  assert_status_0
  assert_running_images_equal "${NEWER_REF} ${NEWER_DIGEST}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

build()
{
  "${BUILDER}" "$@" >"${stdoutF}" 2>"${stderrF}"
  echo $? >"${statusF}"
}

golden_ledger_green_workload()
{
  # The workload for one-repo-fresh-facts.json.
  cat <<EOF
{
  "metadata": {
    "k8s.namespace.name": "beta",
    "k8s.pod.owners": [
      {
        "apiVersion": "apps/v1",
        "kind": "ReplicaSet",
        "name": "golden-ledger-7d9f8c6b5",
        "uid": "1b8c0f2e-3a4d-4c5e-9f01-2a3b4c5d6e7f",
        "controller": true,
        "blockOwnerDeletion": true
      }
    ]
  },
  "components": [
    {"name": "golden-ledger", "artifact": {"name": "${IMAGE_REF}", "fingerprint": "${DIGEST}"}}
  ],
  "instances": [{"id": "golden-ledger-7d9f8c6b5-x4k2p", "started_at": "2026-07-09T12:26:40Z"}]
}
EOF
}

golden_ledger_blue_workload()
{
  # The workload for golden-ledger in two-repo-current-snapshot.json.
  cat <<EOF
{
  "metadata": {
    "k8s.namespace.name": "beta",
    "k8s.pod.owners": [
      {
        "apiVersion": "apps/v1",
        "kind": "ReplicaSet",
        "name": "golden-ledger-5b6c7d8e9",
        "uid": "2c9d1e3f-4a5b-6c7d-8e9f-0a1b2c3d4e5f",
        "controller": true,
        "blockOwnerDeletion": true
      }
    ]
  },
  "components": [
    {"name": "golden-ledger", "artifact": {"name": "${BLUE_REF}", "fingerprint": "${BLUE_DIGEST}"}}
  ],
  "instances": [{"id": "golden-ledger-5b6c7d8e9-qrs4t", "started_at": "2026-07-07T04:53:20Z"}]
}
EOF
}

price_index_workload()
{
  # The workload for price-index in every current-snapshot fixture that has it.
  cat <<EOF
{
  "metadata": {
    "k8s.namespace.name": "beta",
    "k8s.pod.owners": [
      {
        "apiVersion": "apps/v1",
        "kind": "ReplicaSet",
        "name": "price-index-fxblt7pxf",
        "uid": "917b70a1-a22c-590f-bb4d-0efc7af9a83f",
        "controller": true,
        "blockOwnerDeletion": true
      }
    ]
  },
  "components": [
    {"name": "price-index", "artifact": {"name": "${PRICE_INDEX_REF}", "fingerprint": "${PRICE_INDEX_DIGEST}"}}
  ],
  "instances": [{"id": "price-index-fxblt7pxf-d4xvq", "started_at": "2026-07-08T08:40:00Z"}]
}
EOF
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

echo "::${0##*/}"
. ${my_dir}/shunit2_helpers.sh
. ${my_dir}/environment_report_v1_helpers.sh
. ${my_dir}/shunit2
