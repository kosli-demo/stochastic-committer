# Plan: report the fake snapshots to the generic end-point

## 1. Goal

`staging-k8s` and `staging-ecs` are fake environments on https://app.kosli.com. Their
snapshot reports are built by `bin/` scripts and sent with `curl`. Each type has its own
report end-point and its own report shape:

| env | type | repos in `base/data/all-repos.json` | typed end-point |
|---|---|---|---|
| `staging-k8s` | K8S | 413 | `PUT /api/v2/environments/{org}/{env}/report/K8S` |
| `staging-ecs` | ECS | 87 | `PUT /api/v2/environments/{org}/{env}/report/ECS` |

The goal is to send both as version 1 environment reports to the one generic end-point:

    PUT /api/v2/environments/{org}/{env}/report

Kosli stores the same snapshot either way, so nobody viewing the demo sees a difference.
The readback (`GET /api/v2/snapshots/{org}/{env}/-1`) keeps its shape too, so reading the
current facts, reconciling them and the blue-green overlap all stay as they are. Only the
last step, turning facts into a report, changes.

The workflows do not fall back to the typed end-points. A refused report fails the run, so a
fault in the generic end-point shows.

## 2. The mapping

The shapes are the ones the Kosli CLI sends.

    {
      "schema_version": "1",
      "scope": {"all": true},
      "claims": [{"type": "workload.observed", "workload": {...}}]
    }

| fact | ECS workload | K8S workload |
|---|---|---|
| grouping | one per cluster and service | one per pod |
| `service_name` | `name`, with `kind` `service` | - |
| `cluster_name` | `metadata["aws.ecs.cluster.name"]` | - |
| `namespace` | - | `metadata["k8s.namespace.name"]` |
| `owners` | - | `metadata["k8s.pod.owners"]` |
| `repo_name` | component `name` | component `name` |
| `image_ref` | component `artifact.name` | component `artifact.name` |
| `digest` | component `artifact.fingerprint` | component `artifact.fingerprint` |
| `task_arn`, `pod_name` | instance `id` | instance `id` |
| `creation_timestamp` | instance `started_at` | instance `started_at` |

- `started_at` is UTC to the second, eg `2026-07-08T08:40:00Z`.
- An ECS blue-green overlap is one workload with two instances. The workload's components are
  the new (green) version's. The old (blue) instance carries its own `components`. Both
  instances have the same `id`, as each repo has one fixed task ARN in `all-repos.json`.
- The workload `id` is left out, as the facts hold no service ARN.
- A version 1 report does not say which environment type it is for, so Kosli cannot refuse a
  K8S report sent to an ECS environment. Each snapshot workflow is handed only the repos of
  its own type.

## 3. Steps

Each step is one pull request. The K8S one waits until the ECS one is verified in prod.

### ECS

- [x] `tests/test_ecs_build_snapshot.sh` and
      `tests/test_ecs_fresh_facts_to_snapshot_end_to_end.sh` assert on the version 1 shape.
      The fixtures do not change.
- [x] `tests/test_environment_reports_match_v1_schema.sh` checks the reports against a copy of
      Kosli's schema, `tests/fixtures/shared/environment_report_v1.schema.json`. It needs `uv`.
- [x] `bin/environment_report_v1.py`, a module for what both builders share: the UTC time,
      a component with its digest check, and the whole report.
- [x] `bin/ecs_build_snapshot.py` builds a version 1 report.
- [x] `.github/workflows/snapshot-ecs.yml` sends it to the generic end-point, with
      `curl --fail-with-body` so a refusal shows its reason.

### K8S

- [ ] `tests/test_k8s_build_snapshot.sh` and
      `tests/test_k8s_fresh_facts_to_snapshot_end_to_end.sh`, in the same way, and K8S cases
      in the schema test.
- [ ] `bin/k8s_build_snapshot.py` builds a version 1 report, with the shared module.
- [ ] Every workflow that sends its output changes in the same pull request:
      `snapshot-k8s.yml`, `demo-deploy-rogue.yml`, `demo-reset-to-green.yml` and
      `switch-repos-k8s-to-ecs.yml`.
- [ ] `docs/staging-k8s-fake-snapshot-plan.md` names the generic end-point.

## 4. Verification

Before merging each pull request:

- [ ] `tests/run_tests.sh` passes, read from its whole output, as its exit status does not
      cover every test file.
- [ ] For each fixture the tests use, `--blue-green` and `--drop` included, the version 1
      report reduces to exactly the typed report the unchanged builder makes.
- [ ] Against a local Kosli server, a version 1 report of the state a typed report has just
      recorded makes no new snapshot.

After merging each pull request:

- [ ] `rebuild-and-snapshot-one-repo.yml`, run for one repo of that type, succeeds. The
      environment shows the overlap snapshot, then the cutover one, both with provenance.
- [ ] K8S only: `demo-deploy-rogue.yml` turns `staging-k8s` non-compliant, and
      `demo-reset-to-green.yml` turns it compliant again.
- [ ] The next cron run succeeds.

## 5. Rollback

Revert the pull request. The typed end-points are still there, and the stored snapshots are
the same either way.
