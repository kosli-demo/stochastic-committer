"""The parts of a version 1 environment report that are the same for every
environment type, for the scripts that build the body of
  PUT /api/v2/environments/{org}/{env}/report
"""

import re
from datetime import datetime, timezone


_DIGEST_RE = re.compile(r"^[a-f0-9]{64}$")


def full_report(workloads):
    """The report that workloads are everything running in the environment, so
    Kosli marks anything else it last saw there as exited."""
    return {
        "schema_version": "1",
        "scope": {"all": True},
        "claims": [
            {"type": "workload.observed", "workload": workload}
            for workload in workloads
        ],
    }


def component(fact):
    """The one container a fact's task or pod runs, named after its repo.

    Raises ValueError unless the fact's digest is a bare 64-hex sha256.
    """
    _validate_digest(fact["digest"], fact["image_ref"])
    return {
        "name": fact["repo_name"],
        "artifact": {"name": fact["image_ref"], "fingerprint": fact["digest"]},
    }


def utc_time(epoch_seconds):
    """The only time format the report allows: UTC, whole seconds, ending Z."""
    moment = datetime.fromtimestamp(epoch_seconds, timezone.utc)
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def _validate_digest(digest, image_ref):
    """Raise ValueError unless digest is a bare 64-hex sha256 (no sha256: prefix)."""
    if not isinstance(digest, str) or not _DIGEST_RE.match(digest):
        raise ValueError(
            f"digest for '{image_ref}' must be 64 lowercase hex chars "
            f"(no 'sha256:' prefix), got '{digest}'"
        )
