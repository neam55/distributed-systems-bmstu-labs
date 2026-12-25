#!/usr/bin/env bash
set -euo pipefail

mode=${1:-check}
namespace=${NAMESPACE:-lab04}
if [[ $mode == deploy ]]; then
  : "${DOCKERHUB_USERNAME:?Set the Docker Hub username}"
  : "${IMAGE_TAG:?Set the image tag to deploy}"
elif [[ $mode == check ]]; then
  DOCKERHUB_USERNAME=${DOCKERHUB_USERNAME:-local}
  IMAGE_TAG=${IMAGE_TAG:-check}
else
  printf 'Usage: %s [check|deploy]\n' "$0" >&2
  exit 2
fi

postgres_values=(
  --set-file schema.reservations=postgres/scripts/reservations.sql
  --set-file schema.payments=postgres/scripts/payments.sql
  --set-file schema.loyalties=postgres/scripts/loyalties.sql
)
if [[ -n ${POSTGRES_STORAGE_CLASS:-} ]]; then
  postgres_values+=(--set-string "storage.className=$POSTGRES_STORAGE_CLASS")
fi

run_chart() {
  local release=$1 chart=$2
  shift 2
  if [[ $mode == check ]]; then
    helm lint "$chart" --namespace "$namespace" "$@"
    helm template "$release" "$chart" --namespace "$namespace" "$@" >/dev/null
  else
    helm upgrade --install "$release" "$chart" --namespace "$namespace" \
      --rollback-on-failure --wait --timeout 5m "$@"
  fi
}

run_chart postgres deploy/charts/postgres "${postgres_values[@]}"
for service in reservation-service payment-service loyalty-service gateway; do
  values=(
    --values "deploy/values/$service.yaml"
    --set-string "image.repository=docker.io/$DOCKERHUB_USERNAME/rsoi-lab04-$service"
    --set-string "image.tag=$IMAGE_TAG"
  )
  if [[ $service == gateway ]]; then
    values+=(--set-string "ingress.className=${INGRESS_CLASS:-nginx}")
  fi
  if [[ -n ${IMAGE_PULL_SECRET:-} ]]; then
    values+=(--set-string "imagePullSecrets[0].name=$IMAGE_PULL_SECRET")
  fi
  run_chart "$service" deploy/charts/service "${values[@]}"
done
