#!/bin/bash

set -e

SCRIPT_DIR="$(dirname "$0")"

"${SCRIPT_DIR}/cleanup.sh"
"${SCRIPT_DIR}/create-cluster.sh"
"${SCRIPT_DIR}/deploy-ngf.sh"
"${SCRIPT_DIR}/deploy-opa.sh"
"${SCRIPT_DIR}/deploy-backend.sh"
