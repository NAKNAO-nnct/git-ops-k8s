# AWS ECR and Parameter Store

This setup creates a private ECR repository for `Yamada-Factory/comiket-api-v2`, grants that GitHub repository push access through GitHub Actions OIDC, and configures K3s workloads to pull using short-lived AWS Sign-In bearer tokens. External Secrets Operator (ESO) synchronizes selected AWS Systems Manager Parameter Store `SecureString` values into Kubernetes Secrets.

No AWS credentials or secret values belong in this repository. The Parameter Store values are authoritative; ESO syncs them one way into Kubernetes.

## Prerequisites and order

- The K3s cluster, Cilium, Argo CD, and the Cloudflare Tunnel application are installed.
- Configure AWS SSO or another local AWS CLI profile in WSL. Do not put access keys in this repository or chat.
- The public OIDC issuer must serve valid Kubernetes discovery and JWKS documents before creating the AWS OIDC provider.
- Use the `ap-northeast-1` AWS region. The confirmed workload identity is `comiket/api-v2`.

The Cloudflare Tunnel is remotely managed. In Cloudflare Zero Trust, add a public hostname route:

- Hostname: `k8s-oidc.yamada-factory.uk`
- Service: `http://127.0.0.1:8080`

The route reaches the `oidc-proxy` sidecar in each `cloudflared` Pod over IPv4 loopback. `localhost` can resolve to `::1` in the tunnel connector, while the sidecar listens on IPv4. The proxy validates TLS to the Kubernetes API using the cluster CA and only allows `GET /.well-known/openid-configuration` and `GET /openid/v1/jwks`; all other paths return 404. The K3s API servers also allow anonymous authentication only on those two exact paths, and `oidc-public-access.yaml` grants only `get` on them to `system:unauthenticated`. Do not route this hostname directly to the Kubernetes API or add a catch-all API route.

## K3s node configuration

The OpenTofu configuration now sets the public ServiceAccount issuer on K3s servers and configures the kubelet ECR credential provider on all nodes. The provider requests an STS web-identity session and a global ECR bearer token with a 900-second lifetime. Kubelet caches the result for at most half of the token lifetime.

Cloud-init installs `awscli` and writes the provider files only when a VM is first initialized. Updating the Cloud-init snippet does **not** apply these settings to already-running VMs. For the existing cluster, use a planned rolling procedure:

1. Run `tofu fmt -check`, `tofu validate`, and `tofu plan` in `infrastructure/proxmox/k3s-cluster/`. Stop if the plan replaces a VM unexpectedly.
2. On each node, install AWS CLI v2 using the signed installer procedure in `main.tf` (the AWS signing-key fingerprint is pinned there), install `python3`, and copy the provider script and kubelet provider config from `infrastructure/proxmox/k3s-cluster/files/` to the paths configured in `main.tf`.
3. Add the configured kubelet arguments to every node. On each server, copy `files/oidc-authentication-config.yaml` to `/etc/rancher/k3s/authentication-config.yaml`. Set `service-account-issuer=https://k8s-oidc.yamada-factory.uk` first, retain `service-account-issuer=https://kubernetes.default.svc.cluster.local` as an additional accepted issuer for existing tokens, set `service-account-jwks-uri=https://k8s-oidc.yamada-factory.uk/openid/v1/jwks`, and set `authentication-config=/etc/rancher/k3s/authentication-config.yaml` in the API-server arguments.
4. Restart and verify one worker at a time, then restart the three servers one at a time. Confirm the API and all workloads are healthy before proceeding to the next node.
5. Sync the `cloudflare-tunnel` Argo CD application so the exact-path RBAC grant in `bootstrap/cloudflared/oidc-public-access.yaml` is applied.
6. Check the Cloudflare hostname before deploying the AWS stack:

   ```sh
   curl -fsS https://k8s-oidc.yamada-factory.uk/.well-known/openid-configuration
   curl -fsS https://k8s-oidc.yamada-factory.uk/openid/v1/jwks
   curl -sS -o /dev/null -w '%{http_code}\n' https://k8s-oidc.yamada-factory.uk/api/v1/
   ```

   The first two requests must return valid JSON and the last request must return 404.

The bootstrap verifies that the installed AWS CLI supports `signin create-bearer-token --duration-seconds`. No static AWS credentials are installed on the nodes.

## Deploy AWS resources

From WSL, configure and verify a local AWS profile first:

```sh
aws sts get-caller-identity
cd infrastructure/aws
npm ci
npm run build
npx cdk synth
npx cdk bootstrap aws://<account-id>/ap-northeast-1
npx cdk deploy
```

The CDK stack creates:

- ECR repository `comiket/api-v2` with image scanning and retention on stack deletion.
- A GitHub Actions OIDC role restricted to `Yamada-Factory/comiket-api-v2` on `main`, with push permission only for this repository.
- A Kubernetes OIDC provider and a pull role restricted to `system:serviceaccount:comiket:api-v2`. The role can pull only `comiket/api-v2` and request ECR global bearer tokens.
- An ESO role restricted to the `/homelab/kubernetes/` Parameter Store path, including KMS decrypt permission scoped to requests through SSM for that path.
- A one-time migration role that can write only the 14 listed parameter names and can be assumed only by the temporary migration ServiceAccounts. Remove it after migration.

Record the CDK outputs locally. Configure the target repository's workflow with `permissions: id-token: write` and `contents: read`, then use `GitHubActionsEcrPushRoleArn` with `aws-actions/configure-aws-credentials`. Use `EcrRepositoryUri` as the build/push destination. The role trust permits the `main` branch only.

After deployment, add the `KubernetesEcrPullRoleArn` output to the `api-v2` ServiceAccount in the workload repository:

```yaml
metadata:
  name: api-v2
  namespace: comiket
  annotations:
    aws.yamada-factory.uk/ecr-role-arn: arn:aws:iam::<account-id>:role/KubernetesComiketEcrPullRole
```

The annotation key must match `bootstrap`'s kubelet credential-provider config. The ECR registry account in the image URI must match the role account.

## Install ESO and configure Parameter Store

Register and manually sync the pinned ESO chart application:

```sh
kubectl apply -f bootstrap/argocd/applications/external-secrets.yaml
```

The ESO CRD schemas exceed the client-side apply annotation size limit, so this Application uses `ServerSideApply=true`; keep that option enabled.

The ESO service account is annotated with the Parameter Store read role. The `ClusterSecretStore` uses that service account through `auth.jwt.serviceAccountRef`, so do not set a second `provider.aws.role`.

After ESO is healthy, register the temporary migration Application:

```sh
kubectl apply -f bootstrap/argocd/applications/aws-secrets-migration.yaml
```

Manually sync `aws-secrets-migration` in Argo CD and wait for all seven Jobs to complete. Each init container reads only the referenced key from its namespace's existing Secret and writes that value as a `SecureString`; the value is mounted read-only and is not included in command arguments or logs. The migration role is restricted to the parameter names below.

Verify only parameter names and types in Parameter Store; do not read or print values. Once all 14 parameters exist:

1. Remove the migration Application from Argo CD, and delete `bootstrap/argocd/applications/aws-secrets-migration.yaml` and `bootstrap/aws-secrets-migration/`.
2. Remove the temporary migration role from the CDK stack and deploy the stack again.
3. Keep the final ClusterSecretStore and ExternalSecrets manifests, then register and manually sync `bootstrap/argocd/applications/aws-secrets.yaml`.
4. Verify every ExternalSecret is `Ready=True` and compare key names only.

The expected parameter names are:

| Kubernetes Secret | Parameter Store names |
| --- | --- |
| `cert-manager/cloudflare-api-token` | `/homelab/kubernetes/cloudflare/api-token` |
| `cloudflare-tunnel/cloudflared` | `/homelab/kubernetes/cloudflare/tunnel-token` |
| `mattermost/mattermost-db` | `/homelab/kubernetes/mattermost/postgres-password`, `/homelab/kubernetes/mattermost/database-password` |
| `monitoring/grafana-cloud-credentials` | `/homelab/kubernetes/grafana-cloud/username`, `/homelab/kubernetes/grafana-cloud/password` |
| `argocd/argocd-github-sso` | `/homelab/kubernetes/argocd/github-oauth-client-secret` |
| `arc-runners/arc-github-app` | `/homelab/kubernetes/arc/github-app-id`, `/homelab/kubernetes/arc/github-app-installation-id`, `/homelab/kubernetes/arc/github-app-private-key` |
| `ceph-csi-operator-system/csi-rbd-secret` | `/homelab/kubernetes/ceph-csi/rbd-user-id`, `/homelab/kubernetes/ceph-csi/rbd-user-key` |
| `ceph-csi-operator-system/csi-cephfs-secret` | `/homelab/kubernetes/ceph-csi/cephfs-user-id`, `/homelab/kubernetes/ceph-csi/cephfs-user-key` |

`bootstrap/aws-secrets/externalsecrets.yaml` maps those parameters to the existing Secret names and keys. Verify every `ExternalSecret` reports `Ready=True` and compare key names (not values) before retiring the old `set-*.ps1` Secret-writing scripts. ESO refreshes every hour; after rotating an environment-backed Secret, restart its consuming workload so it reads the new value.

Secrets created automatically by cert-manager, including ACME account and certificate Secrets, are not included.
