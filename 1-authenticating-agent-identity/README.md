# Demo 1: Authenticating Agent Identity

> *"How do we know this agent is who it claims to be?"*

## The problem

Agents spin up and die dynamically in Kubernetes. Static API keys and IP allowlists don't scale. We need a way for agents to cryptographically prove their identity on every request.

## NGF's answer

NGINX Gateway Fabric terminates mTLS at the gateway. Agents must present a client certificate signed by a trusted CA — without one, the connection is rejected before it reaches any backend. On success, an NJS script extracts the agent's SPIFFE ID from the certificate's SAN URI and forwards it upstream as a header.

```
Agent                        NGF                        Backend
  |                           |                           |
  |-- client cert + request ->|                           |
  |                           |-- validate cert           |
  |                           |   trusted CA? ✓           |
  |                           |   not expired? ✓          |
  |                           |   extract SPIFFE ID       |
  |                           |                           |
  |                           |-- forward + identity hdr->|
  |                           |                           |-- echo headers
  |<-------- response --------|<-------- response --------|
```

## Setup

Make sure the infrastructure is running (`0-setup/setup.sh`), then:

```bash
./setup.sh
```

This generates:
- A **CA** (Agent Identity CA) that signs agent certificates
- An **orchestrator-agent** client cert with a SPIFFE ID in the SAN URI
- An **untrusted** self-signed cert (for negative testing)
- K8s secrets and NGF Gateway/SnippetsPolicy/HTTPRoute configs

## Try it yourself

### 1. No client cert → rejected

An agent that doesn't present a certificate gets rejected at the TLS layer. Use `-v` to see the handshake:

```bash
curl -skv --http1.1 --resolve backend.example.com:8443:127.0.0.1 \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  https://backend.example.com:8443/mcp
```

**Expected:** Look for these key lines in the verbose output:

```
* (304) (IN), TLS handshake, Request CERT (13):   ← NGF asks for a client cert
* (304) (OUT), TLS handshake, Certificate (11):    ← curl sends an empty one
...
> POST /mcp HTTP/1.1
...
* Empty reply from server
```

NGF demanded a certificate during the TLS handshake, got nothing valid, and dropped the connection. No HTTP response — the agent never reached the MCP server.

### 2. Untrusted certificate → rejected

An agent presenting a certificate NOT signed by our trusted CA:

```bash
curl -skv --http1.1 --resolve backend.example.com:8443:127.0.0.1 \
  --cert certs/untrusted.crt \
  --key certs/untrusted.key \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  https://backend.example.com:8443/mcp
```

**Expected:** Same `Empty reply from server`. The cert is valid on its own (self-signed), but it wasn't issued by the CA that NGF trusts. Rejected at the TLS layer — same as having no cert at all.

### 3. Valid certificate → accepted, identity extracted

An agent presenting a certificate signed by our trusted CA calls MCP `tools/list`:

```bash
curl -sk --http1.1 --resolve backend.example.com:8443:127.0.0.1 \
  --cert certs/orchestrator.crt \
  --key certs/orchestrator.key \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  https://backend.example.com:8443/mcp | jq
```

**Expected:**

```json
{
    "jsonrpc": "2.0",
    "id": 1,
    "result": {
        "tools": [
            { "name": "get-balance", "..." : "..." },
            { "name": "update-balance", "..." : "..." },
            { "name": "create-user", "..." : "..." }
        ],
        "_meta": {
            "identity": {
                "X-Client-SPIFFE-ID": "spiffe://cluster.local/ns/default/sa/orchestrator-agent",
                "Host": "backend.example.com:8443"
            }
        }
    }
}
```

Notice in `_meta.identity`:
- **`X-Client-SPIFFE-ID`** — the full SPIFFE ID, extracted from the verified client cert's SAN URI by NJS

The MCP server didn't have to do any certificate validation — NGF handled it all and passed the verified SPIFFE ID header upstream.

### Inspect the certificate yourself

To see what's in the orchestrator cert:

```bash
openssl x509 -in certs/orchestrator.crt -text -noout | grep -A1 'Subject:\|Subject Alternative'
```

You'll see the CN in the Subject and the SPIFFE ID in the SAN URI.

## What's happening under the hood

### Gateway — require client certs

```yaml
# ngf/gateway.yaml (key section)
spec:
  tls:
    frontend:
      default:
        validation:
          caCertificateRefs:
            - kind: Secret
              name: agent-ca        # ← CA cert that signs agent certs
          mode: AllowValidOnly      # ← reject if no valid cert
```

NGF uses the Gateway API's `tls.frontend` to configure client certificate validation. `AllowValidOnly` means no cert = no entry.

### SnippetsPolicy — extract & forward SPIFFE identity

A single Gateway-level `SnippetsPolicy` extracts `$client_spiffe_id` from the verified mTLS client cert and forwards `X-Client-SPIFFE-ID` on every route behind the Gateway (preventing any route from forgetting it or letting a client spoof the header):

```yaml
# ngf/snippetspolicy.yaml (key section — namespace: nginx-gateway)
snippets:
  - context: http
    value: |
      js_import identity from /etc/nginx/njs/extract-identity.js;
      js_set $client_spiffe_id identity.setIdentityHeaders;
  - context: http.server.location
    value: |
      proxy_set_header X-Client-SPIFFE-ID $client_spiffe_id;
```

The NJS script ([`../0-setup/ngf/njs/extract-identity.js`](../0-setup/ngf/njs/extract-identity.js)) parses the PEM certificate's ASN.1 structure to find the SAN URI containing the SPIFFE ID. It uses the [x509.js parser from the official njs-examples repo](https://github.com/nginx/njs-examples/#reading-subject-alternative-from-client-certificate). All NJS scripts live in `0-setup/ngf/njs/` and are mounted into the NGF data plane at install time.

## Key files

| File | Purpose |
|---|---|
| `ngf/gateway.yaml` | Gateway with mTLS — `tls.frontend` requires valid client certs |
| `ngf/snippetspolicy.yaml` | Gateway-wide SPIFFE ID extraction (`$client_spiffe_id`) + `X-Client-SPIFFE-ID` header forwarding |
| `ngf/httproute.yaml` | Routes `backend.example.com` → backend service |
| [`../0-setup/ngf/njs/extract-identity.js`](../0-setup/ngf/njs/extract-identity.js) | Parses cert SAN URI for SPIFFE ID |
| [`../0-setup/ngf/njs/x509.js`](../0-setup/ngf/njs/x509.js) | ASN.1/X.509 parser (from nginx/njs-examples) |
| `setup.sh` | Generates certs, secrets, applies configs |

## Next

With identity proven, the next question is: **what is this agent allowed to do?** → [Demo 2: Authorizing Agent Actions](../2-authorizing-agent-actions/)
