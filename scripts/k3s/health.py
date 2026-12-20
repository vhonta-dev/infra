#!/usr/bin/env python3
"""Publish aggregate cluster health, without workload names or payloads."""

import datetime
import json
import subprocess
import urllib.request


def metadata(path):
    request = urllib.request.Request(
        f"http://169.254.169.254/computeMetadata/v1/{path}",
        headers={"Metadata-Flavor": "Google"},
    )
    with urllib.request.urlopen(request, timeout=5) as response:
        return response.read().decode()


def kubectl(*args):
    return subprocess.run(
        ["/usr/local/bin/k3s", "kubectl", "--request-timeout=10s", *args],
        capture_output=True,
        text=True,
        timeout=15,
    )


def main():
    try:
        ready = kubectl("get", "--raw=/readyz").returncode == 0
        values = {"api_ready": int(ready)}
        if ready:
            pods = kubectl("get", "pods", "--all-namespaces", "-o", "json")
            if pods.returncode == 0:
                values["unready_pods"] = sum(
                    pod["status"].get("phase") != "Succeeded"
                    and not any(
                        condition["type"] == "Ready" and condition["status"] == "True"
                        for condition in pod["status"].get("conditions", [])
                    )
                    for pod in json.loads(pods.stdout)["items"]
                )
    except subprocess.TimeoutExpired:
        values = {"api_ready": 0}

    project = metadata("project/project-id")
    instance_id = metadata("instance/id")
    zone = metadata("instance/zone").split("/")[-1]
    token = json.loads(metadata("instance/service-accounts/default/token"))["access_token"]
    timestamp = datetime.datetime.now(datetime.timezone.utc).isoformat()
    resource = {
        "type": "gce_instance",
        "labels": {"project_id": project, "instance_id": instance_id, "zone": zone},
    }
    series = [
        {
            "metric": {"type": f"custom.googleapis.com/k3s/{name}"},
            "resource": resource,
            "points": [{"interval": {"endTime": timestamp}, "value": {"int64Value": str(value)}}],
        }
        for name, value in values.items()
    ]
    request = urllib.request.Request(
        f"https://monitoring.googleapis.com/v3/projects/{project}/timeSeries",
        data=json.dumps({"timeSeries": series}).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=15):
        pass


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Local systemd records failure status; avoid logging payloads or tokens.
        raise SystemExit("K3s health metric publication failed") from None
