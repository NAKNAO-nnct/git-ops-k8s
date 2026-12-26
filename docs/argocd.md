# Argo CD bootstrap

この repository は Argo CD control plane の bootstrap 手順と、Argo CD 自身を管理する Application を用意しています。tenant workload は含みません。K3s cluster が利用可能になってから実行してください。

## Install

まず `kubectl config current-context` と `kubectl get nodes` で対象 cluster を確認し、全 node が `Ready` であることを確認します。Argo CD の公式 install manifest は release `v3.6.4` に固定しています。

```sh
kubectl apply -f bootstrap/argocd/namespace.yaml
kubectl apply --server-side --force-conflicts -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.4/manifests/install.yaml
kubectl -n argocd rollout status deployment/argocd-server --timeout=10m
kubectl -n argocd get pods
```

Server-side apply is required because the ApplicationSet CRD exceeds the client-side apply annotation limit. `--force-conflicts` also permits migration if a previous client-side apply partially created resources.

## Upgrade

The cluster was previously installed from the official `install.yaml` manifest at `v3.6.1`. The current pinned release is `v3.6.4`, a patch update on the same minor release line. Review the [v3.6.4 release notes](https://github.com/argoproj/argo-cd/releases/tag/v3.6.4) before applying it.

Argo CD is managed by the `argocd-self` Application in `bootstrap/argocd/self-managed`. For a new installation, first install Argo CD with the command in the Install section, then register this Application once in the Argo CD UI. For the existing `v3.6.1` installation, register it the same way to apply the pinned `v3.6.4` manifest:

- Application name: `argocd-self`
- Project: `default`
- Repository URL: `https://github.com/NAKNAO-nnct/git-ops-k8s.git`
- Target revision: `main`
- Path: `bootstrap/argocd/self-managed`
- Destination cluster: `https://kubernetes.default.svc`
- Destination namespace: `argocd`
- Enable automated sync and the `ServerSideApply=true` sync option.

The source includes the pinned official Argo CD manifest, the `argocd-self` Application itself, and the Grafana Cloud OTLP child Applications, so Git remains the source of truth for these Application configurations. Pruning and self-healing for `argocd-self` are intentionally disabled. For future upgrades, review the release notes and update the version in `bootstrap/argocd/self-managed/kustomization.yaml`; the Application will sync the new manifest automatically. Versions remain explicitly pinned rather than tracking upstream `latest`.

An Argo CD version update rolls out control-plane components. The UI/API may be briefly unavailable during the rollout, while managed workloads continue running.

## Access

初期セットアップ時は port-forward でアクセスできます。

```sh
kubectl -n argocd port-forward service/argocd-server 8080:443
```

ブラウザーで `https://127.0.0.1:8080` を開きます。初期 `admin` password は `argocd-initial-admin-secret` にあります。取得・変更後の認証情報は安全な secret manager 等に保存し、Git やログに残さないでください。

LAN からは `argocd.ingress.misosiru.uk` を Traefik の VIP `172.26.27.240` に向けてアクセスできます。Cloudflare の `*.ingress.misosiru.uk` は DNS-only の A レコードとして VIP を指し、Ingress は `letsencrypt-cloudflare` で証明書を発行します。Traefik から Argo CD への HTTPS 接続に必要な `argocd-server` Service の注釈は `bootstrap/argocd/self-managed/kustomization.yaml` で管理し、`ServersTransport` と Ingress は `bootstrap/argocd/ingress/argocd-internal.yaml` で管理します。Service の二重管理による注釈の消失を防ぐため、`argocd-internal-ingress` Application は Service を管理しません。Cloudflare Access は経由しないため、LAN 内からのアクセスにも Argo CD の認証が必要です。`argocd-internal-ingress` Application は `bootstrap/argocd/applications/argocd-internal-ingress.yaml` から登録して同期します。

Cloudflare Tunnel 用の Argo CD `Application` は [Cloudflare Tunnel 手順](cloudflare-tunnel.md)に従って登録します。Grafana Cloud Kubernetes Monitoring と OpenTelemetry Collector は[手順](grafana-cloud.md)を確認して登録します。Ingress / 証明書基盤の追加手順は[こちら](ingress.md)です。Actions Runner Controller と Ceph 一時ボリュームは[GitHub Actions runner 手順](github-actions-runners.md)を確認してください。その他のアプリケーションを追加する際は、repository URL、branch、project、destination namespace、同期・prune 方針を確認した `Application` を別途作成します。初期状態ではアプリを自動同期・削除しません。Cloudflare Tunnel は自動同期しますが prune は無効です。Grafana Cloud OTLP receiver の Applications は GitHub の更新を自動同期し、prune と self-heal を有効にします。

## GitHub SSO

組織所有の GitHub OAuth App を作成し、以下を設定します。Wildcard URI と Device Flow は不要です。

- Homepage URL: `https://argocd.ingress.misosiru.uk`
- Authorization callback URLs:
  - `https://argocd.wantan.men/api/dex/callback`
  - `https://argocd.ingress.misosiru.uk/api/dex/callback`

Client secret は Git に保存せず、PowerShell の secure prompt から Secret として登録します。GitHub connector と read-only の既定 RBAC 設定は、それぞれ `bootstrap/argocd/self-managed/github-sso-config.yaml` と `bootstrap/argocd/self-managed/github-rbac-config.yaml` で管理し、`argocd-self` の overlay から適用します。`argocd-self` 登録前の初回 bootstrap では以下を実行し、登録後の設定変更は Git に反映して自動同期させます。

```powershell
.\bootstrap\argocd\set-github-sso-secret.ps1
kubectl apply -f bootstrap/argocd/self-managed/github-sso-config.yaml
kubectl apply -f bootstrap/argocd/self-managed/github-rbac-config.yaml
.\bootstrap\argocd\set-github-sso-admin-team.ps1
```

`Yamada-Factory` の組織メンバーは read-only、入力したチームのメンバーは Argo CD admin になります。チーム slug は public repository に含めず、secure prompt から `argocd-rbac-cm` に設定します。初回ログイン時には GitHub の OAuth 許可が必要です。組織の OAuth app policy によっては、別途 OAuth App の承認も必要になります。この構成は既存のローカル `admin` アカウントを無効化しません。復旧用として残し、初期 password は安全な場所に保存してください。

Client secret をローテーションする場合は GitHub で新しい secret を生成し、secure prompt から Secret を更新します。Argo CD の公開 URL や callback URL を変える場合は、GitHub OAuth App と `argocd-cm` の両方を更新してください。

`argocd-cm` の `url`、`additionalUrls` または `exec.enabled` を変更した後は、設定を再読み込みするため Argo CD server を再起動し、rollout 完了を確認してください。

```powershell
kubectl -n argocd rollout restart deployment/argocd-server
kubectl -n argocd rollout status deployment/argocd-server --timeout=2m
```

## Web-based Terminal

Web-based Terminal は `argocd-cm` の `exec.enabled: "true"` で有効になります。利用者には Argo CD の `exec` リソースに対する `create` 権限が必要です。この構成では GitHub admin team の `role:admin` のみが対象となり、`role:readonly` の組織メンバーには権限を追加しません。

Terminal は Application の Pod 内で任意のコマンドを実行できる強い権限です。Pod に Kubernetes ServiceAccount token がマウントされている場合、その ServiceAccount の権限も利用できるため、信頼できる管理者に限定してください。

既存の GitHub admin team の `policy.csv` を変更せずにライブ設定だけを反映するには、`argocd-cm` のみを patch して Argo CD server を再起動します。

```powershell
kubectl -n argocd patch configmap argocd-cm --type merge -p '{"data":{"exec.enabled":"true"}}'
kubectl -n argocd rollout restart deployment/argocd-server
kubectl -n argocd rollout status deployment/argocd-server --timeout=2m
```

`argocd.ingress.misosiru.uk` を canonical URL とし、`argocd.wantan.men` は `argocd-cm` の `additionalUrls` に登録しています。GitHub OAuth App の callback は Dex の `/api/dex/callback`、Dex から Argo CD への callback は `/auth/callback` です。GitHub OAuth App には前者の両ホスト分を登録してください。新しいホストを追加する際は、GitHub OAuth App 側の callback URL と `argocd-cm` の `additionalUrls` の両方を更新してください。

## GitOps configuration

Repository、`AppProject`、`Application` は Git 上の manifest を正として管理し、UI は状態確認や一時的な操作に使うことを推奨します。Cloudflare Tunnel Application は公開 repository の `main` branch を参照するため、repository credentials は不要です。Private repository の認証情報を平文の manifest に含めず、SOPS や External Secrets 等の secret 管理方法を決めてから登録してください。

### Shared GitHub App repository credentials

Private GitHub repositories use the reusable `Argo CD Repository Reader` GitHub App. It has read-only access to repository contents and metadata and is installed on the `NAKNAO-nnct` and `Yamada-Factory` accounts. Each installation currently grants access to all current and future repositories on that account. The installations have different IDs, so `bootstrap/aws-secrets/externalsecrets.yaml` creates a separate Argo CD `repo-creds` Secret for each account, scoped to that account's GitHub URL prefix.

Store these parameters in AWS Systems Manager Parameter Store in `ap-northeast-1`, which is the region configured in the `ClusterSecretStore`:

| Parameter | Type |
| --- | --- |
| `/homelab/kubernetes/argocd/github-app/app-id` | `String` |
| `/homelab/kubernetes/argocd/github-app/installation-id/NAKNAO-nnct` | `String` |
| `/homelab/kubernetes/argocd/github-app/installation-id/Yamada-Factory` | `String` |
| `/homelab/kubernetes/argocd/github-app/private-key` | `SecureString` |

Use the GitHub App's generated private key file directly with the AWS CLI; do not paste its contents into a command or repository:

```sh
aws ssm put-parameter --region ap-northeast-1 \
  --name /homelab/kubernetes/argocd/github-app/app-id \
  --type String --value "<APP_ID>" --overwrite
aws ssm put-parameter --region ap-northeast-1 \
  --name /homelab/kubernetes/argocd/github-app/installation-id/NAKNAO-nnct \
  --type String --value "<INSTALLATION_ID>" --overwrite
aws ssm put-parameter --region ap-northeast-1 \
  --name /homelab/kubernetes/argocd/github-app/installation-id/Yamada-Factory \
  --type String --value "<INSTALLATION_ID>" --overwrite
aws ssm put-parameter --region ap-northeast-1 \
  --name /homelab/kubernetes/argocd/github-app/private-key \
  --type SecureString --value file:///path/to/private-key.pem --overwrite
```

After storing or rotating parameters, manually sync the `aws-secrets` Argo CD Application. ESO creates the `repo-creds` Secrets automatically; no private key or repository credentials should be committed to Git.

AWS Parameter Store を Secret の正本にする場合は、[AWS Parameter Store 手順](aws-parameter-store.md)に従って ESO chart と ExternalSecret を手動 sync します。AWS account ID と role ARN を含む `ClusterSecretStore` は CDK deploy 後に完成させます。秘密値は Git に保存しません。
