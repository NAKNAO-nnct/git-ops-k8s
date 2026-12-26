# AWS Parameter Store and ESO

External Secrets Operator (ESO) synchronizes selected AWS Systems Manager Parameter Store `SecureString` values into Kubernetes Secrets. Parameter Store is authoritative; ESO syncs values one way into the cluster. No AWS credentials or secret values belong in this repository.

## Prerequisites and public Kubernetes OIDC

- The K3s cluster, Cilium, Argo CD, and the Cloudflare Tunnel application are installed.
- Configure AWS SSO or another local AWS CLI profile in WSL. Do not put access keys in this repository or chat.
- The public OIDC issuer must serve valid Kubernetes discovery and JWKS documents before creating the AWS OIDC provider.
- Use the `ap-northeast-1` AWS region.

In Cloudflare Zero Trust, configure the public hostname route:

- Hostname: `k8s-oidc.yamada-factory.uk`
- Service: `http://127.0.0.1:8080`

The route reaches the `oidc-proxy` sidecar in each `cloudflared` Pod over IPv4 loopback. The proxy validates TLS to the Kubernetes API using the cluster CA and only allows `GET /.well-known/openid-configuration` and `GET /openid/v1/jwks`; all other paths return 404. The K3s API servers allow anonymous authentication only on those two exact paths, and `oidc-public-access.yaml` grants only `get` on them to `system:unauthenticated`. Do not route this hostname directly to the Kubernetes API or add a catch-all API route.

K3s API servers must publish `https://k8s-oidc.yamada-factory.uk` as the ServiceAccount issuer and JWKS URI. Keep `https://kubernetes.default.svc.cluster.local` as an additional issuer for existing tokens. When changing this configuration on an existing cluster, apply it through a planned rolling restart: one worker at a time, then each server one at a time, verifying API and workload health between nodes. Sync the `cloudflare-tunnel` Argo CD application so the exact-path RBAC grant is present.

Verify the public endpoints before deploying the AWS stack:

```sh
curl -fsS https://k8s-oidc.yamada-factory.uk/.well-known/openid-configuration
curl -fsS https://k8s-oidc.yamada-factory.uk/openid/v1/jwks
curl -sS -o /dev/null -w '%{http_code}\n' https://k8s-oidc.yamada-factory.uk/api/v1/
```

The first two requests must return valid JSON and the last request must return 404.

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

The CDK stack creates a Kubernetes OIDC provider and an ESO role restricted to the `/homelab/kubernetes/` Parameter Store path, including KMS decrypt permission scoped to requests through SSM for that path. Record the `ExternalSecretsParameterStoreReadRoleArn` output locally. The `ClusterSecretStore` needs the AWS account ID and role ARN from the deployed stack; do not commit generated credentials or secret values.

## Install ESO and configure Parameter Store

Register and manually sync the pinned ESO chart application:

```sh
kubectl apply -f bootstrap/argocd/applications/external-secrets.yaml
```

The ESO CRD schemas exceed the client-side apply annotation size limit, so this Application uses `ServerSideApply=true`; keep that option enabled.

The ESO service account is annotated with the Parameter Store read role. The `ClusterSecretStore` uses that service account through `auth.jwt.serviceAccountRef`, so do not set a second `provider.aws.role`.

After ESO is healthy, register and manually sync the `aws-secrets` Application:

```sh
kubectl apply -f bootstrap/argocd/applications/aws-secrets.yaml
```

Manually sync `aws-secrets` in Argo CD. Verify all 18 parameter names and types without reading or printing values, then confirm every ExternalSecret is `Ready=True` and compare Kubernetes Secret key names only.

The expected parameter names are:

| Kubernetes Secret | Parameter Store names |
| --- | --- |
| `cert-manager/cloudflare-api-token` | `/homelab/kubernetes/cloudflare/api-token` |
| `cloudflare-tunnel/cloudflared` | `/homelab/kubernetes/cloudflare/tunnel-token` |
| `mattermost/mattermost-db` | `/homelab/kubernetes/mattermost/postgres-password`, `/homelab/kubernetes/mattermost/database-password` |
| `monitoring/grafana-cloud-credentials` | `/homelab/kubernetes/grafana-cloud/username`, `/homelab/kubernetes/grafana-cloud/password` |
| `opentelemetry/grafana-cloud-credentials` | `/homelab/kubernetes/grafana-cloud/username`, `/homelab/kubernetes/grafana-cloud/password` |
| `argocd/argocd-github-sso` | `/homelab/kubernetes/argocd/github-oauth-client-secret` |
| `argocd/github-app-repo-creds-naknao-nnct` | `/homelab/kubernetes/argocd/github-app/app-id`, `/homelab/kubernetes/argocd/github-app/installation-id/NAKNAO-nnct`, `/homelab/kubernetes/argocd/github-app/private-key` |
| `argocd/github-app-repo-creds-yamada-factory` | `/homelab/kubernetes/argocd/github-app/app-id`, `/homelab/kubernetes/argocd/github-app/installation-id/Yamada-Factory`, `/homelab/kubernetes/argocd/github-app/private-key` |
| `arc-runners/arc-github-app` | `/homelab/kubernetes/arc/github-app-id`, `/homelab/kubernetes/arc/github-app-installation-id`, `/homelab/kubernetes/arc/github-app-private-key` |
| `ceph-csi-operator-system/csi-rbd-secret` | `/homelab/kubernetes/ceph-csi/rbd-user-id`, `/homelab/kubernetes/ceph-csi/rbd-user-key` |
| `ceph-csi-operator-system/csi-cephfs-secret` | `/homelab/kubernetes/ceph-csi/cephfs-user-id`, `/homelab/kubernetes/ceph-csi/cephfs-user-key` |

The shared Argo CD GitHub App ID and each installation ID are `String` parameters. Its private key is a `SecureString`. All parameters must be in `ap-northeast-1`, the region configured in the `ClusterSecretStore`.

`bootstrap/aws-secrets/externalsecrets.yaml` maps those parameters to the existing Secret names and keys. ESO refreshes every hour; after rotating a Parameter Store value, restart its consuming workload so it reads the new value.

Secrets created automatically by cert-manager, including ACME account and certificate Secrets, are not included.
