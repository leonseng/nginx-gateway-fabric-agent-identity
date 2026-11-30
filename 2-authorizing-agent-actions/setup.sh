#!/bin/bash
# Generate a signing key and test JWTs with different scopes.
# In production, an IdP (Authentik, Keycloak, etc.) would issue these.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TOKENS_DIR="${SCRIPT_DIR}/tokens"
mkdir -p "${TOKENS_DIR}"

# Generate an HMAC signing key (HS256 for simplicity in the demo)
SIGNING_KEY="demo-signing-key-change-me-in-production"
echo -n "${SIGNING_KEY}" > "${TOKENS_DIR}/signing.key"

# Helper: create a JWT with HS256
mint_jwt() {
    local sub="$1"
    local scope="$2"
    local aud="$3"
    local exp
    exp=$(date -v+1H +%s 2>/dev/null || date -d "+1 hour" +%s)
    local iat
    iat=$(date +%s)

    local header
    header=$(echo -n '{"alg":"HS256","typ":"JWT"}' | base64 | tr -d '\n=' | tr '+/' '-_')

    local payload
    payload=$(printf '{"sub":"%s","scope":"%s","aud":"%s","iat":%d,"exp":%d}' \
        "${sub}" "${scope}" "${aud}" "${iat}" "${exp}" | base64 | tr -d '\n=' | tr '+/' '-_')

    local signature
    signature=$(echo -n "${header}.${payload}" | \
        openssl dgst -sha256 -hmac "${SIGNING_KEY}" -binary | \
        base64 | tr -d '\n=' | tr '+/' '-_')

    echo "${header}.${payload}.${signature}"
}

echo "=== Generating test JWT ==="

# JWT with finance scopes (can get-balance and update-balance, but NOT create-user)
FINANCE_JWT=$(mint_jwt "orchestrator-agent" "finance:read finance:write" "mcp-server")
echo "${FINANCE_JWT}" > "${TOKENS_DIR}/finance.jwt"
echo "finance.jwt: scope='finance:read finance:write'"

echo ""
echo "Token saved in ${TOKENS_DIR}/"
echo ""
echo "To decode a token:"
echo "  jwt decode \$(cat ${TOKENS_DIR}/finance.jwt)"

echo ""
echo "=== Loading OPA policy (opa/policy.rego) ==="
kubectl create configmap opa-policy \
    --from-file="${SCRIPT_DIR}/opa/policy.rego" \
    -n opa --dry-run=client -o yaml | kubectl apply -f -
kubectl rollout restart deployment/opa -n opa
kubectl rollout status deployment/opa -n opa --timeout=60s

echo ""
echo "=== Applying NGF configs ==="
kubectl apply -f "${SCRIPT_DIR}/ngf/snippetspolicy.yaml"
kubectl apply -f "${SCRIPT_DIR}/ngf/snippetsfilter.yaml"
kubectl apply -f "${SCRIPT_DIR}/ngf/httproute.yaml"
