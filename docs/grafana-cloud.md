# Grafana Cloud Kubernetes Monitoring

The `grafana-cloud` Argo CD Application installs Grafana Kubernetes Monitoring chart `4.6.2` in the `monitoring` namespace and registers its Alloy collector with Grafana Cloud Fleet Management. It enables cluster metrics (kube-state-metrics, kubelet, and cAdvisor), Linux host metrics, Kepler energy metrics, cluster events, selected infrastructure pod logs, and a restricted Kubernetes manifest-change feed. Metrics and logs are currently dual-written to Grafana Cloud and the local Prometheus/Loki stack described in [observability-vm.md](observability-vm.md). Traces continue to use the Grafana Cloud OTLP destination because Tempo is not part of the local stack.

The Alloy collector requests `250m` CPU and `512Mi` memory per node, with limits of `1` CPU and `1Gi` memory. The memory limit is intentionally above the previous `512Mi` cap, which caused an Alloy OOM kill and readiness failures.

The Grafana Kubernetes Monitoring backend and its alert/recording rules are already activated. Keep the Grafana plan on Free; no plan upgrade is required to deploy the collector. The stack has reported that its Free Metrics limit is reached, so new metric series may be rejected and status checks may remain Offline until the limit allows ingestion again. Windows Exporter is intentionally not deployed because all six Kubernetes nodes are Linux.

OpenTelemetry pod logs from `cert-manager`, `kube-system`, `metallb-system`, `monitoring`, and `traefik` are dual-written to Grafana Cloud and local Loki. A separate Loki pipeline collects `arc-runners`, `comiket-dev`, and `comiket-prod` pod logs and sends them only to local Loki; they are not sent to Grafana Cloud. Other application logs, including Mattermost, are not collected. The filesystem-log-reader preset mounts node `/var/log` for container log collection, and Alloy's filelog receiver is set to the chart-required `public-preview` stability level. Kubernetes manifest collection is experimental and uses an allowlist that excludes Secret and ConfigMap resources. It also excludes the `argocd`, `cilium-secrets`, `kube-system`, `mattermost`, and `monitoring` namespaces and does not send full manifest payloads.

Kepler runs as a privileged DaemonSet to access host energy data, currently on the three workers. The control-plane nodes have a `NoSchedule` taint whose value does not match the chart's default Kepler toleration; Node Exporter still covers all six Linux nodes. OpenCost and its cost-metrics pipeline are disabled because Grafana Cloud Prometheus returned HTTP 401 with the existing credential. Re-enable them after a valid query credential with `metrics:read` is available; on-premises cost values also require a suitable pricing model.

## Create credentials

Create a Grafana Cloud access policy token for the Fleet Management integration with the scopes `metrics:read` and `set:alloy-data-write`. Do not use a general-purpose token or commit the token to Git.

From a trusted workstation with `kubectl` configured for this cluster, run:

```powershell
.\bootstrap\grafana-cloud\set-credentials.ps1
```

The script displays the active Kubernetes context, prompts for the token using a secure prompt, creates the `monitoring` namespace if needed, and creates `grafana-cloud-credentials`. It refuses to overwrite an existing Secret. The Secret contains the Fleet Management instance ID as `username` and the access policy token as `password`; neither value is written to a file.

## Register and sync

Register the Application:

```powershell
kubectl apply -f bootstrap/argocd/applications/grafana-cloud.yaml
```

Then manually sync `grafana-cloud` in Argo CD. Automatic sync and pruning are intentionally disabled.

## Verify

```powershell
kubectl -n monitoring get pods
```

Confirm the Alloy pods are Ready and the cluster appears as `proxmox-k3s` in Grafana Cloud Fleet Management. Once metrics are accepted, use the Kubernetes Monitoring dashboards and select that cluster.

## OTLP receivers

The OpenTelemetry Collector Contrib deployment runs in the separate `opentelemetry` namespace, accepts OTLP/gRPC and OTLP/HTTP, and forwards metrics, logs, and traces to the Grafana Cloud OTLP gateway. Its ExternalSecret copies the Grafana Cloud username and access-policy token from AWS Parameter Store; credentials are not stored in Git. Alloy remains in the `monitoring` namespace and is exposed separately on its own host.

The LAN Collector endpoint is `https://collector.otlp.ingress.misosiru.uk` on port 443. Traefik terminates TLS using cert-manager and allows source addresses only from `172.26.27.0/24`; Cloudflare Tunnel is not used. Configure an OpenTelemetry client with:

```text
OTEL_EXPORTER_OTLP_ENDPOINT=https://collector.otlp.ingress.misosiru.uk
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
```

For OTLP/gRPC, use the same endpoint and set `OTEL_EXPORTER_OTLP_PROTOCOL=grpc`.

Alloy remains reachable at `https://alloy.otlp.ingress.misosiru.uk` with the same TLS and LAN-only restrictions.

Pods inside the cluster can use the Collector Service directly:

```text
OTEL_EXPORTER_OTLP_ENDPOINT=http://opentelemetry-collector.opentelemetry.svc.cluster.local:4318
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
```

For in-cluster gRPC, use port `4317` and `OTEL_EXPORTER_OTLP_PROTOCOL=grpc`. The internal Collector receiver is plaintext and does not authenticate individual workloads; any pod able to reach the Service can submit telemetry. Alloy's internal Service remains available at `grafana-cloud-alloy-otlp.monitoring.svc.cluster.local`.

The `argocd-self` Application registers and manages both OTLP Applications from `bootstrap/argocd/self-managed`. The Collector Application tracks `main`, automatically syncs GitHub changes, prunes removed resources, and restores live drift. It creates the `opentelemetry` namespace and its own Grafana Cloud credential Secret. The External Secrets Operator and `aws-secrets` ClusterSecretStore must already be working. The existing `grafana-cloud-otlp` Application also auto-syncs and prunes the Alloy-only ingress resources from Git.

Verify the Collector and Alloy resources in their separate namespaces:

```powershell
kubectl -n opentelemetry get deployment,service,externalsecret
kubectl -n opentelemetry get ingressroute,middleware,certificate
kubectl -n monitoring get service grafana-cloud-alloy-otlp
kubectl -n monitoring get ingressroute,middleware,certificate
```
