# lgtm-local-k8

Minimal local Kubernetes setup on **Docker Desktop** for testing the **LGTM stack** (Loki, Grafana, Tempo, Prometheus) + **OpenTelemetry Collector** + **Strimzi-managed single-node Kafka (KRaft, Kafka 4.2.0)**, with a tiny Spring Boot demo to exercise gRPC, HTTP, and Kafka observability end-to-end.

Built around **Flux** (helm-controller reconciles the platform) and **Skaffold** (fast inner dev loop on the Java app).

## Layout

```
clusters/local/        # Flux entry — applied once by bootstrap
infrastructure/        # Platform: HelmRepositories, namespaces, LGTM, Kafka
apps/java-echo/        # Sample Spring Boot app (gRPC + HTTP + Kafka), with helm chart, kustomize overlay, skaffold config
tools/                 # bootstrap.sh, preflight.sh, teardown.sh
```

## Resource budget

Whole stack targets ~1.7 GB RAM on a single Docker Desktop node. Grafana 120 MB, Loki 150 MB, Tempo 150 MB, Prometheus 200 MB, OTel Collector 100 MB, Kafka 400 MB, Java app 400 MB, Flux 150 MB.

Persistence is `emptyDir` everywhere — pods restart with empty data, intentional for dev.

## Quickstart

```bash
# 1. Make sure Kubernetes is enabled in Docker Desktop and you have the CLIs.
tools/preflight.sh

# 2. Install Flux + apply the platform (LGTM + Kafka).
tools/bootstrap.sh

# 3. Open Grafana (admin / admin).
kubectl -n observability port-forward svc/grafana 3000:80
# -> http://localhost:3000

# 4. Iterate on the Java app.
cd apps/java-echo
skaffold dev
# Skaffold also port-forwards 8080 (HTTP), 9090 (gRPC), and 3000 (Grafana).
```

## Try it

```bash
# HTTP -> Kafka producer (creates a span; consumer span links to it in Tempo).
curl -X POST -d 'hello-kafka' http://localhost:8080/produce

# gRPC echo (creates a span with rpc.system=grpc).
grpcurl -plaintext -d '{"message":"hi"}' localhost:9090 echo.EchoService/Echo

# Metrics scraped by Prometheus (Micrometer via actuator).
curl http://localhost:8080/actuator/prometheus
```

In Grafana → **Explore**:
- **Tempo** → Search → see gRPC + Kafka spans, click "Logs for this span" to jump to Loki.
- **Loki** → `{service_name="java-echo"}` to tail logs (trace_id is in the layout).
- **Prometheus** → `rate(http_server_requests_seconds_count{application="java-echo"}[1m])`.

Pre-provisioned dashboards: Spring Boot 3, OTel Collector internals, Kafka exporter.

## Testing Flux

The platform is already Flux-managed — `kubectl get helmrelease -A` shows the live state, and any edit to `infrastructure/lgtm/*.yaml` is reconciled by helm-controller within 10 min (or `flux reconcile helmrelease <name> -n observability`).

To test Flux for your **app** as well (full GitOps), push this repo to a git remote, then:

1. Edit `clusters/local/infrastructure.yaml` — uncomment the `GitRepository` + `Kustomization`, set the `url` to your remote.
2. Edit `clusters/local/kustomization.yaml` — uncomment `infrastructure.yaml`.
3. `kubectl apply -k clusters/local`.
4. Bootstrap.sh's direct `kubectl apply -k infrastructure/` is then redundant — Flux owns it.

The same `apps/java-echo/helm` + `kustomize/local` directories work under both Skaffold and Flux. Skaffold for fast iteration, Flux to prove the GitOps path.

## OpenTelemetry pipeline

App → OTel Java agent (auto-instrumented gRPC, HTTP, JDBC, Kafka, Logback) → OTel Collector (`otel-collector.observability:4318`) → Tempo / Loki / Prometheus.

The Collector also has:
- A **`prometheus` receiver** that scrapes itself + Kafka JMX exporter.
- The `prometheus` exporter on `:8889` so Prometheus scrapes processed metrics back out (lighter than `prometheusremotewrite`).
- An **`otlphttp/loki`** exporter pointing at Loki's native OTLP endpoint (`http://loki.observability:3100/otlp`). The legacy `loki` exporter was removed from contrib in v0.123+; Loki 3.x ingests OTLP directly.

> The Kafka receiver (for spans pushed straight to `otlp_spans`) is currently disabled. The receiver's config schema changed in contrib v0.119+ — `topic` and `encoding` moved out of the root, and per-signal `traces.topic` was further reworked by v0.149. Re-enable once the right schema for the pinned image version is confirmed.

## Teardown

```bash
tools/teardown.sh
```

## Troubleshooting

| Symptom | Fix |
|---|---|
| `bootstrap.sh` says context is wrong | `kubectl config use-context docker-desktop` |
| HelmRelease stuck `Pending` | `flux describe helmrelease <name> -n observability` |
| Skaffold image not found in cluster | Confirm Docker Desktop's k8s shares the daemon (it does by default); `bootBuildImage` builds straight to the daemon, no registry needed |
| OOM kills | Bump Docker Desktop memory in Settings → Resources to ≥4 GB |
| Tempo "no traces" | Verify OTel agent loaded: `kubectl logs deploy/java-echo -n apps | grep otel` |
| `flux reconcile hr <name>` hangs / "context deadline exceeded" and the release shows `STATUS: failed` in `helm list` | Helm refuses to upgrade a failed release. Reset it: `flux -n <ns> suspend hr <name> && helm -n <ns> uninstall <name> && flux -n <ns> resume hr <name>`. Also `kubectl delete deploy,cm <leftovers>` if a stuck rollout left orphans. |
| Loki crashloops with `mkdir /var/loki: read-only file system` | `singleBinary.persistence.enabled` is `false`. Set it to `true` (and a `size:`) in `infrastructure/lgtm/loki.yaml` — docker-desktop's default StorageClass binds the PVC automatically. |
| Editing `infrastructure/lgtm/*.yaml` doesn't take effect | This repo has no Flux `GitRepository`/`Kustomization` — HelmReleases are applied directly. After editing, run `kubectl apply -f infrastructure/lgtm/<file>.yaml` then `flux -n observability reconcile hr <name>`. |
