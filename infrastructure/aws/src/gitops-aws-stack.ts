import * as cdk from "aws-cdk-lib";
import * as iam from "aws-cdk-lib/aws-iam";
import { Construct } from "constructs";

interface GitOpsAwsStackProps extends cdk.StackProps {
  kubernetesOidcIssuer: string;
}

const PARAMETER_STORE_PREFIX = "/homelab/kubernetes/";
const EXTERNAL_SECRETS_SUBJECT =
  "system:serviceaccount:external-secrets:external-secrets";

export class GitOpsAwsStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props: GitOpsAwsStackProps) {
    super(scope, id, props);

    const issuer = new URL(props.kubernetesOidcIssuer);
    if (issuer.protocol !== "https:" || issuer.pathname !== "/" || issuer.search) {
      throw new Error(
        "kubernetesOidcIssuer must be an HTTPS origin without a path or query.",
      );
    }

    new iam.OpenIdConnectProvider(this, "GitHubActionsOidcProvider", {
      url: "https://token.actions.githubusercontent.com",
      clientIds: ["sts.amazonaws.com"],
    });

    const kubernetesProvider = new iam.OpenIdConnectProvider(
      this,
      "KubernetesOidcProvider",
      {
        url: props.kubernetesOidcIssuer,
        clientIds: ["sts.amazonaws.com"],
      },
    );
    const issuerHost = issuer.host;

    const externalSecretsRole = new iam.Role(
      this,
      "ExternalSecretsParameterStoreReadRole",
      {
        roleName: "KubernetesExternalSecretsParameterStoreReadRole",
        assumedBy: new iam.WebIdentityPrincipal(
          kubernetesProvider.openIdConnectProviderArn,
          {
            StringEquals: {
              [`${issuerHost}:aud`]: "sts.amazonaws.com",
              [`${issuerHost}:sub`]: EXTERNAL_SECRETS_SUBJECT,
            },
          },
        ),
        maxSessionDuration: cdk.Duration.hours(1),
      },
    );

    const parameterArn =
      `arn:${cdk.Aws.PARTITION}:ssm:${cdk.Aws.REGION}:` +
      `${cdk.Aws.ACCOUNT_ID}:parameter${PARAMETER_STORE_PREFIX}*`;
    externalSecretsRole.addToPolicy(
      new iam.PolicyStatement({
        actions: [
          "ssm:GetParameter",
          "ssm:GetParameters",
          "ssm:GetParametersByPath",
        ],
        resources: [parameterArn],
      }),
    );
    externalSecretsRole.addToPolicy(
      new iam.PolicyStatement({
        actions: ["kms:Decrypt"],
        resources: ["*"],
        conditions: {
          StringEquals: {
            "kms:ViaService": `ssm.${cdk.Aws.REGION}.amazonaws.com`,
          },
          StringLike: {
            "kms:EncryptionContext:PARAMETER_ARN": parameterArn,
          },
        },
      }),
    );

    new cdk.CfnOutput(this, "ExternalSecretsParameterStoreReadRoleArn", {
      value: externalSecretsRole.roleArn,
    });
    new cdk.CfnOutput(this, "KubernetesOidcProviderArn", {
      value: kubernetesProvider.openIdConnectProviderArn,
    });
    new cdk.CfnOutput(this, "ParameterStorePrefix", {
      value: PARAMETER_STORE_PREFIX,
    });
  }
}
