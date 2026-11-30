#!/bin/bash
# Test mTLS enforcement at NGF.
# Requires: setup.sh has been run, backend deployed, NGF configs applied.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CERTS_DIR="${SCRIPT_DIR}/certs"

PORT="${NGF_PORT:-8443}"
RESOLVE="--resolve backend.example.com:${PORT}:127.0.0.1"
URL="https://backend.example.com:${PORT}/mcp"
MCP_LIST_PAYLOAD='{"jsonrpc":"2.0","id":1,"method":"tools/list"}'

echo "============================================"
echo "Demo 1: Authenticating Agent Identity (mTLS)"
echo "============================================"
echo ""

# --- Test 1: No client cert ---
echo "--- Test 1: No client cert (should be REJECTED) ---"
HTTP_CODE=$(curl -sk -o /dev/null -w "%{http_code}" \
    ${RESOLVE} \
    -H "Content-Type: application/json" \
    -d "${MCP_LIST_PAYLOAD}" \
    "${URL}" 2>&1) || true
echo "Result: HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "400" ] || [ "${HTTP_CODE}" = "496" ] || [ "${HTTP_CODE}" = "000" ]; then
    echo "PASS — NGF rejected the request (no client certificate)"
else
    echo "FAIL — expected rejection, got HTTP ${HTTP_CODE}"
fi
echo ""

# --- Test 2: Untrusted client cert ---
echo "--- Test 2: Untrusted client cert (should be REJECTED) ---"
HTTP_CODE=$(curl -sk -o /dev/null -w "%{http_code}" \
    ${RESOLVE} \
    --cert "${CERTS_DIR}/untrusted.crt" \
    --key "${CERTS_DIR}/untrusted.key" \
    -H "Content-Type: application/json" \
    -d "${MCP_LIST_PAYLOAD}" \
    "${URL}" 2>&1) || true
echo "Result: HTTP ${HTTP_CODE}"
if [ "${HTTP_CODE}" = "400" ] || [ "${HTTP_CODE}" = "495" ] || [ "${HTTP_CODE}" = "000" ]; then
    echo "PASS — NGF rejected the request (untrusted CA)"
else
    echo "FAIL — expected rejection, got HTTP ${HTTP_CODE}"
fi
echo ""

# --- Test 3: Valid client cert ---
echo "--- Test 3: Valid orchestrator-agent cert → MCP tools/list (should be ACCEPTED) ---"
RESPONSE=$(curl -sk --http1.1 \
    ${RESOLVE} \
    --cert "${CERTS_DIR}/orchestrator.crt" \
    --key "${CERTS_DIR}/orchestrator.key" \
    -H "Content-Type: application/json" \
    -d "${MCP_LIST_PAYLOAD}" \
    "${URL}" 2>&1) || true
if echo "${RESPONSE}" | grep -q '"tools"' && echo "${RESPONSE}" | grep -q 'spiffe://'; then
    echo "PASS — NGF accepted the request. Mock MCP server returned:"
    echo "${RESPONSE}" | python3 -m json.tool 2>/dev/null || echo "${RESPONSE}"
else
    echo "FAIL — unexpected response: ${RESPONSE}"
fi
echo ""

echo "============================================"
echo "Summary:"
echo "  - No cert / untrusted cert → NGF rejects at the TLS layer"
echo "  - Valid cert → NGF forwards MCP tools/list to backend with X-Client-SPIFFE-ID"
echo "  - X-Client-SPIFFE-ID: extracted from cert SAN URI by NJS"
echo "============================================"
