#!/usr/bin/env bash
set -euo pipefail

ctx="$(kubectl config current-context)"
if [[ "$ctx" != "docker-desktop" ]]; then
  echo "Refusing to teardown on context '$ctx'."
  exit 1
fi

# Suspend Flux reconciliation so it doesn't fight deletion.
flux suspend kustomization --all || true

# Delete app and platform namespaces.
for ns in apps observability kafka; do
  kubectl delete namespace "$ns" --ignore-not-found --wait=false
done

# Uninstall Flux (removes CRDs + flux-system namespace).
flux uninstall --silent || true

echo "Teardown complete. Re-run tools/bootstrap.sh to reinstall."
