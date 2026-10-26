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

REGISTRY_NAME="${REGISTRY_NAME:-registry.localhost}"
REGISTRY_PORT="${REGISTRY_PORT:-5111}"

if ! k3d registry list | grep -q "^k3d-${REGISTRY_NAME} "; then
    echo "Creating k3d registry 'k3d-${REGISTRY_NAME}' on port ${REGISTRY_PORT}..."
    k3d registry create "${REGISTRY_NAME}" --port "${REGISTRY_PORT}"
fi

TLS_SAN_ARG=()
if [ -n "${TLS_SAN}" ]; then
    TLS_SAN_ARG=(--k3s-arg "--tls-san=${TLS_SAN}@server:*")
fi

CA_CERT_ARG=()
if [ -n "${CA_CERT_PATH}" ]; then
    if [ ! -f "${CA_CERT_PATH}" ]; then
        echo "ERROR: CA_CERT_PATH file not found: ${CA_CERT_PATH}"
        exit 1
    fi
    CA_CERT_ARG=(--volume "${CA_CERT_PATH}:/etc/ssl/certs/corporate-ca.crt")
fi

echo "Creating k3d cluster '${CLUSTER_NAME}'..."

k3d cluster create "${CLUSTER_NAME}" \
    -p "8080:8080@loadbalancer" \
    --k3s-arg "--disable=traefik@server:0" \
    --registry-use "k3d-${REGISTRY_NAME}:${REGISTRY_PORT}" \
    "${TLS_SAN_ARG[@]}" \
    "${CA_CERT_ARG[@]}"

k3d kubeconfig write "${CLUSTER_NAME}" > /dev/null

echo "Cluster '${CLUSTER_NAME}' created successfully."
