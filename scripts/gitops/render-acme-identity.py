#!/usr/bin/env python3
"""Render the private, non-secret ACME workload identity ConfigMap."""
import argparse
import json
from pathlib import Path
import re


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("workload", type=Path, help="Verified private workload federation contract")
    args = parser.parse_args()
    workload = json.loads(args.workload.read_text())
    project = workload["project_id"]
    number = workload["project_number"]
    if not re.fullmatch(r"[a-z][a-z0-9-]+", project) or not re.fullmatch(r"[0-9]+", number):
        parser.error("The verified project ID and number are required")
    credentials = {
        "type": "external_account",
        "audience": f"//iam.googleapis.com/projects/{number}/locations/global/workloadIdentityPools/k3s-workloads/providers/k3s-acme",
        "subject_token_type": "urn:ietf:params:oauth:token-type:jwt",
        "token_url": "https://sts.googleapis.com/v1/token",
        "credential_source": {"file": "/var/run/acme/token"},
    }
    print(json.dumps({
        "apiVersion": "v1", "kind": "ConfigMap",
        "metadata": {"name": "traefik-acme-identity", "namespace": "kube-system"},
        "data": {"GCE_PROJECT": project, "credentials.json": json.dumps(credentials)},
    }, indent=2))


if __name__ == "__main__":
    main()
