#!/usr/bin/env python3
"""Render the private deployment Application without overriding its reviewed digest."""

import argparse
import json
from pathlib import Path
import re


def uchiva_patches(parser, args, registry):
    if args.images != ["uchiva"] or not all((args.workload_contract, args.identity_contract, args.owner_uid_file)):
        parser.error("Uchiva requires its single reviewed image package, workload and identity contracts, and protected owner UID file")
    workload = json.loads(args.workload_contract.read_text())
    identity = json.loads(args.identity_contract.read_text())
    project = workload["project_id"]
    number = workload["project_number"]
    audience = f"//iam.googleapis.com/projects/{number}/locations/global/workloadIdentityPools/k3s-workloads/providers/k3s-issuer"
    identity_project = "vhonta-uchiva-auth"
    impersonation = f"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/uchiva-identity-runtime@{identity_project}.iam.gserviceaccount.com:generateAccessToken"
    if (not re.fullmatch(r"[0-9]+", number) or workload["audience"] != audience
            or registry != f"europe-central2-docker.pkg.dev/{project}/uchiva"
            or identity["project_id"] != identity_project
            or identity["issuer"] != f"https://securetoken.google.com/{identity_project}"
            or identity["audience"] != identity_project
            or identity["auth_domain"] != "auth.uchiva.vhonta.dev"
            or identity["workload_audience"] != audience
            or identity["impersonation_url"] != impersonation):
        parser.error("Use the matching reviewed Uchiva GCS and Firebase federation contracts")
    if args.owner_uid_file.stat().st_mode & 0o077:
        parser.error("Owner UID file must be access-restricted (0600)")
    uid = args.owner_uid_file.read_text().strip()
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", uid):
        parser.error("Supply the independently verified production owner Firebase UID")
    credential = {
        "type": "external_account", "audience": audience,
        "subject_token_type": "urn:ietf:params:oauth:token-type:jwt",
        "token_url": "https://sts.googleapis.com/v1/token",
        "service_account_impersonation_url": impersonation,
        "credential_source": {"file": "/var/run/workload/token"},
    }
    config = {"apiVersion": "v1", "kind": "ConfigMap",
        "metadata": {"name": "identity-contract", "namespace": "uchiva"},
        "data": {"FIREBASE_PROJECT_ID": identity_project, "UCHIVA_OWNER_FIREBASE_UID": uid,
                 "credentials.json": json.dumps(credential)}}
    token_volume = [{"name": "workload-token", "projected": {"sources": [
        {"serviceAccountToken": {"audience": audience, "expirationSeconds": 600, "path": "token"}}
    ]}}]
    token = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": "uchiva", "namespace": "uchiva"},
        "spec": {"template": {"spec": {"volumes": token_volume}}}}
    cron_token = {"apiVersion": "batch/v1", "kind": "CronJob", "metadata": {"name": "uchiva-housekeeping", "namespace": "uchiva"},
        "spec": {"jobTemplate": {"spec": {"template": {"spec": {"volumes": token_volume}}}}}}
    return [{"target": {"kind": kind, "name": name, "namespace": "uchiva"}, "patch": json.dumps(value)}
            for kind, name, value in [
                ("ConfigMap", "identity-contract", config),
                ("Deployment", "uchiva", token),
                ("CronJob", "uchiva-housekeeping", cron_token),
            ]]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("contract", type=Path, help="platform output -json delivery_contract")
    parser.add_argument("app", help="Enrolled app and AppProject name")
    parser.add_argument("images", nargs="+", help="Enrolled image package name(s), e.g. validation")
    parser.add_argument("--workload-contract", type=Path, help="Private bootstrap data_workload_contract")
    parser.add_argument("--identity-contract", type=Path, help="Private bootstrap uchiva_identity_contract")
    parser.add_argument("--owner-uid-file", type=Path, help="Protected independently verified owner UID file")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z][a-z0-9-]{0,62}", args.app):
        parser.error("Use a reviewed app namespace")
    if not all(re.fullmatch(r"[a-z0-9][a-z0-9._-]*", image) for image in args.images):
        parser.error("Use a reviewed image package name")
    source_path = Path(__file__).resolve().parents[2] / "gitops" / "apps" / args.app / "kustomization.yaml"
    if not source_path.is_file():
        parser.error("The reviewed app desired state must exist in the checkout")
    registry = json.loads(args.contract.read_text())["registries"].get(args.app, "")
    if not re.fullmatch(rf"europe-central2-docker\.pkg\.dev/[a-z][a-z0-9-]+/{args.app}", registry):
        parser.error("Use the verified Warsaw registry allocation")
    # The operator applies this only after the digest PR is merged. A newName
    # override retains the digest from the public Kustomize source.
    source = {
        "repoURL": "https://github.com/vhonta-dev/infra.git", "targetRevision": "main",
        "path": f"gitops/apps/{args.app}",
        "kustomize": {"images": [f"registry.invalid/{args.app}/{image}={registry}/{image}" for image in args.images]},
    }
    if args.app == "uchiva":
        source["kustomize"]["patches"] = uchiva_patches(parser, args, registry)
    elif args.workload_contract or args.identity_contract or args.owner_uid_file:
        parser.error("The Uchiva identity inputs may only configure its own application")
    application = {
        "apiVersion": "argoproj.io/v1alpha1", "kind": "Application",
        "metadata": {"name": args.app, "namespace": "argocd"},
        "spec": {
            "project": args.app, "source": source,
            "destination": {"server": "https://kubernetes.default.svc", "namespace": args.app},
            "revisionHistoryLimit": 5,
            "syncPolicy": {"automated": {"prune": True, "selfHeal": True}, "syncOptions": ["ServerSideApply=true", "FailOnSharedResource=true"]},
        },
    }
    print(json.dumps(application, indent=2))


if __name__ == "__main__":
    main()
