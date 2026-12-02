# Proxmox K3s platform

3 台の Proxmox host 上に HA K3s cluster を構築し、Argo CD を GitOps の control plane として導入するための IaC と bootstrap 手順です。サンプル workload として Mattermost を含みます。

## 構成

```text
infrastructure/proxmox/k3s-cluster/  3 K3s server + 3 worker VMs
infrastructure/proxmox/             generic Cloud-init VM root
infrastructure/aws/                  AWS CDK stack for ECR, OIDC roles, and SSM access
bootstrap/argocd/                     Argo CD namespace bootstrap and Application definitions
bootstrap/cloudflared/                Cloudflare Tunnel connector workload
bootstrap/ceph-csi/                   Ceph CSI operator and driver resources
bootstrap/aws-secrets/                External Secrets Operator Parameter Store mappings
bootstrap/grafana-cloud/              Grafana Cloud Kubernetes Monitoring credentials
bootstrap/mattermost/                  Mattermost Team Edition sample workload
docs/                                 Proxmox、network、Cilium、Argo CD 手順
projects/                             個別アプリケーション repository のローカル clone 先（Git 管理対象外）
```

各 Proxmox host に server 1 台（2 vCPU / 4 GiB / 40 GiB disk）と worker 1 台（8 vCPU / 16 GiB / 64 GiB disk）を作成します。VM boot disk は Ceph RBD 上です。server は embedded etcd と kube-vip API VIP を使い、Ubuntu 26.04 LTS Cloud Image から起動します。VM 作成前に [Proxmox 手順](docs/proxmox.md)を確認してください。

## 構築順序

1. VM の IP、API VIP、DHCP 除外、VMID、Proxmox 権限と Ceph datastore を確認します。
2. `infrastructure/proxmox/k3s-cluster/` で `terraform init`、`validate`、`plan` を実行し、差分を確認してから明示的に `apply` します。
3. [Cilium の導入手順](docs/cilium.md)に従って Cilium を導入します。Flannel は無効化されるため、導入前のノードは `NotReady` のままです。
4. [Ceph CSI の導入手順](docs/ceph-csi.md)に従い、RBD / CephFS CSI と StorageClass を構成・検証します。
5. [Argo CD の導入手順](docs/argocd.md)に従って Argo CD を bootstrap します。
6. [Cloudflare Tunnel の手順](docs/cloudflare-tunnel.md)に従って、Argo CD 管理画面への安全な外部アクセスを構成できます。
7. Mattermost のサンプル構成は [Mattermost 手順](docs/mattermost.md)に従って Argo CD に登録し、Cloudflare Tunnel に公開できます。
8. [Grafana Cloud Kubernetes Monitoring](docs/grafana-cloud.md) を設定して、K3s cluster の telemetry を収集できます。
9. アプリケーションが S3 bucket を filesystem として必要とする場合は、[S3 CSI driver の手順](docs/s3-csi.md)に従って導入できます。
10. ECR、GitHub Actions OIDC、Kubernetes OIDC、Parameter Store と ESO の連携は [AWS ECR / Parameter Store 手順](docs/aws-ecr-and-parameter-store.md)に従って設定します。
11. その他のアプリケーションは個別の Git repository で管理します。各アプリケーションの manifest、設定、ドキュメントはその repository 内で完結させ、この repository には追加しません。必要に応じて `projects/` に clone できます。

## 運用上の注意

- Terraform state には認証・構成情報が含まれます。Git に保存せず、アクセス制御・暗号化・バックアップを設定してください。
- IPAM がない場合、Proxmox inventory だけでは手動設定された IP との重複を保証できません。適用前に確認・予約してください。
- Namespace / NetworkPolicy は CNI が enforcement して初めて有効です。共有 kernel 上の Kubernetes は相互に信頼しない利用者を完全には隔離しません。
- アプリケーション固有のバックアップとテナント向け RBAC はこの repository の bootstrap 対象外です。[network and isolation notes](docs/network.md)を確認してください。
