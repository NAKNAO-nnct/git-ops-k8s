import * as cdk from "aws-cdk-lib";
import * as ecr from "aws-cdk-lib/aws-ecr";
import * as iam from "aws-cdk-lib/aws-iam";
import { Construct } from "constructs";

interface GitOpsAwsStackProps extends cdk.StackProps {
  kubernetesOidcIssuer: string;
}

const ECR_REPOSITORY_NAME = "comiket/api-v2";
const GITHUB_REPOSITORY = "Yamada-Factory/comiket-api-v2";
const PARAMETER_STORE_PREFIX = "/homelab/kubernetes/";
const KUBERNETES_PULL_SUBJECT = "system:serviceaccount:comiket:api-v2";
const EXTERNAL_SECRETS_SUBJECT =
  "system:serviceaccount:external-secrets:external-secrets";
const SECRET_MIGRATION_SUBJECTS = [
  "system:serviceaccount:cert-manager:ssm-secret-migrator",
  "system:serviceaccount:cloudflare-tunnel:ssm-secret-migrator",
  "system:serviceaccount:mattermost:ssm-secret-migrator",
  "system:serviceaccount:monitoring:ssm-secret-migrator",
  "system:serviceaccount:argocd:ssm-secret-migrator",
  "system:serviceaccount:arc-runners:ssm-secret-migrator",
  "system:serviceaccount:ceph-csi-operator-system:ssm-secret-migrator",
];
const SECRET_MIGRATION_PARAMETERS = [
  "/homelab/kubernetes/cloudflare/api-token",
  "/homelab/kubernetes/cloudflare/tunnel-token",
  "/homelab/kubernetes/mattermost/postgres-password",
  "/homelab/kubernetes/mattermost/database-password",
  "/homelab/kubernetes/grafana-cloud/username",
  "/homelab/kubernetes/grafana-cloud/password",
  "/homelab/kubernetes/argocd/github-oauth-client-secret",
  "/homelab/kubernetes/arc/github-app-id",
  "/homelab/kubernetes/arc/github-app-installation-id",
  "/homelab/kubernetes/arc/github-app-private-key",
  "/homelab/kubernetes/ceph-csi/rbd-user-id",
  "/homelab/kubernetes/ceph-csi/rbd-user-key",
  "/homelab/kubernetes/ceph-csi/cephfs-user-id",
  "/homelab/kubernetes/ceph-csi/cephfs-user-key",
];

export class GitOpsAwsStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props: GitOpsAwsStackProps) {
    super(scope, id, props);

    const issuer = new URL(props.kubernetesOidcIssuer);
    if (issuer.protocol !== "https:" || issuer.pathname !== "/" || issuer.search) {
      throw new Error(
        "kubernetesOidcIssuer must be an HTTPS origin without a path or query.",
      );
    }

    const repository = new ecr.Repository(this, "ComiketApiV2Repository", {
      repositoryName: ECR_REPOSITORY_NAME,
      imageScanOnPush: true,
      removalPolicy: cdk.RemovalPolicy.RETAIN,
    });

    const githubProvider = new iam.OpenIdConnectProvider(
      this,
      "GitHubActionsOidcProvider",
      {
        url: "https://token.actions.githubusercontent.com",
        clientIds: ["sts.amazonaws.com"],
      },
    );

    const githubActionsRole = new iam.Role(this, "GitHubActionsEcrPushRole", {
      roleName: "GitOpsComiketEcrPushRole",
      assumedBy: new iam.WebIdentityPrincipal(
        githubProvider.openIdConnectProviderArn,
        {
          StringEquals: {
            "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
            "token.actions.githubusercontent.com:sub":
              `repo:${GITHUB_REPOSITORY}:ref:refs/heads/main`,
          },
        },
      ),
      maxSessionDuration: cdk.Duration.hours(1),
    });
    githubActionsRole.addToPolicy(
      new iam.PolicyStatement({
        actions: [
          "ecr:BatchCheckLayerAvailability",
          "ecr:CompleteLayerUpload",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart",
        ],
        resources: [repository.repositoryArn],
      }),
    );
    githubActionsRole.addToPolicy(
      new iam.PolicyStatement({
        actions: ["ecr:GetAuthorizationToken"],
        resources: ["*"],
      }),
    );

    const kubernetesProvider = new iam.OpenIdConnectProvider(
      this,
      "KubernetesOidcProvider",
      {
        url: props.kubernetesOidcIssuer,
        clientIds: ["sts.amazonaws.com"],
      },
    );
    const issuerHost = issuer.host;

    const ecrPullRole = new iam.Role(this, "KubernetesEcrPullRole", {
      roleName: "KubernetesComiketEcrPullRole",
      assumedBy: new iam.WebIdentityPrincipal(
        kubernetesProvider.openIdConnectProviderArn,
        {
          StringEquals: {
            [`${issuerHost}:aud`]: "sts.amazonaws.com",
            [`${issuerHost}:sub`]: KUBERNETES_PULL_SUBJECT,
          },
        },
      ),
    });
    ecrPullRole.addToPolicy(
      new iam.PolicyStatement({
        actions: [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
        ],
        resources: [repository.repositoryArn],
      }),
    );
    ecrPullRole.addToPolicy(
      new iam.PolicyStatement({
        actions: ["signin:CreateBearerToken"],
        resources: [
          `arn:${cdk.Aws.PARTITION}:signin:*:*:service-principal/ecr.amazonaws.com`,
        ],
      }),
    );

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

    const secretMigrationRole = new iam.Role(
      this,
      "KubernetesSecretMigrationRole",
      {
        roleName: "KubernetesSecretMigrationRole",
        assumedBy: new iam.WebIdentityPrincipal(
          kubernetesProvider.openIdConnectProviderArn,
          {
            StringEquals: {
              [`${issuerHost}:aud`]: "sts.amazonaws.com",
              [`${issuerHost}:sub`]: SECRET_MIGRATION_SUBJECTS,
            },
          },
        ),
        maxSessionDuration: cdk.Duration.hours(1),
      },
    );
    secretMigrationRole.addToPolicy(
      new iam.PolicyStatement({
        actions: ["ssm:PutParameter"],
        resources: SECRET_MIGRATION_PARAMETERS.map(
          (parameterName) =>
            `arn:${cdk.Aws.PARTITION}:ssm:${cdk.Aws.REGION}:` +
            `${cdk.Aws.ACCOUNT_ID}:parameter${parameterName}`,
        ),
      }),
    );

    new cdk.CfnOutput(this, "EcrRepositoryUri", {
      value: repository.repositoryUri,
    });
    new cdk.CfnOutput(this, "GitHubActionsEcrPushRoleArn", {
      value: githubActionsRole.roleArn,
    });
    new cdk.CfnOutput(this, "KubernetesEcrPullRoleArn", {
      value: ecrPullRole.roleArn,
    });
    new cdk.CfnOutput(this, "ExternalSecretsParameterStoreReadRoleArn", {
      value: externalSecretsRole.roleArn,
    });
    new cdk.CfnOutput(this, "KubernetesSecretMigrationRoleArn", {
      value: secretMigrationRole.roleArn,
    });
    new cdk.CfnOutput(this, "KubernetesOidcProviderArn", {
      value: kubernetesProvider.openIdConnectProviderArn,
    });
    new cdk.CfnOutput(this, "ParameterStorePrefix", {
      value: PARAMETER_STORE_PREFIX,
    });
  }
}
