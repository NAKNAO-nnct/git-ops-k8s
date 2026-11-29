import json
import pathlib
import subprocess
import sys
import unittest
from unittest.mock import patch


sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "files"))
import ecr_credential_provider as provider


class ECRCredentialProviderTests(unittest.TestCase):
    def test_requests_15_minute_tokens_and_returns_registry_credentials(self):
        role_arn = "arn:aws:iam::123456789012:role/KubernetesComiketEcrPullRole"
        service_account_token = "service-account-jwt"
        sts_credentials = {
            "AccessKeyId": "ASIAEXAMPLE",
            "SecretAccessKey": "secret-example",
            "SessionToken": "session-example",
        }
        cli_responses = [
            json.dumps({"Credentials": sts_credentials}),
            json.dumps({"accessToken": "ecr-bearer-token", "expiresIn": 900}),
        ]
        observed_calls = []

        def fake_run(command, **kwargs):
            observed_calls.append((command, kwargs))
            if command[1:3] == ["sts", "assume-role-with-web-identity"]:
                request_file = command[command.index("--cli-input-json") + 1]
                with open(request_file.removeprefix("file://"), encoding="utf-8") as file:
                    request = json.load(file)
                self.assertEqual(request["WebIdentityToken"], service_account_token)
                self.assertEqual(request["DurationSeconds"], 900)
            return subprocess.CompletedProcess(command, 0, cli_responses.pop(0), "")

        request = {
            "image": "123456789012.dkr.ecr.ap-northeast-1.amazonaws.com/comiket/api-v2:abc",
            "serviceAccountToken": service_account_token,
            "serviceAccountAnnotations": {
                provider.ROLE_ANNOTATION: role_arn,
            },
        }

        with patch.object(provider.subprocess, "run", side_effect=fake_run):
            response = provider.get_credentials(request)

        self.assertEqual(response["cacheDuration"], "450s")
        self.assertEqual(response["cacheKeyType"], "Registry")
        self.assertEqual(
            response["auth"],
            {
                "123456789012.dkr.ecr.ap-northeast-1.amazonaws.com": {
                    "username": "AWS",
                    "password": "ecr-bearer-token",
                }
            },
        )
        self.assertEqual(len(observed_calls), 2)
        self.assertIn("--duration-seconds", observed_calls[1][0])
        self.assertIn("900", observed_calls[1][0])

    def test_rejects_role_for_a_different_account_before_calling_aws(self):
        request = {
            "image": "123456789012.dkr.ecr.ap-northeast-1.amazonaws.com/comiket/api-v2:abc",
            "serviceAccountToken": "service-account-jwt",
            "serviceAccountAnnotations": {
                provider.ROLE_ANNOTATION:
                    "arn:aws:iam::999999999999:role/KubernetesComiketEcrPullRole",
            },
        }

        with patch.object(provider.subprocess, "run") as run:
            with self.assertRaisesRegex(provider.ProviderError, "same AWS account"):
                provider.get_credentials(request)

        run.assert_not_called()

    def test_rejects_missing_service_account_identity(self):
        request = {
            "image": "123456789012.dkr.ecr.ap-northeast-1.amazonaws.com/comiket/api-v2:abc",
        }

        with patch.object(provider.subprocess, "run") as run:
            with self.assertRaisesRegex(provider.ProviderError, "ServiceAccount token"):
                provider.get_credentials(request)

        run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
