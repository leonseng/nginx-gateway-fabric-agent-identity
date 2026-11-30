#!/bin/bash
# Generate a CA and client certificates for mTLS demo.
# In production, SPIRE or cert-manager would handle this automatically.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CERTS_DIR="${SCRIPT_DIR}/certs"
mkdir -p "${CERTS_DIR}"

echo "=== Generating CA ==="
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -keyout "${CERTS_DIR}/ca.key" -out "${CERTS_DIR}/ca.crt" \
  -days 365 -nodes -subj "/CN=Agent Identity CA"

echo "=== Generating Orchestrator Agent client cert ==="
# Create a cert with a SPIFFE ID in the SAN URI field
cat > "${CERTS_DIR}/orchestrator.ext" <<EOF
subjectAltName = URI:spiffe://cluster.local/ns/default/sa/orchestrator-agent
EOF

openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -keyout "${CERTS_DIR}/orchestrator.key" -out "${CERTS_DIR}/orchestrator.csr" \
  -nodes -subj "/CN=orchestrator-agent"

openssl x509 -req -in "${CERTS_DIR}/orchestrator.csr" \
  -CA "${CERTS_DIR}/ca.crt" -CAkey "${CERTS_DIR}/ca.key" -CAcreateserial \
  -out "${CERTS_DIR}/orchestrator.crt" -days 1 \
  -extfile "${CERTS_DIR}/orchestrator.ext"

echo "=== Generating untrusted self-signed cert (for negative test) ==="
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -keyout "${CERTS_DIR}/untrusted.key" -out "${CERTS_DIR}/untrusted.crt" \
  -days 1 -nodes -subj "/CN=rogue-agent"

echo "=== Creating K8s secrets ==="
# CA cert secret for NGF to trust
kubectl create secret generic agent-ca \
  --from-file=ca.crt="${CERTS_DIR}/ca.crt" \
  -n nginx-gateway --dry-run=client -o yaml | kubectl apply -f -

# TLS secret for the gateway's own server cert
# (In production this comes from cert-manager; here we self-sign one)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -keyout "${CERTS_DIR}/server.key" -out "${CERTS_DIR}/server.crt" \
  -days 365 -nodes -subj "/CN=*.example.com" \
  -addext "subjectAltName=DNS:*.example.com"

kubectl create secret tls gateway-tls \
  --cert="${CERTS_DIR}/server.crt" --key="${CERTS_DIR}/server.key" \
  -n nginx-gateway --dry-run=client -o yaml | kubectl apply -f -

echo ""
echo "=== Applying NGF configs ==="
kubectl apply -f "${SCRIPT_DIR}/ngf/gateway.yaml"
kubectl apply -f "${SCRIPT_DIR}/ngf/snippetspolicy.yaml"
kubectl apply -f "${SCRIPT_DIR}/ngf/httproute.yaml"

echo ""
echo "Certs generated in ${CERTS_DIR}/"
echo "K8s secrets created in nginx-gateway namespace."
echo ""
echo "Orchestrator SPIFFE ID: spiffe://cluster.local/ns/default/sa/orchestrator-agent"
echo "Cert validity: 24 hours"
