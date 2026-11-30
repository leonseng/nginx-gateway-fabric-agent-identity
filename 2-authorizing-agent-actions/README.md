# Demo 2: Authorizing Agent Actions

> *"Is this agent allowed to do this?"*

**Builds on:** [Demo 1](../1-authenticating-agent-identity/) (mTLS is already enforced)

## The problem

A valid identity doesn't mean an agent should have access to everything. An orchestrator agent with `finance:read` scope can call `get-balance`, but it shouldn't be able to call `create-user`. We need to match **what the agent is trying to do** against **what it's allowed to do**.

## NGF's answer

NGF intercepts every request in the access phase via NJS `js_access` and delegates the authorization decision to OPA. The NJS script decodes the JWT, reads the MCP JSON-RPC 2.0 request body (`await r.readRequestText()`) to extract `method` and `params.name` (tool), and sends them to OPA. OPA applies a Rego policy that maps MCP tools to required scopes and returns allow/deny. NGF enforces the decision — the MCP server never sees unauthorized tool calls.

```
Agent                        NGF (js_access)             OPA           MCP Server
  |                           |                         |                 |
  |-- mTLS + JWT + MCP req -->|                         |                 |
  |                           |-- NJS: decode JWT       |                 |
  |                           |   read JSON-RPC body    |                 |
  |                           |   extract tool name     |                 |
  |                           |                         |                 |
  |                           |-- subrequest ---------->|                 |
  |                           |   {scopes, mcp_method,  |                 |
  |                           |    tool}                |                 |
  |                           |                         |                 |
  |                           |   "finance:read"        |                 |
  |                           |   + "get-balance"       |                 |
  |                           |   → ALLOW               |                 |
  |                           |<-- allow: true ---------|                 |
  |                           |                                           |
  |                           |-- proxy_pass ---------------------------->|
  |<-------- response --------|<-------- MCP JSON-RPC result -------------|
```

> **Why NJS + OPA instead of AuthenticationFilter?**
>
> NGF offers a native [`AuthenticationFilter`](https://docs.nginx.com/nginx-gateway-fabric/traffic-security/jwt-authentication/) for JWT validation — but **it requires NGINX Plus**. This demo uses open source NGF, so we use NJS (`js_access`) for JWT decoding + MCP body inspection and OPA for policy decisions. The upside: OPA can express complex rules (tool-to-scope mapping, delegation chains) that go beyond simple claim matching.

## Setup

Make sure Demo 1 is completed and infrastructure is running, then:

```bash
./setup.sh
```

This:
- Generates a finance-scoped test JWT (minted with `openssl` — no IdP needed)
- Loads [`opa/policy.rego`](opa/policy.rego) into OPA (`ConfigMap/opa-policy`) and restarts OPA
- Applies Demo 2's Gateway `SnippetsPolicy` (`opa-authz`: imports `authz.js` + generic `/opa-authz/` proxy)
- Applies Demo 2's route `SnippetsFilter` (`js_var $opa_policy "demo2"` + `js_access`) and attaches it to `HTTPRoute`

## Try it yourself

First, load the token into a shell variable:

```bash
FINANCE_JWT=$(cat tokens/finance.jwt)
CERTS=../1-authenticating-agent-identity/certs
```

You can decode a token to see what's inside (install [jwt-cli](https://github.com/mike-engel/jwt-cli) with `brew install jwt-cli`):

```bash
jwt decode $FINANCE_JWT
```

You'll see `"scope": "finance:read finance:write"` — this agent can read and write finance data, but nothing else.

### 1. Allowed MCP tool → 200

The finance JWT has `finance:read` scope. Calling MCP tool `get-balance` requires `finance:read`. Match → allowed:

```bash
curl -sk --http1.1 -w "%{stderr}HTTP %{http_code}\n" \
  --resolve backend.example.com:8443:127.0.0.1 \
  --cert $CERTS/orchestrator.crt \
  --key $CERTS/orchestrator.key \
  -H "Authorization: Bearer $FINANCE_JWT" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get-balance","arguments":{"account_id":"acct-123"}}}' \
  https://backend.example.com:8443/mcp | jq
```

**Expected:** `HTTP 200` with the MCP JSON-RPC tool result and `_meta.identity`. The request reached the mock MCP server.

### 2. Unauthorized MCP tool → 403

Same finance JWT, but now calling MCP tool `create-user` which requires `admin:create`. No match → denied:

```bash
curl -sk --http1.1 -w "%{stderr}HTTP %{http_code}\n" \
  --resolve backend.example.com:8443:127.0.0.1 \
  --cert $CERTS/orchestrator.crt \
  --key $CERTS/orchestrator.key \
  -H "Authorization: Bearer $FINANCE_JWT" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"create-user","arguments":{"username":"bob","role":"viewer"}}}' \
  https://backend.example.com:8443/mcp | jq
```

**Expected:** `HTTP 403` with an RFC 6750 `WWW-Authenticate: Bearer error="insufficient_scope", scope="admin:create"` header *(use `-i` without `| jq` to inspect response headers)* and minimal JSON body:

```json
{
  "error": "insufficient_scope"
}
```

OPA denied the request — the finance JWT doesn't have `admin:create` scope. NGF blocked it at the HTTP transport layer, so the MCP server never saw this request.

## What's happening under the hood

### OPA policy — MCP tool-to-scope mapping

```rego
# opa/policy.rego
package demo2

import rego.v1

default allow := false

public_mcp_methods := {"initialize", "tools/list"}

required_scope := {
    "get-balance":    "finance:read",
    "update-balance": "finance:write",
    "create-user":    "admin:create",
}

allow if {
    input.mcp_method in public_mcp_methods
}

allow if {
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    required in input.scopes
}

missing_scope := required if {
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    not required in input.scopes
}
```

Simple and declarative: handshake/discovery (`initialize`, `tools/list`) is permitted, while `tools/call` checks that the JWT's scope list contains the scope required for `input.tool` (and reports `missing_scope` so NGF can emit an RFC 6750 `WWW-Authenticate` challenge).

### NJS script — the bridge between NGF and OPA

```javascript
// 0-setup/ngf/njs/authz.js (simplified)
async function authorize(r) {
    // 1. Decode JWT from Authorization header
    var claims = JSON.parse(Buffer.from(token.split('.')[1], 'base64url'));

    // 2. Asynchronously read JSON-RPC body (cached for upstream proxy_pass)
    var req = JSON.parse(await r.readRequestText());

    // 3. Build OPA input and query OPA via internal subrequest
    var opaInput = {
        input: {
            sub: claims.sub,
            scopes: scopes,
            mcp_method: req.method,
            tool: req.params && req.params.name,
        }
    };
    var policy = r.variables.opa_policy || 'demo2';
    var resp = await r.subrequest('/opa-authz/' + policy, { method: 'POST', body: JSON.stringify(opaInput) });

    // 4. Return cleanly to allow proxy_pass, or send RFC 6750 HTTP 403
    if (opaResult.result && opaResult.result.allow === true) return;
    if (opaResult.result && opaResult.result.missing_scope) {
        r.headersOut['WWW-Authenticate'] = 'Bearer error="insufficient_scope", scope="' + opaResult.result.missing_scope + '"';
        r.return(403, JSON.stringify({ error: 'insufficient_scope' }));
        return;
    }
    r.return(403, JSON.stringify({ error: 'forbidden' }));
}
```

### SnippetsPolicy + SnippetsFilter — wiring OPA authorization

`ngf/snippetspolicy.yaml` registers `authz.js` and a generic `/opa-authz/` → `http://opa.../v1/data/` proxy once on the Gateway (merged alongside Demo 1's `agent-identity` `SnippetsPolicy`). Demo 2's route-level `SnippetsFilter` then needs only 2 lines to pick the OPA package (`demo2`) and attach `js_access`:

```yaml
# ngf/snippetsfilter.yaml (key section)
snippets:
  - context: http.server.location
    value: |
      js_var $opa_policy "demo2";
      js_access authz.authorize;
```

NGF's `js_access` runs the NJS handler directly on the main request during NGINX's access phase before proxying to the mock MCP server. Returning normally lets NGINX proxy the request (with the cached POST body intact); calling `r.return(403, ...)` rejects it at the gateway with an RFC 6750 `WWW-Authenticate` header and minimal JSON error.

### Sample NGF ↔ OPA payloads

When Example 2 (`FINANCE_JWT` calling `create-user`) runs, NGF sends this request to OPA (`POST http://opa.opa.svc.cluster.local:8181/v1/data/demo2`):

```json
{
  "input": {
    "sub": "orchestrator-agent",
    "scopes": ["finance:read", "finance:write"],
    "mcp_method": "tools/call",
    "tool": "create-user",
    "client_identity": "spiffe://cluster.local/ns/default/sa/orchestrator-agent"
  }
}
```

OPA responds (`200 OK`):

```json
{
  "result": {
    "allow": false,
    "missing_scope": "admin:create",
    "public_mcp_methods": ["initialize", "tools/list"],
    "required_scope": {
      "create-user": "admin:create",
      "get-balance": "finance:read",
      "update-balance": "finance:write"
    }
  }
}
```

Because `allow` is `false` and `missing_scope` is `"admin:create"`, `authz.js` responds to the client with `HTTP 403`, `WWW-Authenticate: Bearer error="insufficient_scope", scope="admin:create"`, and `{"error":"insufficient_scope"}`. For Example 1 (`get-balance`), OPA returns `"allow": true` (and omits `missing_scope`), letting NGINX proxy to the MCP server.

## Key files

| File | Purpose |
|---|---|
| `ngf/snippetspolicy.yaml` | Gateway-level `authz.js` import and generic `/opa-authz/` proxy |
| `ngf/snippetsfilter.yaml` | Selects `demo2` via `$opa_policy` and attaches `js_access` |
| `ngf/httproute.yaml` | Routes traffic through the authz SnippetsFilter |
| [`opa/policy.rego`](opa/policy.rego) | OPA policy: maps MCP tools to required scopes |
| [`../0-setup/ngf/njs/authz.js`](../0-setup/ngf/njs/authz.js) | NJS: decodes JWT, reads MCP JSON-RPC body, calls OPA |
| `setup.sh` | Mints JWT, loads OPA policy, applies NGF configs |

## Next

Identity is proven, actions are authorized — but what happens when **one agent acts on behalf of another**? → [Demo 3: Validating Delegated Access](../3-validating-delegated-access/)
