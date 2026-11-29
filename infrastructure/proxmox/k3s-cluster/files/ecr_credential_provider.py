#!/usr/bin/env python3

import json
import os
import re
import subprocess
import sys
import tempfile


AWS_REGION = "ap-northeast-1"
ROLE_ANNOTATION = "aws.yamada-factory.uk/ecr-role-arn"
ECR_HOST_PATTERN = re.compile(
    r"^(?P<account>\d{12})\.dkr\.ecr\.ap-northeast-1\.amazonaws\.com$"
)
ROLE_ARN_PATTERN = re.compile(r"^arn:aws:iam::(?P<account>\d{12}):role/.+$")
TOKEN_DURATION_SECONDS = 900


class ProviderError(Exception):
    pass


def _registry_host(image):
    if not isinstance(image, str) or not image:
        raise ProviderError("credential request must contain an image")

    host = image.split("/", 1)[0].split("@", 1)[0].split(":", 1)[0].lower()
    if not ECR_HOST_PATTERN.fullmatch(host):
        raise ProviderError("image registry is not an ECR registry in ap-northeast-1")
    return host


def _base_environment():
    env = os.environ.copy()
    for key in (
        "AWS_ACCESS_KEY_ID",
        "AWS_SECRET_ACCESS_KEY",
        "AWS_SESSION_TOKEN",
        "AWS_PROFILE",
        "AWS_WEB_IDENTITY_TOKEN_FILE",
        "AWS_ROLE_ARN",
    ):
        env.pop(key, None)

    env.update(
        {
            "AWS_CONFIG_FILE": "/dev/null",
            "AWS_SHARED_CREDENTIALS_FILE": "/dev/null",
            "AWS_EC2_METADATA_DISABLED": "true",
            "AWS_DEFAULT_REGION": AWS_REGION,
            "AWS_REGION": AWS_REGION,
            "AWS_PAGER": "",
        }
    )
    return env


def _run_aws(arguments, env, sensitive_values=()):
    try:
        result = subprocess.run(
            ["aws", *arguments],
            check=False,
            capture_output=True,
            text=True,
            env=env,
            timeout=30,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ProviderError(f"AWS CLI could not run: {error}") from error

    if result.returncode != 0:
        detail = result.stderr.strip()
        for secret in sensitive_values:
            if secret:
                detail = detail.replace(secret, "[REDACTED]")
        detail = detail[:500] if detail else "no error details returned"
        raise ProviderError(
            f"AWS CLI {' '.join(arguments[:2])} failed "
            f"(exit {result.returncode}): {detail}"
        )

    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise ProviderError(
            f"AWS CLI {' '.join(arguments[:2])} returned invalid JSON"
        ) from error


def _assume_role(role_arn, service_account_token):
    request = {
        "RoleArn": role_arn,
        "RoleSessionName": "kubelet-ecr-pull",
        "WebIdentityToken": service_account_token,
        "DurationSeconds": TOKEN_DURATION_SECONDS,
    }
    env = _base_environment()

    with tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", dir="/dev/shm", prefix="ecr-sts-", suffix=".json"
    ) as request_file:
        os.chmod(request_file.name, 0o600)
        json.dump(request, request_file)
        request_file.flush()
        response = _run_aws(
            [
                "sts",
                "assume-role-with-web-identity",
                "--cli-input-json",
                f"file://{request_file.name}",
                "--region",
                AWS_REGION,
                "--output",
                "json",
                "--no-cli-pager",
            ],
            env,
            sensitive_values=(service_account_token,),
        )

    credentials = response.get("Credentials")
    if not isinstance(credentials, dict):
        raise ProviderError("STS response did not contain credentials")

    required = ("AccessKeyId", "SecretAccessKey", "SessionToken")
    if any(not credentials.get(key) for key in required):
        raise ProviderError("STS response contained incomplete credentials")

    return credentials


def _create_ecr_bearer_token(credentials):
    env = _base_environment()
    env.update(
        {
            "AWS_ACCESS_KEY_ID": credentials["AccessKeyId"],
            "AWS_SECRET_ACCESS_KEY": credentials["SecretAccessKey"],
            "AWS_SESSION_TOKEN": credentials["SessionToken"],
        }
    )
    response = _run_aws(
        [
            "signin",
            "create-bearer-token",
            "--grant-type",
            "client_credentials",
            "--resource",
            "ecr.amazonaws.com",
            "--duration-seconds",
            str(TOKEN_DURATION_SECONDS),
            "--region",
            AWS_REGION,
            "--output",
            "json",
            "--no-cli-pager",
        ],
        env,
        sensitive_values=(
            credentials["AccessKeyId"],
            credentials["SecretAccessKey"],
            credentials["SessionToken"],
        ),
    )

    token = response.get("accessToken")
    try:
        expires_in = int(response.get("expiresIn", 0))
    except (TypeError, ValueError) as error:
        raise ProviderError("AWS Sign-In response contained an invalid expiry") from error

    if not token or expires_in <= 0:
        raise ProviderError("AWS Sign-In response did not contain a valid bearer token")
    return token, expires_in


def get_credentials(request):
    if not isinstance(request, dict):
        raise ProviderError("credential request must be a JSON object")

    host = _registry_host(request.get("image"))
    account_id = ECR_HOST_PATTERN.fullmatch(host).group("account")

    annotations = request.get("serviceAccountAnnotations")
    role_arn = annotations.get(ROLE_ANNOTATION) if isinstance(annotations, dict) else None
    token = request.get("serviceAccountToken")
    if not role_arn or not token:
        raise ProviderError(
            f"credential request requires {ROLE_ANNOTATION} and a ServiceAccount token"
        )

    role_match = ROLE_ARN_PATTERN.fullmatch(role_arn)
    if not role_match or role_match.group("account") != account_id:
        raise ProviderError("ECR registry and IAM role must belong to the same AWS account")

    credentials = _assume_role(role_arn, token)
    bearer_token, expires_in = _create_ecr_bearer_token(credentials)

    return {
        "apiVersion": "credentialprovider.kubelet.k8s.io/v1",
        "kind": "CredentialProviderResponse",
        "cacheKeyType": "Registry",
        "cacheDuration": f"{max(1, expires_in // 2)}s",
        "auth": {
            host: {
                "username": "AWS",
                "password": bearer_token,
            }
        },
    }


def main():
    try:
        request = json.load(sys.stdin)
        response = get_credentials(request)
        json.dump(response, sys.stdout, separators=(",", ":"))
        sys.stdout.write("\n")
        return 0
    except (ProviderError, json.JSONDecodeError, OSError) as error:
        print(f"ecr-credential-provider: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
