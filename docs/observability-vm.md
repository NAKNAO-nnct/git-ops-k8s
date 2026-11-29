# Local Observability VM

The standalone Proxmox VM keeps metrics and logs available when K3s is unavailable. It runs Grafana, Prometheus, and Loki with Docker Compose and stores their persistent data on a Ceph-backed VM disk.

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

The Alloy chart dual-writes metrics and selected infrastructure pod logs to this VM and Grafana Cloud while local ingestion is verified. ARC runner pod logs are sent only to local Loki; Grafana Cloud continues to receive traces, while the local stack does not include Tempo.

Grafana provisions the `Kubernetes / Overview`, `Kubernetes / Workloads`, `Kubernetes / Nodes`, and `Kubernetes / All Jobs` dashboards from the files under `infrastructure/proxmox/observability-vm/files/dashboards`. The node dashboard covers readiness, CPU, memory, load, and filesystem usage; the jobs dashboard shows scrape target health, duration, and sample counts by job. The other dashboards cover pod health and restarts, namespace and pod resource usage, network traffic, persistent-volume usage, and the logs collected by the Alloy chart. These provide the core cluster and workload views, but do not reproduce Grafana Cloud-only triage, cost, prediction, or alerting features. Cost metrics are disabled, and only the documented infrastructure namespaces have pod logs.

OpenTelemetry pod logs are collected from `cert-manager`, `kube-system`, `metallb-system`, `monitoring`, and `traefik`. A separate Loki pipeline collects `arc-runners` logs locally only. Other application logs are not included. Kubernetes manifest collection continues to exclude Secret and ConfigMap resources.

## Provisioning and operations

Create a local `terraform.tfvars` from `terraform.tfvars.example` and set the Proxmox API endpoint, SSH public keys, VM ID, node, address, and gateway. The `.tfvars` file and OpenTofu state are ignored by Git. Run `tofu init`, `tofu validate`, `tofu plan`, and `tofu apply` from `infrastructure/proxmox/observability-vm`.

Cloud-init is a first-boot seed. OpenTofu ignores later changes to the VM's Cloud-init file reference so updating the uploaded snippet cannot recreate the VM, but Cloud-init will not rerun on an already initialized guest. For an existing VM, copy changed dashboard JSON files to `/opt/observability/dashboards`; Grafana's file provider reloads them within 30 seconds. Check `docker compose -f /opt/observability/compose.yaml logs grafana` if a dashboard is not provisioned. The persistent Docker volumes reside on the VM's Ceph RBD boot disk. Retention limits reduce growth but are not a backup; configure and verify a Proxmox/Ceph backup policy separately. Update the running Compose stack on the VM rather than expecting Cloud-init to rerun.
