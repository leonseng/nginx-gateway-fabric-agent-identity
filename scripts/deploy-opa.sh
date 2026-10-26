#!/bin/bash

set -e

NAMESPACE="opa"
SCRIPT_DIR="$(dirname "$0")"

echo "Deploying Open Policy Agent..."

kubectl create namespace "${NAMESPACE}"

kubectl apply -n "${NAMESPACE}" -f "${SCRIPT_DIR}/../opa/deployment"

kubectl wait --for=condition=available --timeout=120s deployment/opa -n "${NAMESPACE}"

echo "Open Policy Agent deployed successfully."
