# Demo 3: Validating Delegated Access

> *"Who sent who?"*

**Builds on:** [Demo 1](../1-authenticating-agent-identity/) (mTLS) + [Demo 2](../2-authorizing-agent-actions/) (JWT + OPA)

## The problem

When a user (`alice@example.com`) asks an assistant agent for help, and that assistant delegates a task to an orchestrator agent calling an MCP server, whose identity and permissions apply?

- **Forward the user's original JWT** → the orchestrator can do anything Alice can. No accountability for which agents touched the request.
- **Use only the orchestrator's own JWT** → we lose track of the original user and intermediate agent. Classic confused deputy problem.

We need the full delegation chain: who started this (`sub`), every agent along the way (nested `act`), and proof that the immediate caller really owns the token.

## NGF's answer

The JWT carries a nested `act` (actor) claim ([RFC 8693 §4.1](https://www.rfc-editor.org/rfc/rfc8693#section-4.1)) recording the multi-hop delegation chain. Per RFC 8693, **the outermost `act` is always the current caller**, while **nested `act` objects record prior actors**. NGF + OPA verify four things:

1. **Scope** — the delegated token only permits what's needed (least privilege)
2. **Actor chain** — `sub` = user (`alice@example.com`), `act.act.sub` = prior actor (`spiffe://.../assistant-agent`), `act.sub` = immediate caller (`spiffe://.../orchestrator-agent`)
3. **Proof-of-possession** — the caller's mTLS SPIFFE ID (extracted from the client cert's SAN URI) must match the outermost `act.sub` (stolen JWTs can't be replayed without the matching cert)
4. **Authorized delegator** — the prior actor (`act.act.sub`) must be explicitly allowed to delegate to the calling agent (`assistant-agent` → `orchestrator-agent`), blocking untrusted intermediary agents

```
User (alice)   Assistant Agent   Orchestrator Agent      NGF             OPA       MCP Server
     |                |                  |                |               |            |
     |-- "balance?" ->|                  |                |               |            |
     |                |-- "call MCP" --->|                |               |            |
     |                |                  |                |               |            |
     |                |  delegated JWT (RFC 8693):        |               |            |
     |                |    sub: alice@example.com         |               |            |
     |                |    act.sub: spiffe://.../orch.    |               |            |
     |                |    act.act.sub: spiffe://.../asst.|               |            |
     |                |    scope: finance:read            |               |            |
     |                |                  |                |               |            |
     |                |                  |-- mTLS + JWT ->|               |            |
     |                |                  |                |-- js_access ->|            |
     |                |                  |                |               |            |
     |                |                  |                | scope ok?     ✓            |
     |                |                  |                | act.sub ==    |            |
     |                |                  |                |  SPIFFE ID?   ✓            |
     |                |                  |                | delegator ok? ✓            |
     |                |                  |                |               |            |
     |                |                  |                |<-- allow -----|            |
     |                |                  |                |-- proxy_pass ------------->|
     |                |                  |<-- MCP result -|<-- MCP result -------------|
```

## Setup

Make sure Demo 1 and Demo 2 are completed, then:

```bash
./setup.sh
```

This:
- Generates four delegated JWTs with nested `act` claims (valid path, PoP-mismatch, scope-exceeded, and unauthorized delegator)
- Loads [`opa/policy.rego`](opa/policy.rego) into OPA (`ConfigMap/opa-policy`) and restarts OPA
- Updates `SnippetsFilter/opa-authz` to point `$opa_policy` to `"demo3"` (reusing Demo 2's `HTTPRoute` and `SnippetsPolicy`)

## Try it yourself

First, load the tokens and set up paths:

```bash
VALID_JWT=$(cat tokens/delegated-valid.jwt)
POP_FAIL_JWT=$(cat tokens/delegated-pop-fail.jwt)
SCOPE_FAIL_JWT=$(cat tokens/delegated-scope-fail.jwt)
UNTRUSTED_DELEGATOR_JWT=$(cat tokens/delegated-untrusted-delegator.jwt)
CERTS=../1-authenticating-agent-identity/certs
```

Decode the valid delegated token to see the nested `act` claim:

```bash
jwt decode $VALID_JWT
```

You'll see:

```json
{
    "sub": "alice@example.com",
    "act": {
        "sub": "spiffe://cluster.local/ns/default/sa/orchestrator-agent",
        "act": {
            "sub": "spiffe://cluster.local/ns/default/sa/assistant-agent"
        }
    },
    "scope": "finance:read",
    "aud": "mcp-server"
}
```

Per RFC 8693 §4.1, each hop wraps the previous actor: *"User `alice@example.com` is the original subject, `assistant-agent` was the first acting agent, `orchestrator-agent` is the current caller presenting this token, and the scope is limited to `finance:read`."*

### 1. Valid delegation path → allowed

The orchestrator presents:
- mTLS cert with SPIFFE ID `spiffe://cluster.local/ns/default/sa/orchestrator-agent` ← matches outermost `act.sub`
- Authorized delegation path (`alice@example.com → assistant-agent → orchestrator-agent`) ← `assistant-agent` is in `allowed_delegators` for `orchestrator-agent`
- Delegated JWT with `scope: finance:read` ← covers MCP tool `get-balance`
- MCP JSON-RPC `tools/call` payload for `get-balance`

```bash
curl -sk --http1.1 -w "%{stderr}HTTP %{http_code}\n" \
  --resolve backend.example.com:8443:127.0.0.1 \
  --cert $CERTS/orchestrator.crt \
  --key $CERTS/orchestrator.key \
  -H "Authorization: Bearer $VALID_JWT" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get-balance","arguments":{"account_id":"acct-123"}}}' \
  https://backend.example.com:8443/mcp | jq
```

**Expected:** `HTTP 200` with the MCP tool result. All checks pass: scope covers the tool, outermost `act.sub` matches the mTLS SPIFFE ID, and `assistant-agent` is authorized to delegate to `orchestrator-agent`.

### 2. Proof-of-possession failure → denied

This JWT's outermost `act.sub` says `spiffe://cluster.local/ns/default/sa/some-other-agent`, but the mTLS cert's SPIFFE ID is `spiffe://cluster.local/ns/default/sa/orchestrator-agent`. Mismatch — someone may have stolen this token:

```bash
curl -sk --http1.1 -w "%{stderr}HTTP %{http_code}\n" \
  --resolve backend.example.com:8443:127.0.0.1 \
  --cert $CERTS/orchestrator.crt \
  --key $CERTS/orchestrator.key \
  -H "Authorization: Bearer $POP_FAIL_JWT" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get-balance","arguments":{"account_id":"acct-123"}}}' \
  https://backend.example.com:8443/mcp | jq
```

**Expected:** `HTTP 403` returned directly by NGF:

```json
{
  "error": "forbidden"
}
```

The scope is fine, but the mTLS SPIFFE ID (`spiffe://.../orchestrator-agent`) doesn't match the JWT's outermost `act.sub` (`spiffe://.../some-other-agent`). OPA catches the proof-of-possession failure at the gateway before it reaches the MCP server.

This is the key security property: **even if an attacker intercepts a delegated JWT, they can't use it without the matching client certificate.**

### 3. Scope exceeded → denied

Valid 2-hop delegation chain and valid PoP, but the scope doesn't cover the requested MCP tool:

```bash
curl -sk --http1.1 -w "%{stderr}HTTP %{http_code}\n" \
  --resolve backend.example.com:8443:127.0.0.1 \
  --cert $CERTS/orchestrator.crt \
  --key $CERTS/orchestrator.key \
  -H "Authorization: Bearer $SCOPE_FAIL_JWT" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"create-user","arguments":{"username":"bob","role":"viewer"}}}' \
  https://backend.example.com:8443/mcp | jq
```

**Expected:** `HTTP 403` with `WWW-Authenticate: Bearer error="insufficient_scope", scope="admin:create"` *(use `-i` without `| jq` to inspect response headers)* and minimal JSON body:

```json
{
  "error": "insufficient_scope"
}
```

The delegation chain is valid (mTLS SPIFFE ID matches `act.sub` and `assistant-agent` is an authorized delegator), but the delegated JWT only has `finance:read` scope — `create-user` requires `admin:create`. Least privilege enforced.

### 4. Unauthorized delegator → denied

Valid PoP (`spiffe://.../orchestrator-agent` matches outermost `act.sub`) and valid scope (`finance:read` covers `get-balance`), **but the prior actor (`act.act.sub`) is `rogue-agent`** (`alice@example.com → rogue-agent → orchestrator-agent`), which is not allowed to delegate to `orchestrator-agent`:

```bash
curl -sk --http1.1 -w "%{stderr}HTTP %{http_code}\n" \
  --resolve backend.example.com:8443:127.0.0.1 \
  --cert $CERTS/orchestrator.crt \
  --key $CERTS/orchestrator.key \
  -H "Authorization: Bearer $UNTRUSTED_DELEGATOR_JWT" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get-balance","arguments":{"account_id":"acct-123"}}}' \
  https://backend.example.com:8443/mcp | jq
```

**Expected:** `HTTP 403` returned directly by NGF:

```json
{
  "error": "forbidden"
}
```

OPA inspects the nested `act.act.sub`, sees `rogue-agent` is not in `allowed_delegators` for `orchestrator-agent`, and blocks the request — stopping untrusted intermediary agents from escalating through a trusted orchestrator.

## What's happening under the hood

### OPA policy — delegation path & PoP validation

```rego
# opa/policy.rego
package demo3

import rego.v1

default allow := false

public_mcp_methods := {"initialize", "tools/list"}

required_scope := {
    "get-balance":    "finance:read",
    "update-balance": "finance:write",
    "create-user":    "admin:create",
}

allowed_delegators := {
    "spiffe://cluster.local/ns/default/sa/orchestrator-agent": {
        "spiffe://cluster.local/ns/default/sa/assistant-agent",
    },
}

allow if {
    input.mcp_method in public_mcp_methods
    check_delegation
}

# Allow if scope covers MCP tool AND delegation is valid
allow if {
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    required in input.scopes
    check_delegation
}

missing_scope := required if {
    check_delegation
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    not required in input.scopes
}

# No act claim = direct call, no delegation check needed
check_delegation if { not input.act }

# act claim present:
#   1. Outermost act.sub matches caller's mTLS SPIFFE ID (PoP)
#   2. Prior actor (act.act.sub) is an authorized delegator for this caller
#   3. No deeper unverified hops behind the authorized delegator
check_delegation if {
    input.act.sub == input.client_identity
    input.act.act.sub in allowed_delegators[input.act.sub]
    not input.act.act.act
}
```

The policy extends Demo 2's MCP tool scope check with `check_delegation`. If there's no `act` claim, it's a direct call (Demo 2 behavior). If `act` is present, OPA verifies proof-of-possession on the immediate caller (`input.act.sub == input.client_identity`) **and** confirms the exact delegation path (`assistant-agent` → `orchestrator-agent`) via `allowed_delegators`.

### NJS script — adding delegation context

[`0-setup/ngf/njs/authz.js`](../0-setup/ngf/njs/authz.js) runs via `js_access`, reuses Demo 1's [`extract-identity.js`](../0-setup/ngf/njs/extract-identity.js) to pull the caller's SPIFFE ID from the mTLS cert's SAN URI, and passes both the MCP fields (`mcp_method`, `tool`) and delegation context to OPA:

```javascript
// Passed to OPA alongside mcp_method & tool
opaInput.input.client_identity = identity.setIdentityHeaders(r);  // SPIFFE ID from mTLS cert SAN URI
opaInput.input.act = claims.act;                                  // nested act claim from JWT
```

OPA now has everything it needs: the JWT claims (including the nested `act` chain), the requested MCP tool, AND the caller's mTLS SPIFFE ID for proof-of-possession.

### The nested delegated JWT structure (RFC 8693 §4.1)

```json
{
  "sub": "alice@example.com",
  "act": {
    "sub": "spiffe://cluster.local/ns/default/sa/orchestrator-agent",
    "act": {
      "sub": "spiffe://cluster.local/ns/default/sa/assistant-agent"
    }
  },
  "scope": "finance:read",
  "aud": "mcp-server"
}
```

| Field | Meaning |
|---|---|
| `sub` | Original user account — who initiated the request (`alice@example.com`) |
| `act.sub` | Immediate caller — who's presenting this token now (`spiffe://.../orchestrator-agent`, bound to mTLS cert SAN URI) |
| `act.act.sub` | Prior actor — earlier agent in the delegation chain (`spiffe://.../assistant-agent`) |
| `scope` | Reduced permissions — only what this specific call needs |

Under RFC 8693 §4.1, each new delegation hop wraps the previous `act` object so the outermost `act.sub` is always the current caller. OPA checks `act.sub` against the caller's mTLS SPIFFE ID and verifies that `act.act.sub` is an authorized delegator in `allowed_delegators`.

### Sample NGF ↔ OPA payloads

When Example 1 (`VALID_JWT` calling `get-balance`) runs, NGF sends this request to OPA (`POST http://opa.opa.svc.cluster.local:8181/v1/data/demo3`):

```json
{
  "input": {
    "sub": "alice@example.com",
    "scopes": ["finance:read"],
    "mcp_method": "tools/call",
    "tool": "get-balance",
    "client_identity": "spiffe://cluster.local/ns/default/sa/orchestrator-agent",
    "act": {
      "sub": "spiffe://cluster.local/ns/default/sa/orchestrator-agent",
      "act": {
        "sub": "spiffe://cluster.local/ns/default/sa/assistant-agent"
      }
    }
  }
}
```

OPA responds (`200 OK`):

```json
{
  "result": {
    "allow": true,
    "check_delegation": true,
    "allowed_delegators": {
      "spiffe://cluster.local/ns/default/sa/orchestrator-agent": [
        "spiffe://cluster.local/ns/default/sa/assistant-agent"
      ]
    },
    "public_mcp_methods": ["initialize", "tools/list"],
    "required_scope": {
      "create-user": "admin:create",
      "get-balance": "finance:read",
      "update-balance": "finance:write"
    }
  }
}
```

On PoP mismatch (Example 2) or an unauthorized delegator like `rogue-agent` (Example 4), `check_delegation` and `missing_scope` are omitted and `"allow"` is `false`, so NGF returns `HTTP 403` with `{"error":"forbidden"}`. On scope failure with a valid delegation chain (Example 3), OPA includes `"missing_scope": "admin:create"` so NGF returns the RFC 6750 `WWW-Authenticate` challenge.

## Key files

| File | Purpose |
|---|---|
| `ngf/snippetsfilter.yaml` | Switches `$opa_policy` to `"demo3"` (1-line change from Demo 2) |
| [`opa/policy.rego`](opa/policy.rego) | OPA policy: MCP tool scope check + `act.sub` ↔ mTLS SPIFFE ID PoP + `allowed_delegators` |
| [`../2-authorizing-agent-actions/ngf/snippetspolicy.yaml`](../2-authorizing-agent-actions/ngf/snippetspolicy.yaml) | Gateway-level `authz.js` import and generic `/opa-authz/` proxy |
| [`../1-authenticating-agent-identity/ngf/snippetspolicy.yaml`](../1-authenticating-agent-identity/ngf/snippetspolicy.yaml) | Gateway-level SPIFFE ID extraction and `X-Client-SPIFFE-ID` forwarding |
| [`../0-setup/ngf/njs/authz.js`](../0-setup/ngf/njs/authz.js) | Reads MCP JSON-RPC body, extracts SPIFFE ID, passes `act` chain to OPA |
| `setup.sh` | Mints delegated JWTs, loads OPA policy, updates `SnippetsFilter` |

## Recap

Across three demos, NGF enforced a progressive security stack:

| Layer | What NGF does | Demo |
|---|---|---|
| **Identity** | Validates client certs, extracts SPIFFE ID | [Demo 1](../1-authenticating-agent-identity/) |
| **Authorization** | JWT scope → action matching via OPA | [Demo 2](../2-authorizing-agent-actions/) |
| **Delegation** | `act` claim + proof-of-possession via OPA | Demo 3 (this) |

Each layer is an NGF config change — not a new component. The backend never had to implement any auth logic.
