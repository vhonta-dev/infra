#!/usr/bin/env python3
"""Generate private Argo CD overrides from reviewed Terraform outputs."""

import argparse
import ipaddress
import json
from pathlib import Path
import re


def patch(kind, name, namespace, fields):
    return {
        "target": {"kind": kind, "name": name, "namespace": namespace},
        "patch": json.dumps(fields),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("workload", type=Path, help="bootstrap output -json data_workload_contract")
    parser.add_argument("database", type=Path, help="platform output -json database_contract")
    parser.add_argument("--enable-exports", action="store_true", help="Enable the reviewed daily schedule after role provisioning")
    args = parser.parse_args()
    workload = json.loads(args.workload.read_text())
    database = json.loads(args.database.read_text())
    host = ipaddress.IPv4Address(database["host"])
    if host not in ipaddress.IPv4Network("10.61.0.0/16") or "BEGIN CERTIFICATE" not in database["ca"]:
        parser.error("The verified database address and CA are required")
    project = workload["project_id"]
    number = workload["project_number"]
    audience = f"//iam.googleapis.com/projects/{number}/locations/global/workloadIdentityPools/k3s-workloads/providers/k3s-issuer"
    if not re.fullmatch(r"[a-z][a-z0-9-]+", project) or not re.fullmatch(r"[0-9]+", number) or workload["audience"] != audience:
        parser.error("The verified workload federation contract is required")
    if database["databases"]["uchiva"]["database"] != "uchiva":
        parser.error("The database contract must match the enrolled application")
    credentials = json.dumps({
        "type": "external_account", "audience": audience,
        "subject_token_type": "urn:ietf:params:oauth:token-type:jwt",
        "token_url": "https://sts.googleapis.com/v1/token",
        "credential_source": {"file": "/var/run/workload/token"},
    })
    patches = []
    for namespace, purpose, field in [("uchiva", "assets", "ASSET_BUCKET"), ("uchiva-operations", "exports", "EXPORT_BUCKET")]:
        bucket = workload["buckets"][f"uchiva-{purpose}"]
        if bucket != f"{project}-uchiva-{purpose}":
            parser.error("Storage allocation does not match the reviewed enrollment")
        patches.append(patch("ConfigMap", "data-contract", namespace, {
            "apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": "data-contract", "namespace": namespace},
            "data": {"PGHOST": str(host), "ca.pem": database["ca"], "WORKLOAD_AUDIENCE": audience, field: bucket, "credentials.json": credentials},
        }))
    for namespace, roles in [("uchiva", ["runtime"]), ("uchiva-operations", ["migration", "backup"])]:
        for role in roles:
            # JSON Patch is required for CRDs without a strategic merge schema.
            patches.append(patch("SecretStore", role, namespace, [
                {"op": "replace", "path": "/spec/provider/gcpsm/projectID", "value": project},
                {"op": "replace", "path": "/spec/provider/gcpsm/auth/workloadIdentityFederation/audience", "value": audience},
                # The TokenRequest audience is distinct from the STS audience.
                {"op": "add", "path": "/spec/provider/gcpsm/auth/workloadIdentityFederation/serviceAccountRef/audiences", "value": [audience]},
            ]))
    patches.append(patch("CronJob", "database-export", "uchiva-operations", [
        {"op": "replace", "path": "/spec/suspend", "value": not args.enable_exports},
        {"op": "replace", "path": "/spec/jobTemplate/spec/template/spec/volumes/3/projected/sources/0/serviceAccountToken/audience", "value": audience},
    ]))
    application = {
        "apiVersion": "argoproj.io/v1alpha1", "kind": "Application",
        "metadata": {"name": "data-services", "namespace": "argocd"},
        "spec": {
            "project": "platform",
            "source": {"repoURL": "https://github.com/vhonta-dev/infra.git", "targetRevision": "main", "path": "gitops/platform/data-services", "kustomize": {"patches": patches}},
            "destination": {"server": "https://kubernetes.default.svc", "namespace": "uchiva-operations"},
            "syncPolicy": {"automated": {"prune": False, "selfHeal": True}, "syncOptions": ["ServerSideApply=true"]},
        },
    }
    print(json.dumps(application, indent=2))


if __name__ == "__main__":
    main()
