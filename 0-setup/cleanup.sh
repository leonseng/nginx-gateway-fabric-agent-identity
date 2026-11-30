#!/bin/bash

set -e

ENV_FILE="$(dirname "$0")/../.env"
if [ -f "${ENV_FILE}" ]; then
    source "${ENV_FILE}"
fi

if [ -z "${CLUSTER_NAME}" ]; then
    echo "ERROR: CLUSTER_NAME is not set. Run 'cp .env.example .env' first."
    exit 1
fi

echo "Deleting k3d cluster '${CLUSTER_NAME}'..."

k3d cluster delete "${CLUSTER_NAME}"

echo "Cluster '${CLUSTER_NAME}' deleted successfully."
