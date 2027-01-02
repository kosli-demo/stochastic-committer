#!/usr/bin/env python3
"""Build the next fake ECS environment snapshot report for Kosli.

Reconciles the current snapshot with this run's fresh facts (new or changed
repos) into the version 1 environment report for
  PUT /api/v2/environments/{org}/{env}/report

With no --current snapshot this is the bootstrap case: every fresh fact is
introduced as a running artifact. Repos in --current that are not in --fresh are
copied verbatim, so unchanged repos never need re-harvesting and do not churn.
"""

import argparse
import json
import sys

from environment_report_v1 import component, full_report, utc_time


def repo_name_from_image_ref(image_ref):
    """Extract the repo name from an image ref, e.g. ghcr.io/kosli-demo/x:tag -> x."""
    last_segment = image_ref.rsplit("/", 1)[-1]
    return last_segment.split("@", 1)[0].split(":", 1)[0]


def build_report(facts):
    """The report of every service the facts' tasks run for, in the order the
    services first appear."""
    tasks_by_service = {}
    for fact in facts:
        service = (fact["cluster_name"], fact["service_name"])
        tasks_by_service.setdefault(service, []).append(fact)
    return full_report(
        service_workload(cluster_name, service_name, tasks)
        for (cluster_name, service_name), tasks in tasks_by_service.items()
    )


def service_workload(cluster_name, service_name, tasks):
    """One service as a workload, with an instance per task. Its components are
    what its first task runs, which in a blue-green overlap is the green one."""
    components = [component(tasks[0])]
    return {
        "name": service_name,
        "kind": "service",
        "metadata": {"aws.ecs.cluster.name": cluster_name},
        "components": components,
        "instances": [task_instance(task, components) for task in tasks],
    }


def task_instance(task, service_components):
    """One task as an instance, with components of its own only when it runs
    something other than its service's components, as a blue task does."""
    instance = {
        "id": task["task_arn"],
        "started_at": utc_time(task["creation_timestamp"]),
    }
    components = [component(task)]
    if components == service_components:
        return instance
    else:
        return {**instance, "components": components}


def facts_from_snapshot(snapshot):
    """Reconstruct facts from a GET-snapshot response, one per running task.

    The readback name carries the digest as an '@sha256:' suffix; strip it to
    recover the image_ref that the fresh facts (and the report) use.

    Skips artifacts with annotation.now == 0 (exited / not running) -- the same
    inclusion test the server's own snapshot diff uses -- so re-reporting never
    resurrects an artifact that has exited.
    """
    facts = []
    for artifact in snapshot["artifacts"]:
        if artifact.get("annotation", {}).get("now", 0) == 0:
            continue
        image_ref = artifact["name"].split("@sha256:", 1)[0]
        ecs = artifact["ecs_context"]
        facts.append(
            {
                "repo_name": repo_name_from_image_ref(image_ref),
                "image_ref": image_ref,
                "digest": artifact["fingerprint"],
                "creation_timestamp": artifact["creationTimestamp"][0],
                "task_arn": ecs["task_arn"],
                "cluster_name": ecs["cluster_name"],
                "service_name": ecs["service_name"],
            }
        )
    return facts


def reconcile(current_facts, fresh_facts):
    """Merge fresh facts over current facts, keyed by repo_name.

    Among current facts the newest by creationTimestamp wins, so a repo left with
    several artifacts (e.g. an earlier cutover PUT that failed) collapses to its
    latest version regardless of readback order. A fresh fact always wins over
    current -- it is this run's deploy.
    """
    by_repo = {}
    for fact in current_facts:
        existing = by_repo.get(fact["repo_name"])
        if existing is None or fact["creation_timestamp"] >= existing["creation_timestamp"]:
            by_repo[fact["repo_name"]] = fact
    for fact in fresh_facts:
        by_repo[fact["repo_name"]] = fact
    return list(by_repo.values())


def reconcile_overlap(current_facts, fresh_facts):
    """Reconcile, but keep the single newest superseded (blue) fact alongside green.

    For a redeployed repo, the newest prior version (by creationTimestamp) lingers
    in the report next to the incoming (green) one -- the overlap snapshot of a
    blue-green deploy. The follow-up report (plain reconcile) then omits blue, so
    the server marks it exited. Only the newest prior is kept, so a repo left with
    several artifacts (e.g. an earlier cutover PUT that failed) collapses toward
    two here (and one on the follow-up PUT) rather than piling up.
    """
    facts = reconcile(current_facts, fresh_facts)
    for incoming in fresh_facts:
        priors = [
            fact
            for fact in current_facts
            if fact["repo_name"] == incoming["repo_name"]
            and fact["digest"] != incoming["digest"]
        ]
        if priors:
            facts.append(max(priors, key=lambda fact: fact["creation_timestamp"]))
    return facts


def _parse_args(argv):
    """Parse command-line arguments."""
    parser = argparse.ArgumentParser(
        description="Reconcile the current ECS snapshot with fresh facts into the next report payload.",
        epilog="Example:\n  bin/ecs_build_snapshot.py --current latest.json --fresh fresh-facts.json > report.json",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "--current",
        metavar="FILE",
        default=None,
        help="Current snapshot JSON (GET .../snapshots/{org}/{env}/-1); omit for bootstrap",
    )
    parser.add_argument(
        "--fresh",
        metavar="FILE",
        default=None,
        help="JSON list of full facts for repos new or changed this run",
    )
    parser.add_argument(
        "--drop",
        metavar="REPO_NAME",
        action="append",
        default=[],
        help="repo_name to remove from the output (repeatable); e.g. rogue-task",
    )
    parser.add_argument(
        "--blue-green",
        action="store_true",
        help="Keep each superseded artifact alongside its replacement (the overlap snapshot)",
    )
    return parser.parse_args(argv)


def _load(path):
    """Load and return JSON parsed from the given file path."""
    with open(path) as json_file:
        return json.load(json_file)


def main(argv):
    """Reconcile --current and --fresh into the report and write it to stdout."""
    args = _parse_args(argv)
    current_facts = facts_from_snapshot(_load(args.current)) if args.current else []
    fresh_facts = _load(args.fresh) if args.fresh else []
    if args.blue_green:
        facts = reconcile_overlap(current_facts, fresh_facts)
    else:
        facts = reconcile(current_facts, fresh_facts)
    if args.drop:
        dropped = set(args.drop)
        facts = [fact for fact in facts if fact["repo_name"] not in dropped]
    try:
        report = build_report(facts)
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
    json.dump(report, sys.stdout, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main(sys.argv[1:])
