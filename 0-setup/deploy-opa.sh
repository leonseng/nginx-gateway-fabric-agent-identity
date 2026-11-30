#!/bin/bash

set -e

NAMESPACE="opa"
SCRIPT_DIR="$(dirname "$0")"

echo "Deploying Open Policy Agent..."

kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -n "${NAMESPACE}" -f "${SCRIPT_DIR}/opa/deployment.yaml"

kubectl wait --for=condition=available --timeout=120s deployment/opa -n "${NAMESPACE}"

echo "Open Policy Agent deployed successfully (policies are loaded by Demo 2 / Demo 3 setup scripts)."
