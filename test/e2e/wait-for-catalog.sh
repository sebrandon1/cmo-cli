#!/usr/bin/env bash
# Wait for an OLM CatalogSource to report READY.
#
# quick-ocp's waitForOperatorsReady only checks ClusterOperators. The marketplace
# operator reports Available while redhat-operators is still pulling and loading
# its index image, which takes anywhere from seconds to over 5 minutes on a
# hosted runner. If the catalog is still not READY after RESTART_AFTER seconds,
# its pod is deleted once so OLM starts a new one; a gRPC connection stuck in
# TRANSIENT_FAILURE backs off for a long time on its own.
#
# Usage: wait-for-catalog.sh [name] [namespace]
# Env:   TIMEOUT (default 900), RESTART_AFTER (default 480), INTERVAL (default 15)
set -euo pipefail

name="${1:-redhat-operators}"
namespace="${2:-openshift-marketplace}"
timeout="${TIMEOUT:-900}"
restart_after="${RESTART_AFTER:-480}"
interval="${INTERVAL:-15}"

for v in "$timeout" "$restart_after" "$interval"; do
  [[ "$v" =~ ^[0-9]+$ ]] || { echo "ERROR: invalid number: $v" >&2; exit 2; }
done

diagnostics() {
  echo "=== CatalogSource ${namespace}/${name} ==="
  oc get catalogsource "$name" -n "$namespace" -o yaml --request-timeout=30s 2>&1 | sed -n '/^status:/,$p' || true
  echo "=== Catalog pods ==="
  oc describe pod -n "$namespace" -l "olm.catalogSource=${name}" --request-timeout=30s 2>&1 | tail -60 || true
  echo "=== Events in ${namespace} (last 30) ==="
  oc get events -n "$namespace" --sort-by=.lastTimestamp --request-timeout=30s 2>&1 | tail -30 || true
}

start=$(date +%s)
restarted=false
while true; do
  elapsed=$(( $(date +%s) - start ))
  state=$(oc get catalogsource "$name" -n "$namespace" --request-timeout=30s \
    -o jsonpath='{.status.connectionState.lastObservedState}' 2>/dev/null || true)

  if [ "$state" = "READY" ]; then
    echo "CatalogSource ${name} is READY after ${elapsed}s"
    exit 0
  fi

  if [ "$elapsed" -ge "$timeout" ]; then
    echo "::error::CatalogSource ${name} not READY after ${timeout}s (last state: ${state:-unknown})"
    diagnostics
    exit 1
  fi

  if [ "$restarted" = false ] && [ "$elapsed" -ge "$restart_after" ]; then
    echo "CatalogSource ${name} still ${state:-unknown} after ${elapsed}s; restarting its pod"
    diagnostics
    oc delete pod -n "$namespace" -l "olm.catalogSource=${name}" --wait=false --request-timeout=30s || true
    restarted=true
  fi

  echo "Waiting for CatalogSource ${name}: ${state:-unknown} (${elapsed}s/${timeout}s)"
  sleep "$interval"
done
