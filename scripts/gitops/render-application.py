#!/usr/bin/env python3
"""Render the private deployment Application without overriding its reviewed digest."""

import argparse
import json
from pathlib import Path
import re


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("contract", type=Path, help="platform output -json delivery_contract")
    parser.add_argument("app", help="Enrolled app and AppProject name")
    parser.add_argument("images", nargs="+", help="Enrolled image package name(s), e.g. validation")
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
