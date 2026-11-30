#!/bin/bash
# Test JWT scope enforcement at NGF + OPA.
# Requires: Demo 1 completed, setup.sh has been run.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CERTS_DIR="${SCRIPT_DIR}/../1-authenticating-agent-identity/certs"
TOKENS_DIR="${SCRIPT_DIR}/tokens"

FINANCE_JWT=$(cat "${TOKENS_DIR}/finance.jwt")

PORT="${NGF_PORT:-8443}"
RESOLVE="--resolve backend.example.com:${PORT}:127.0.0.1"
URL="https://backend.example.com:${PORT}/mcp"

call_mcp_tool() {
    local jwt="$1"
    local tool="$2"
    local args="$3"

    curl -sk --http1.1 -w "\nHTTP_CODE:%{http_code}" \
        ${RESOLVE} \
        --cert "${CERTS_DIR}/orchestrator.crt" \
        --key "${CERTS_DIR}/orchestrator.key" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${jwt}" \
        -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"${tool}\",\"arguments\":${args}}}" \
        "${URL}" 2>/dev/null
}

echo "=================================================="
echo "Demo 2: Authorizing Agent Actions (MCP + JWT + OPA)"
echo "=================================================="
echo ""

# --- Test 1: finance JWT + tools/call get-balance → should ALLOW ---
echo "--- Test 1: scope=finance:read, MCP tool=get-balance (should ALLOW) ---"
RESULT=$(call_mcp_tool "${FINANCE_JWT}" "get-balance" '{"account_id":"acct-123"}')
HTTP_CODE=$(echo "${RESULT}" | grep "HTTP_CODE:" | cut -d: -f2)
BODY=$(echo "${RESULT}" | grep -v "HTTP_CODE:")
echo "HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "200" ]; then
    echo "PASS — OPA allowed (scope 'finance:read' covers tool 'get-balance')"
    echo "${BODY}" | python3 -m json.tool 2>/dev/null || echo "${BODY}"
else
    echo "FAIL — expected 200, got ${HTTP_CODE}: ${BODY}"
fi
echo ""

# --- Test 2: finance JWT + tools/call create-user → should DENY ---
echo "--- Test 2: scope=finance:read, MCP tool=create-user (should DENY) ---"
RESULT=$(call_mcp_tool "${FINANCE_JWT}" "create-user" '{"username":"bob","role":"viewer"}')
HTTP_CODE=$(echo "${RESULT}" | grep "HTTP_CODE:" | cut -d: -f2)
BODY=$(echo "${RESULT}" | grep -v "HTTP_CODE:")
echo "HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "403" ]; then
    echo "PASS — OPA denied (scope 'finance:read finance:write' doesn't cover tool 'create-user')"
    echo "${BODY}" | python3 -m json.tool 2>/dev/null || echo "${BODY}"
else
    echo "FAIL — expected 403, got ${HTTP_CODE}: ${BODY}"
fi
echo ""

echo "=================================================="
echo "Summary:"
echo "  - NGF runs js_access to decode JWT & extract MCP tools/call params.name"
echo "  - OPA checks whether the JWT scope covers the requested MCP tool"
echo "  - finance:read → get-balance: allowed (200), create-user: denied (403)"
echo "=================================================="
