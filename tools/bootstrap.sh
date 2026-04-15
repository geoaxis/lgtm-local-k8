#!/usr/bin/env bash
set -euo pipefail

# Idempotent local bootstrap.
# 1. Verifies Docker Desktop k8s context.
# 2. Generates Flux install manifest (source + kustomize controllers only) if missing.
# 3. Applies clusters/local/ which Flux uses to reconcile infrastructure/.
# 4. Waits for HelmReleases to settle, prints port-forward hints.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMPONENTS="source-controller,kustomize-controller,helm-controller"

ctx="$(kubectl config current-context)"
if [[ "$ctx" != "docker-desktop" ]]; then
  echo "Refusing to bootstrap on context '$ctx'. Switch to docker-desktop first."
  exit 1
fi

# Generate the Flux install manifest locally if not already committed.
gotk="$ROOT/clusters/local/flux-system/gotk-components.yaml"
if [[ ! -s "$gotk" ]]; then
  echo "Generating $gotk via 'flux install --export'..."
  flux install --components="$COMPONENTS" --network-policy=false --export > "$gotk"
fi

# Apply Flux controllers (so HelmRelease/HelmRepository CRDs exist).
kubectl apply -f "$gotk"
kubectl -n flux-system wait --for=condition=Available deploy --all --timeout=180s

# Apply the platform manifests directly. helm-controller will reconcile the HelmReleases.
# Once you push to a git remote, switch to full GitOps via clusters/local/infrastructure.yaml.
kubectl apply -k "$ROOT/infrastructure"

echo
echo "Waiting for HelmReleases to be Ready (up to 5 min)..."
for hr in grafana loki tempo prometheus otel-collector kafka; do
  ns="observability"
  [[ "$hr" == "kafka" ]] && ns="kafka"
  echo "  - $ns/$hr"
  kubectl -n "$ns" wait --for=condition=Ready helmrelease/"$hr" --timeout=300s || true
done

# Strimzi CRDs exist once the operator HelmRelease is Ready — now apply the
# Kafka + KafkaNodePool CRs (kept out of the kustomization on purpose).
echo
echo "Applying Kafka cluster CRs..."
kubectl wait --for=condition=Established --timeout=120s \
  crd/kafkas.kafka.strimzi.io crd/kafkanodepools.kafka.strimzi.io || true
kubectl apply -f "$ROOT/infrastructure/kafka/cluster.yaml"
echo "Waiting for Kafka cluster to become Ready (up to 5 min)..."
kubectl -n kafka wait --for=condition=Ready kafka/kafka --timeout=300s || true

cat <<EOF

Stack should be up. Useful commands:

  # Grafana (admin / admin)
  kubectl -n observability port-forward svc/grafana 3000:80

  # OTel Collector OTLP endpoints (in-cluster):
  #   gRPC: otel-collector-opentelemetry-collector.observability:4317
  #   HTTP: otel-collector-opentelemetry-collector.observability:4318

  # Kafka bootstrap (in-cluster): kafka-kafka-bootstrap.kafka:9092
  kubectl -n kafka port-forward svc/kafka-kafka-bootstrap 9092:9092

  # Then start the dev loop:
  cd apps/java-echo && skaffold dev

EOF
