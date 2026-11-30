#!/bin/bash
# Test delegation chain enforcement at NGF + OPA.
# Requires: Demo 1 + Demo 2 completed, setup.sh has been run.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CERTS_DIR="${SCRIPT_DIR}/../1-authenticating-agent-identity/certs"
TOKENS_DIR="${SCRIPT_DIR}/tokens"

PORT="${NGF_PORT:-8443}"
RESOLVE="--resolve backend.example.com:${PORT}:127.0.0.1"
URL="https://backend.example.com:${PORT}/mcp"

call_mcp_tool() {
    local jwt="$1"
    local tool="$2"
    local args="$3"
    local cert="$4"
    local key="$5"

    curl -sk --http1.1 -w "\nHTTP_CODE:%{http_code}" \
        ${RESOLVE} \
        --cert "${cert}" \
        --key "${key}" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${jwt}" \
        -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"${tool}\",\"arguments\":${args}}}" \
        "${URL}" 2>/dev/null
}

echo "======================================================"
echo "Demo 3: Validating Delegated Access (MCP + act + PoP)"
echo "======================================================"
echo ""

# --- Test 1: Valid delegation path ---
echo "--- Test 1: Valid delegation path (should ALLOW) ---"
echo "  sub=alice@example.com -> assistant-agent -> orchestrator-agent"
echo "  mTLS SPIFFE ID=spiffe://cluster.local/ns/default/sa/orchestrator-agent (matches outermost act.sub)"
echo "  prior actor=assistant-agent (authorized delegator), scope=finance:read, MCP tool=get-balance"
JWT=$(cat "${TOKENS_DIR}/delegated-valid.jwt")
RESULT=$(call_mcp_tool "${JWT}" "get-balance" '{"account_id":"acct-123"}' \
    "${CERTS_DIR}/orchestrator.crt" "${CERTS_DIR}/orchestrator.key")
HTTP_CODE=$(echo "${RESULT}" | grep "HTTP_CODE:" | cut -d: -f2)
BODY=$(echo "${RESULT}" | grep -v "HTTP_CODE:")
echo "HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "200" ]; then
    echo "PASS — OPA allowed valid 2-hop delegation chain"
    echo "${BODY}" | python3 -m json.tool 2>/dev/null || echo "${BODY}"
else
    echo "FAIL — expected 200, got ${HTTP_CODE}: ${BODY}"
fi
echo ""

# --- Test 2: Proof-of-possession failure ---
echo "--- Test 2: Proof-of-possession failure (should DENY) ---"
echo "  sub=alice@example.com, act.sub=spiffe://cluster.local/ns/default/sa/some-other-agent (prior: assistant-agent)"
echo "  mTLS SPIFFE ID=spiffe://cluster.local/ns/default/sa/orchestrator-agent (does NOT match outermost act.sub)"
JWT=$(cat "${TOKENS_DIR}/delegated-pop-fail.jwt")
RESULT=$(call_mcp_tool "${JWT}" "get-balance" '{"account_id":"acct-123"}' \
    "${CERTS_DIR}/orchestrator.crt" "${CERTS_DIR}/orchestrator.key")
HTTP_CODE=$(echo "${RESULT}" | grep "HTTP_CODE:" | cut -d: -f2)
BODY=$(echo "${RESULT}" | grep -v "HTTP_CODE:")
echo "HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "403" ]; then
    echo "PASS — OPA denied (mTLS SPIFFE ID doesn't match outermost act.sub)"
    echo "${BODY}" | python3 -m json.tool 2>/dev/null || echo "${BODY}"
else
    echo "FAIL — expected 403, got ${HTTP_CODE}: ${BODY}"
fi
echo ""

# --- Test 3: Scope exceeded ---
echo "--- Test 3: Delegation scope exceeded (should DENY) ---"
echo "  sub=alice@example.com -> assistant-agent -> orchestrator-agent"
echo "  scope=finance:read, MCP tool=create-user (needs admin:create)"
JWT=$(cat "${TOKENS_DIR}/delegated-scope-fail.jwt")
RESULT=$(call_mcp_tool "${JWT}" "create-user" '{"username":"bob","role":"viewer"}' \
    "${CERTS_DIR}/orchestrator.crt" "${CERTS_DIR}/orchestrator.key")
HTTP_CODE=$(echo "${RESULT}" | grep "HTTP_CODE:" | cut -d: -f2)
BODY=$(echo "${RESULT}" | grep -v "HTTP_CODE:")
echo "HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "403" ]; then
    echo "PASS — OPA denied (scope 'finance:read' doesn't cover tool 'create-user')"
    echo "${BODY}" | python3 -m json.tool 2>/dev/null || echo "${BODY}"
else
    echo "FAIL — expected 403, got ${HTTP_CODE}: ${BODY}"
fi
echo ""

# --- Test 4: Unauthorized delegator ---
echo "--- Test 4: Unauthorized delegator (should DENY) ---"
echo "  sub=alice@example.com -> rogue-agent -> orchestrator-agent"
echo "  mTLS SPIFFE ID matches outermost act.sub, scope=finance:read, but rogue-agent is NOT an allowed delegator"
JWT=$(cat "${TOKENS_DIR}/delegated-untrusted-delegator.jwt")
RESULT=$(call_mcp_tool "${JWT}" "get-balance" '{"account_id":"acct-123"}' \
    "${CERTS_DIR}/orchestrator.crt" "${CERTS_DIR}/orchestrator.key")
HTTP_CODE=$(echo "${RESULT}" | grep "HTTP_CODE:" | cut -d: -f2)
BODY=$(echo "${RESULT}" | grep -v "HTTP_CODE:")
echo "HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "403" ]; then
    echo "PASS — OPA denied (rogue-agent is not authorized to delegate to orchestrator-agent)"
    echo "${BODY}" | python3 -m json.tool 2>/dev/null || echo "${BODY}"
else
    echo "FAIL — expected 403, got ${HTTP_CODE}: ${BODY}"
fi
echo ""

echo "======================================================"
echo "Summary:"
echo "  - Valid delegation: alice -> assistant-agent -> orchestrator-agent + matching mTLS cert + scope -> 200"
echo "  - Proof-of-possession: mTLS SPIFFE ID must match outermost act.sub -> prevents token theft"
echo "  - Scope reduction: delegated token only permits what's needed -> least privilege"
echo "  - Authorized delegator: only assistant-agent may delegate to orchestrator-agent -> blocks untrusted intermediaries"
echo "======================================================"
