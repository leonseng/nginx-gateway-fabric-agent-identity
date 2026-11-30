#!/bin/bash

set -e

ENV_FILE="$(dirname "$0")/../.env"
if [ -f "${ENV_FILE}" ]; then
    source "${ENV_FILE}"
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ -z "${NGF_VERSION}" ]; then
    NGF_VERSION=$(curl -fsSL "https://api.github.com/repos/nginx/nginx-gateway-fabric/releases/latest" \
        | grep '"tag_name"' \
        | sed -E 's/.*"tag_name": *"([^"]+)".*/\1/')

    if [ -z "${NGF_VERSION}" ]; then
        echo "ERROR: Failed to fetch latest NGF version from GitHub"
        exit 1
    fi
fi

echo "Installing NGINX Gateway Fabric ${NGF_VERSION} via Helm..."

# Install Gateway API CRDs (experimental channel for SnippetsFilter support)
kubectl kustomize "https://github.com/nginx/nginx-gateway-fabric/config/crd/gateway-api/experimental?ref=${NGF_VERSION}" | kubectl apply --server-side -f -

# Create namespace
kubectl create namespace nginx-gateway --dry-run=client -o yaml | kubectl apply -f -

# Load all NJS scripts into a ConfigMap (mounted into the data plane)
kubectl create configmap njs-modules \
    --from-file="${SCRIPT_DIR}/ngf/njs/" \
    -n nginx-gateway --dry-run=client -o yaml | kubectl apply -f -

# Install NGF with Helm from OCI registry — mount NJS ConfigMap into data plane
helm upgrade --install ngf oci://ghcr.io/nginx/charts/nginx-gateway-fabric \
    --namespace nginx-gateway \
    --version "${NGF_VERSION#v}" \
    --set nginxGateway.gwAPIExperimentalFeatures.enable=true \
    --set nginxGateway.snippets.enable=true \
    --set-json 'nginx.pod.volumes=[{"name":"njs-modules","configMap":{"name":"njs-modules","optional":true}}]' \
    --set-json 'nginx.container.volumeMounts=[{"name":"njs-modules","mountPath":"/etc/nginx/njs","readOnly":true}]' \
    --wait

echo "NGINX Gateway Fabric ${NGF_VERSION} installed successfully."
echo "NJS scripts will be loaded from ConfigMap 'njs-modules' in nginx-gateway namespace."
