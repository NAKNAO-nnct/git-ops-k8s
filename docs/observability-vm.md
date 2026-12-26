# Local Observability VM

The standalone Proxmox VM keeps metrics and logs available when K3s is unavailable. It runs Grafana and Prometheus with Docker Compose and stores Loki data in S3-compatible object storage. Grafana searches the stored logs through Loki.

## VM and services

| Setting | Value |
| --- | --- |
| Proxmox VM ID | `9306` |
| Proxmox node | `pve03` |
| Address | `172.26.27.249/24` |
| Resources | 4 vCPU, 8 GiB RAM, 200 GiB disk |
| Metrics retention | 30 days |
| Log retention | 14 days |

The VM uses the existing Ubuntu 26.04 Cloud Image and an independent OpenTofu state under `infrastructure/proxmox/observability-vm`. Its Cloud-init installs Docker, configures the host firewall, and starts the pinned Grafana, Prometheus, and Loki images. The Grafana admin password is generated on first boot and stored only on the VM at `/root/grafana-admin-password` (root-readable); retrieve it with `sudo cat /root/grafana-admin-password`.

Grafana is available at `http://172.26.27.249:3000`. Prometheus remote-write and Loki push endpoints are:

```text
http://172.26.27.249:9090/api/v1/write
http://172.26.27.249:3100/loki/api/v1/push
```

The host firewall permits Grafana and SSH from the management subnet. Prometheus and Loki are additionally reachable from the cluster, Ceph, and Kubernetes pod subnets. These unauthenticated ingestion endpoints must remain on the trusted internal network.

## Telemetry routing

The Alloy chart dual-writes metrics and selected infrastructure pod logs to this VM and Grafana Cloud while local ingestion is verified. ARC runner and Comiket `comiket-dev` / `comiket-prod` pod logs are sent only to local Loki. Grafana Cloud continues to receive traces, while the local stack does not include Tempo.

Loki uses its native S3-compatible storage backend for both chunks and TSDB indexes. Its S3 endpoint, bucket, region, and credentials come from the AWS Systems Manager Parameter Store `SecureString` `/homelab/grafana/loki/s3`; credentials are not stored in Git or OpenTofu state. Run `configure-loki-s3.py` from WSL to fetch the value with AWS CLI profile `cdk-deploy`, write a root-only environment file on the VM over SSH, and start Loki:

```bash
python3 infrastructure/proxmox/observability-vm/configure-loki-s3.py ubuntu@172.26.27.249
```

The script requires `aws`, `python3`, and `ssh` in WSL, and passwordless or interactive `sudo` access for the VM's `ubuntu` user. Use it after provisioning a new VM and whenever the S3 credentials are rotated. Loki stores its active index, cache, and compactor working data on the VM disk; log chunks and shipped indexes are stored in S3. Loki's 14-day retention remains authoritative; do not configure an S3 lifecycle rule that expires objects sooner.

The initial switch did not migrate filesystem-backed logs. They may no longer be queryable; the obsolete local chunk directory was removed after S3 storage was verified.

In Grafana, open **Explore**, select the **Loki** data source, then query by labels such as `{namespace="comiket-prod"}` or `{namespace="comiket-dev"}`. Use LogQL filters such as `{namespace="comiket-prod"} |= "error"` to search log content.

Grafana provisions the `Kubernetes / Overview`, `Kubernetes / Workloads`, `Kubernetes / Nodes`, and `Kubernetes / All Jobs` dashboards from the files under `infrastructure/proxmox/observability-vm/files/dashboards`. The node dashboard covers readiness, CPU, memory, load, and filesystem usage; the jobs dashboard shows scrape target health, duration, and sample counts by job. The other dashboards cover pod health and restarts, namespace and pod resource usage, network traffic, persistent-volume usage, and the logs collected by the Alloy chart. These provide the core cluster and workload views, but do not reproduce Grafana Cloud-only triage, cost, prediction, or alerting features. Cost metrics are disabled, and only the documented infrastructure namespaces have pod logs.

OpenTelemetry pod logs are collected from `cert-manager`, `kube-system`, `metallb-system`, `monitoring`, and `traefik`. A separate Loki pipeline collects `arc-runners`, `comiket-dev`, and `comiket-prod` logs locally only. Other application logs are not included. Kubernetes manifest collection continues to exclude Secret and ConfigMap resources.

## Provisioning and operations

Create a local `terraform.tfvars` from `terraform.tfvars.example` and set the Proxmox API endpoint, SSH public keys, VM ID, node, address, and gateway. The `.tfvars` file and OpenTofu state are ignored by Git. Run `tofu init`, `tofu validate`, `tofu plan`, and `tofu apply` from `infrastructure/proxmox/observability-vm`.

Cloud-init is a first-boot seed. OpenTofu ignores later changes to the VM's Cloud-init file reference so updating the uploaded snippet cannot recreate the VM, but Cloud-init will not rerun on an already initialized guest. For an existing VM, copy changed dashboard JSON files to `/opt/observability/dashboards`; Grafana's file provider reloads them within 30 seconds. Update the running Compose stack and Loki configuration on the VM rather than expecting Cloud-init to rerun. Check `docker compose -f /opt/observability/compose.yaml logs grafana` if a dashboard is not provisioned. The persistent Docker volumes reside on the VM's Ceph RBD boot disk. Retention limits reduce growth but are not a backup; configure and verify a Proxmox/Ceph backup policy separately.
