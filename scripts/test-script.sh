#!/usr/bin/env bash
set -euo pipefail

variant=${1:-${VARIANT:-v2}}
deployment=${2:-${DEPLOYMENT_NAME:-loyalty-service}}
namespace=${3:-${NAMESPACE:-lab04}}
# Classroom forwards HOME and PATH, but drops BASE_URL and KUBECONFIG.
if [[ -z ${BASE_URL:-} && -f "$HOME/.kube/lab04-url" ]]; then
  BASE_URL=$(tr -d '\r\n' < "$HOME/.kube/lab04-url")
  export KUBECONFIG="$HOME/.kube/config"
fi
: "${BASE_URL:?Set BASE_URL to the Gateway Ingress URL}"
base_url=${BASE_URL%/}

kube() {
  kubectl --request-timeout=8s -n "$namespace" "$@"
}

original_replicas=$(kube get deployment "$deployment" -o jsonpath='{.spec.replicas}' | tr -d '\r')
if [[ ! $original_replicas =~ ^[1-9][0-9]*$ ]]; then
  printf 'Expected a running %s deployment, got replica count %s\n' "$deployment" "$original_replicas" >&2
  exit 1
fi

environment=$(mktemp)
scaled=false
restore_replicas() {
  for attempt in 1 2 3; do
    if kube scale deployment "$deployment" --replicas="$original_replicas"; then
      return 0
    fi
    if (( attempt < 3 )); then sleep 2; fi
  done
  return 1
}

cleanup() {
  local result=$?
  if $scaled && ! restore_replicas; then
    printf 'Failed to restore %s to %s replicas\n' "$deployment" "$original_replicas" >&2
    result=1
  fi
  rm -f -- "$environment"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
cp "$variant/postman/environment.json" "$environment"

run_folder() {
  printf '\n=== Newman v2 / %s ===\n' "$1"
  newman run --delay-request 100 --timeout-request 10000 --folder "$1" \
    --env-var "baseUrl=$base_url" --environment "$environment" \
    --export-environment "$environment" "$variant/postman/collection.json"
}

wait_for() {
  local description=$1 deadline=$((SECONDS + 120))
  shift
  until "$@"; do
    if (( SECONDS >= deadline )); then
      printf 'Timed out waiting for %s\n' "$description" >&2
      return 1
    fi
    sleep 2
  done
}

endpoint_count_matches() {
  kube get endpointslice \
    -l "kubernetes.io/service-name=$deployment" -o json |
    jq -e --argjson count "$1" '
      [.items[].endpoints[]? | select(.conditions.ready != false and .conditions.terminating != true)]
      | length == $count' >/dev/null
}

loyalty_response() {
  curl --fail --silent --max-time 5 -H 'X-User-Name: Test Max' "$base_url/api/v1/loyalty"
}

loyalty_count_matches() {
  loyalty_response | jq -e --argjson expected "$1" '.reservationCount == $expected' >/dev/null
}

wait_for 'Loyalty through Gateway' loyalty_response >/dev/null
run_folder success
for step in 1 2 3 4; do
  replicas=$((original_replicas * (1 - step % 2)))
  printf 'Step %d: scaling %s to %d\n' "$step" "$deployment" "$replicas"
  scaled=true
  kube scale deployment "$deployment" --replicas="$replicas"
  wait_for "$deployment to have $replicas ready endpoints" endpoint_count_matches "$replicas"
  if (( replicas > 0 )); then
    scaled=false
    wait_for 'Loyalty through Gateway' loyalty_response >/dev/null
  fi
  if (( step == 4 )); then
    # A previous retry may already be in the 60 s backoff window.
    expected_count=$(jq -er '.values[] | select(.key == "reservationCount") | .value | tonumber' "$environment")
    wait_for 'queued loyalty decrement' loyalty_count_matches "$expected_count"
  fi
  run_folder "step$step"
done
