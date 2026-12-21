"""Upload a logical export, followed by its SHA-256 completion marker."""

import datetime
import hashlib
import json
import os
import pathlib
import urllib.parse
import urllib.request


def upload(bucket, name, token, body, size, content_type):
    query = urllib.parse.urlencode({"uploadType": "media", "name": name, "ifGenerationMatch": 0})
    request = urllib.request.Request(
        f"https://storage.googleapis.com/upload/storage/v1/b/{bucket}/o?{query}",
        data=body,
        headers={"Authorization": f"Bearer {token}", "Content-Type": content_type, "Content-Length": str(size)},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=300):
        pass


def main():
    payload = {
        "audience": os.environ["WORKLOAD_AUDIENCE"],
        "grantType": "urn:ietf:params:oauth:grant-type:token-exchange",
        "requestedTokenType": "urn:ietf:params:oauth:token-type:access_token",
        "scope": "https://www.googleapis.com/auth/cloud-platform",
        "subjectTokenType": "urn:ietf:params:oauth:token-type:jwt",
        "subjectToken": pathlib.Path("/var/run/workload/token").read_text(),
    }
    request = urllib.request.Request(
        "https://sts.googleapis.com/v1/token", data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"}, method="POST",
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        token = json.load(response)["access_token"]
    bucket = os.environ["EXPORT_BUCKET"]
    date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
    name = f"{date}/{os.environ['POD_UID']}.dump"
    dump = pathlib.Path("/export/database.dump")
    with dump.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
        stream.seek(0)
        upload(bucket, name, token, stream, dump.stat().st_size, "application/octet-stream")
    marker = f"{digest}  {name.rsplit('/', 1)[1]}\n".encode()
    upload(bucket, name + ".sha256", token, marker, len(marker), "text/plain")
    print("Logical export and checksum uploaded successfully.")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        raise SystemExit("Database export upload failed") from None
