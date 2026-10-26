#!/bin/bash

set -e

ENV_FILE="$(dirname "$0")/../.env"
if [ -f "${ENV_FILE}" ]; then
    source "${ENV_FILE}"
fi

if [ -z "${CLUSTER_NAME}" ]; then
    echo "ERROR: CLUSTER_NAME is not set"
    exit 1
fi

TLS_SAN_ARG=()
if [ -n "${TLS_SAN}" ]; then
    TLS_SAN_ARG=(--k3s-arg "--tls-san=${TLS_SAN}@server:*")
fi

echo "Creating k3d cluster '${CLUSTER_NAME}'..."

k3d cluster create "${CLUSTER_NAME}" \
    -p "8080:8080@loadbalancer" \
    --k3s-arg "--disable=traefik@server:0" \
    "${TLS_SAN_ARG[@]}"

k3d kubeconfig write "${CLUSTER_NAME}" > /dev/null

echo "Cluster '${CLUSTER_NAME}' created successfully."
