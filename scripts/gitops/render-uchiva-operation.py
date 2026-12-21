#!/usr/bin/env python3
"""Render a reviewed, one-off Uchiva schema or snapshot import job."""

import argparse
import json
from pathlib import Path
import re


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("contract", type=Path, help="private platform delivery_contract")
    parser.add_argument("mode", choices=["migrate", "import", "receipts"])
    parser.add_argument("revision", help="reviewed 40-character application source SHA")
    parser.add_argument("digest", help="reviewed published image sha256 digest")
    args = parser.parse_args()
    registry = json.loads(args.contract.read_text())["registries"].get("uchiva", "")
    if (not re.fullmatch(r"europe-central2-docker\.pkg\.dev/[a-z][a-z0-9-]+/uchiva", registry)
            or not re.fullmatch(r"[a-f0-9]{40}", args.revision) or args.revision == "0" * 40
            or not re.fullmatch(r"sha256:[a-f0-9]{64}", args.digest) or args.digest == "sha256:" + "0" * 64):
        parser.error("The reviewed Uchiva registry, release source and published digest are required")
    # The operator streams protected input over the private kubectl exec path
    # into the ephemeral volume, then atomically renames the completion marker.
    if args.mode == "migrate":
        command = ["node", "apps/backend/dist/infrastructure/database/migrate.js"]
    elif args.mode == "import":
        command = ["sh", "-ec", "until [ -f /transfer/snapshot.json ]; do sleep 2; done; exec node deploy/migration-data.mjs import /transfer/snapshot.json"]
    else:
        command = ["sh", "-ec", "until [ -f /transfer/receipts-ready ]; do sleep 2; done; exec node apps/backend/dist/account-deletion/reconcile-receipts.js /transfer/receipts"]
    env = [{"name": key, "valueFrom": {"configMapKeyRef": {"name": "data-contract", "key": key}}}
           for key in ["PGHOST", "PGDATABASE", "PGSSLMODE", "PGSSLROOTCERT"]]
    env += [{"name": "PGUSER", "value": "uchiva_migration"},
            {"name": "PGPASSWORD", "valueFrom": {"secretKeyRef": {"name": "migration-db", "key": "password"}}},
            {"name": "NODE_OPTIONS", "value": "--max-old-space-size=320"}]
    volumes = [{"name": "ca", "configMap": {"name": "data-contract", "items": [{"key": "ca.pem", "path": "ca.pem"}]}},
               {"name": "transfer", "emptyDir": {"sizeLimit": "1Gi"}},
               {"name": "tmp", "emptyDir": {"sizeLimit": "64Mi"}}]
    mounts = [{"name": "ca", "mountPath": "/etc/postgresql-ca", "readOnly": True},
              {"name": "transfer", "mountPath": "/transfer"},
              {"name": "tmp", "mountPath": "/tmp"}]
    job = {"apiVersion": "batch/v1", "kind": "Job",
           "metadata": {"name": f"uchiva-{args.mode}-{args.revision[:12]}", "namespace": "uchiva-operations",
                        "annotations": {"platform.vhonta.dev/source-revision": args.revision}},
           "spec": {"backoffLimit": 0, "activeDeadlineSeconds": 1800, "ttlSecondsAfterFinished": 3600,
                    "template": {"spec": {"restartPolicy": "Never", "serviceAccountName": "migration", "automountServiceAccountToken": False,
                                          "securityContext": {"runAsNonRoot": True, "runAsUser": 1000, "runAsGroup": 1000, "fsGroup": 1000, "seccompProfile": {"type": "RuntimeDefault"}},
                                          "containers": [{"name": "operation", "image": f"{registry}/uchiva@{args.digest}",
                                                          "imagePullPolicy": "Always", "command": command, "env": env,
                                                          "securityContext": {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}},
                                                          "resources": {"requests": {"cpu": "150m", "memory": "192Mi", "ephemeral-storage": "1Gi"}, "limits": {"cpu": "400m", "memory": "448Mi", "ephemeral-storage": "2Gi"}},
                                                          "volumeMounts": mounts}], "volumes": volumes}}}}
    print(json.dumps(job, indent=2))


if __name__ == "__main__":
    main()
