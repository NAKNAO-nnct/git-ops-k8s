#!/usr/bin/env python3
import json
import subprocess
import sys
from urllib.parse import urlsplit


def read_parameter():
    result = subprocess.run(
        [
            "aws",
            "ssm",
            "get-parameter",
            "--name",
            "/homelab/grafana/loki/s3",
            "--with-decryption",
            "--profile",
            "cdk-deploy",
            "--region",
            "ap-northeast-1",
            "--query",
            "Parameter.Value",
            "--output",
            "text",
        ],
        capture_output=True,
        text=True,
    )
    if result.returncode:
        raise RuntimeError("Could not read the Loki S3 parameter using AWS CLI.")
    return json.loads(result.stdout)


def environment_content(data):
    required = ("endpoint", "bucket", "region", "access_key", "secret_key", "use_path_style")
    if any(key not in data for key in required):
        raise ValueError("The Loki S3 parameter is missing required fields.")

    endpoint = urlsplit(data["endpoint"])
    if (
        endpoint.scheme not in ("http", "https")
        or not endpoint.hostname
        or endpoint.username
        or endpoint.password
        or endpoint.path not in ("", "/")
        or endpoint.query
        or endpoint.fragment
    ):
        raise ValueError("The Loki S3 endpoint must be an http(s) URL without credentials or a path.")

    for key in ("bucket", "region", "access_key", "secret_key"):
        value = data[key]
        if not isinstance(value, str) or not value or any(char in value for char in ("\n", "\r", "\0")):
            raise ValueError(f"The Loki S3 parameter field {key} must be a non-empty single-line string.")
    if not isinstance(data["use_path_style"], bool):
        raise ValueError("The Loki S3 parameter field use_path_style must be a boolean.")

    values = {
        "LOKI_S3_ENDPOINT": endpoint.netloc,
        "LOKI_S3_BUCKET": data["bucket"],
        "LOKI_S3_REGION": data["region"],
        "LOKI_S3_ACCESS_KEY": data["access_key"],
        "LOKI_S3_SECRET_KEY": data["secret_key"],
        "LOKI_S3_INSECURE": str(endpoint.scheme == "http").lower(),
        "LOKI_S3_USE_PATH_STYLE": str(data["use_path_style"]).lower(),
    }
    quote = chr(39)
    lines = []
    for key, value in values.items():
        if isinstance(value, str):
            value = quote + value.replace("\\", "\\\\").replace(quote, "\\" + quote) + quote
        lines.append(f"{key}={value}")
    return "\n".join(lines) + "\n"


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 configure-loki-s3.py ubuntu@<observability-vm>")

    try:
        content = environment_content(read_parameter())
    except (RuntimeError, ValueError, json.JSONDecodeError) as error:
        raise SystemExit(str(error)) from None

    target = sys.argv[1]
    subprocess.run(
        ["ssh", target, "sudo install -d -o root -g root -m 0700 /etc/observability"],
        check=True,
    )
    subprocess.run(
        [
            "ssh",
            target,
            "sudo sh -c 'umask 077; cat > /etc/observability/loki-s3.env.tmp; "
            "chmod 0600 /etc/observability/loki-s3.env.tmp; "
            "mv /etc/observability/loki-s3.env.tmp /etc/observability/loki-s3.env'",
        ],
        input=content,
        text=True,
        check=True,
    )
    subprocess.run(
        [
            "ssh",
            target,
            "sudo docker compose --env-file /etc/observability/grafana.env "
            "-f /opt/observability/compose.yaml up -d loki",
        ],
        check=True,
    )
    print(f"Updated Loki S3 credentials and started Loki on {target}.")


if __name__ == "__main__":
    main()
