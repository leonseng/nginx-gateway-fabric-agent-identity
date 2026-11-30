#!/bin/bash
# Generate delegated JWTs with act claims for Demo 3.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TOKENS_DIR="${SCRIPT_DIR}/tokens"
CERTS_DIR="${SCRIPT_DIR}/../1-authenticating-agent-identity/certs"
mkdir -p "${TOKENS_DIR}"

SIGNING_KEY=$(cat "${SCRIPT_DIR}/../2-authorizing-agent-actions/tokens/signing.key")

# Helper: create a JWT with HS256
mint_jwt() {
    local payload_json="$1"

    local header
    header=$(echo -n '{"alg":"HS256","typ":"JWT"}' | base64 | tr -d '\n=' | tr '+/' '-_')

    local payload
    payload=$(echo -n "${payload_json}" | base64 | tr -d '\n=' | tr '+/' '-_')

    local signature
    signature=$(echo -n "${header}.${payload}" | \
        openssl dgst -sha256 -hmac "${SIGNING_KEY}" -binary | \
        base64 | tr -d '\n=' | tr '+/' '-_')

    echo "${header}.${payload}.${signature}"
}

EXP=$(date -v+1H +%s 2>/dev/null || date -d "+1 hour" +%s)
IAT=$(date +%s)

echo "=== Generating delegated JWTs ==="

# Valid 2-hop delegation (RFC 8693 §4.1: outermost act = current caller, nested act = prior actor):
#   alice@example.com (user) -> assistant-agent -> orchestrator-agent
VALID_JWT=$(mint_jwt "$(printf '{
  "sub":"alice@example.com",
  "act":{
    "sub":"spiffe://cluster.local/ns/default/sa/orchestrator-agent",
    "act":{
      "sub":"spiffe://cluster.local/ns/default/sa/assistant-agent"
    }
  },
  "scope":"finance:read",
  "aud":"mcp-server",
  "iat":%d,"exp":%d
}' "${IAT}" "${EXP}")")
echo "${VALID_JWT}" > "${TOKENS_DIR}/delegated-valid.jwt"
echo "delegated-valid.jwt:      sub=alice@example.com, chain=assistant -> orchestrator (2 hops), scope=finance:read"

# PoP failure: outermost act.sub says some-other-agent, but we'll present orchestrator's mTLS cert
POP_FAIL_JWT=$(mint_jwt "$(printf '{
  "sub":"alice@example.com",
  "act":{
    "sub":"spiffe://cluster.local/ns/default/sa/some-other-agent",
    "act":{
      "sub":"spiffe://cluster.local/ns/default/sa/assistant-agent"
    }
  },
  "scope":"finance:read",
  "aud":"mcp-server",
  "iat":%d,"exp":%d
}' "${IAT}" "${EXP}")")
echo "${POP_FAIL_JWT}" > "${TOKENS_DIR}/delegated-pop-fail.jwt"
echo "delegated-pop-fail.jwt:   sub=alice@example.com, act.sub=spiffe://.../some-other-agent (PoP mismatch)"

# Scope exceeded: valid 2-hop chain, but scope only grants finance:read (not admin:create)
SCOPE_FAIL_JWT=$(mint_jwt "$(printf '{
  "sub":"alice@example.com",
  "act":{
    "sub":"spiffe://cluster.local/ns/default/sa/orchestrator-agent",
    "act":{
      "sub":"spiffe://cluster.local/ns/default/sa/assistant-agent"
    }
  },
  "scope":"finance:read",
  "aud":"mcp-server",
  "iat":%d,"exp":%d
}' "${IAT}" "${EXP}")")
echo "${SCOPE_FAIL_JWT}" > "${TOKENS_DIR}/delegated-scope-fail.jwt"
echo "delegated-scope-fail.jwt: sub=alice@example.com, chain=assistant -> orchestrator, scope=finance:read (will try create-user)"

# Unauthorized delegator: valid PoP (orchestrator) and valid scope (finance:read),
# but prior actor is rogue-agent instead of assistant-agent:
#   alice@example.com (user) -> rogue-agent -> orchestrator-agent
UNTRUSTED_DELEGATOR_JWT=$(mint_jwt "$(printf '{
  "sub":"alice@example.com",
  "act":{
    "sub":"spiffe://cluster.local/ns/default/sa/orchestrator-agent",
    "act":{
      "sub":"spiffe://cluster.local/ns/default/sa/rogue-agent"
    }
  },
  "scope":"finance:read",
  "aud":"mcp-server",
  "iat":%d,"exp":%d
}' "${IAT}" "${EXP}")")
echo "${UNTRUSTED_DELEGATOR_JWT}" > "${TOKENS_DIR}/delegated-untrusted-delegator.jwt"
echo "delegated-untrusted-delegator.jwt: sub=alice@example.com, chain=rogue-agent -> orchestrator (unauthorized delegator)"

echo ""
echo "Tokens saved in ${TOKENS_DIR}/"

echo ""
echo "=== Loading OPA policy (opa/policy.rego) ==="
kubectl create configmap opa-policy \
    --from-file="${SCRIPT_DIR}/opa/policy.rego" \
    -n opa --dry-run=client -o yaml | kubectl apply -f -
kubectl rollout restart deployment/opa -n opa
kubectl rollout status deployment/opa -n opa --timeout=60s

echo ""
echo "=== Applying NGF config ==="
kubectl apply -f "${SCRIPT_DIR}/ngf/snippetsfilter.yaml"
