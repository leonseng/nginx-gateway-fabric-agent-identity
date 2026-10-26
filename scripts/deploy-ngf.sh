#!/bin/bash

set -e

NAMESPACE="nginx-gateway"

ENV_FILE="$(dirname "$0")/../.env"
if [ -f "${ENV_FILE}" ]; then
    source "${ENV_FILE}"
fi

if [ -z "${NGF_VERSION}" ]; then
    NGF_VERSION=$(curl -fsSL "https://api.github.com/repos/nginx/nginx-gateway-fabric/releases/latest" \
        | grep '"tag_name"' \
        | sed -E 's/.*"tag_name": *"([^"]+)".*/\1/')

    if [ -z "${NGF_VERSION}" ]; then
        echo "ERROR: Failed to fetch latest NGF version from GitHub"
        exit 1
    fi
fi

echo "Installing NGINX Gateway Fabric ${NGF_VERSION}..."

kubectl create namespace "${NAMESPACE}"

kubectl kustomize "https://github.com/nginx/nginx-gateway-fabric/config/crd/gateway-api/experimental?ref=${NGF_VERSION}" | kubectl apply --server-side -f -

kubectl apply --server-side -f "https://raw.githubusercontent.com/nginx/nginx-gateway-fabric/${NGF_VERSION}/deploy/crds.yaml"

kubectl apply -f "https://raw.githubusercontent.com/nginx/nginx-gateway-fabric/${NGF_VERSION}/deploy/experimental/deploy.yaml"

kubectl wait --for=condition=available --timeout=300s deployment/nginx-gateway -n "${NAMESPACE}"

echo "NGINX Gateway Fabric ${NGF_VERSION} installed successfully."
