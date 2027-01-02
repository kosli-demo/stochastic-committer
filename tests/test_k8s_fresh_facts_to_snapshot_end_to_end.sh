#!/usr/bin/env bash

# End-to-end: k8s_build_fresh_facts.py -> k8s_build_snapshot.py (empty --current)
# produces a valid K8S report, locking the fact-contract between the two scripts.
# Empty --current is the simplest end-to-end input (it is also the first-run
# case). Black-box via jq.

readonly my_dir="$(cd "$(dirname "${0}")" && pwd)"
readonly FRESH_FACTS="${my_dir}/../bin/k8s_build_fresh_facts.py"
readonly SNAPSHOT="${my_dir}/../bin/k8s_build_snapshot.py"

readonly IMAGE_REF="ghcr.io/kosli-demo/golden-ledger:52ec808"
readonly DIGEST="d1a92f4f43c7c91c8bf5d1f938e2a3a8fa9ed88fce6bd4a3cdb5207ad2c99d3d"

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

test_fresh_facts_feed_the_snapshot_builder_into_a_valid_report()
{
  run_pipeline
  assert_status_0
  assert_report_equals <<EOF
{
  "schema_version": "1",
  "scope": {"all": true},
  "claims": [
    {
      "type": "workload.observed",
      "workload": {
        "metadata": {
          "k8s.namespace.name": "beta",
          "k8s.pod.owners": $(jq '.[0].k8s.owners' "${my_dir}/fixtures/k8s/all-repos-golden-ledger.json")
        },
        "components": [
          {"name": "golden-ledger", "artifact": {"name": "${IMAGE_REF}", "fingerprint": "${DIGEST}"}}
        ],
        "instances": [{"id": "golden-ledger-7d9f8c6b5-x4k2p", "started_at": "2026-07-09T12:26:40Z"}]
      }
    }
  ]
}
EOF
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

run_pipeline()
{
  "${FRESH_FACTS}" \
      --all-repos "${my_dir}/fixtures/k8s/all-repos-golden-ledger.json" \
      --attested  "${my_dir}/fixtures/shared/one-repo-attested-golden-ledger.json" \
      > "${SHUNIT_TMPDIR}/fresh.json" 2>"${stderrF}" \
    && "${SNAPSHOT}" --fresh "${SHUNIT_TMPDIR}/fresh.json" >"${stdoutF}" 2>>"${stderrF}"
  echo $? >"${statusF}"
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

echo "::${0##*/}"
. ${my_dir}/shunit2_helpers.sh
. ${my_dir}/environment_report_v1_helpers.sh
. ${my_dir}/shunit2
