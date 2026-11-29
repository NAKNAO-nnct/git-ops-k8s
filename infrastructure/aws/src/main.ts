import * as cdk from "aws-cdk-lib";
import { GitOpsAwsStack } from "./gitops-aws-stack.ts";

const app = new cdk.App();
const region = app.node.tryGetContext("region") ?? "ap-northeast-1";
const kubernetesOidcIssuer =
  app.node.tryGetContext("kubernetesOidcIssuer") ??
  "https://k8s-oidc.yamada-factory.uk";

new GitOpsAwsStack(app, "GitOpsAwsStack", {
  env: {
    account: process.env.CDK_DEFAULT_ACCOUNT,
    region,
  },
  kubernetesOidcIssuer,
});
