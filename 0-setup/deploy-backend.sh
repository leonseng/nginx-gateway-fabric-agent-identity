#!/bin/bash
# Deploy a lightweight mock MCP (Model Context Protocol) JSON-RPC 2.0 backend
# powered by nginx:alpine + NJS — no custom container image build required.

set -e

NAMESPACE="backend"

kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKEND_DIR="${SCRIPT_DIR}/backend"

# Load nginx config and NJS MCP handler into a ConfigMap
kubectl create configmap backend-nginx-conf \
    --from-file=nginx.conf="${BACKEND_DIR}/nginx.conf" \
    --from-file=mcp.js="${BACKEND_DIR}/mcp.js" \
    -n "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

# Deploy mock MCP server on nginx:alpine
kubectl apply -n "${NAMESPACE}" -f "${BACKEND_DIR}/deployment.yaml"

kubectl rollout restart deployment/backend -n "${NAMESPACE}"
kubectl rollout status deployment/backend -n "${NAMESPACE}" --timeout=60s

echo "Mock MCP backend deployed in namespace '${NAMESPACE}'."
echo "Serves MCP JSON-RPC 2.0 on POST /mcp (initialize, tools/list, tools/call)."
