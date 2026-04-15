#!/usr/bin/env bash
set -euo pipefail

fail=0

need() {
  local bin="$1" hint="$2"
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "MISSING: $bin  -- install: $hint"
    fail=1
  else
    echo "ok: $bin ($("$bin" version --short 2>/dev/null || "$bin" --version 2>/dev/null | head -n1))"
  fi
}

need kubectl   "https://kubernetes.io/docs/tasks/tools/"
need helm      "https://helm.sh/docs/intro/install/"
need skaffold  "https://skaffold.dev/docs/install/"
need flux      "https://fluxcd.io/flux/installation/"
need docker    "Docker Desktop"
need grpcurl   "https://github.com/fullstorydev/grpcurl"

ctx="$(kubectl config current-context 2>/dev/null || true)"
if [[ "$ctx" != "docker-desktop" ]]; then
  echo "WARN: kubectl current-context is '$ctx', expected 'docker-desktop'."
  echo "      Switch with: kubectl config use-context docker-desktop"
fi

if ! kubectl get nodes >/dev/null 2>&1; then
  echo "MISSING: cluster reachable. Enable Kubernetes in Docker Desktop settings."
  fail=1
fi

exit $fail
