# NGINX Gateway Fabric + OPA: AI Agent Identity & Authorization Enforcement

A progressive, hands-on Kubernetes demo showing how **NGINX Gateway Fabric (NGF)** (open source + NJS) acts as a **Policy Enforcement Point (PEP)** alongside **Open Policy Agent (OPA)** as a **Policy Decision Point (PDP)** to secure AI agent traffic to an MCP (Model Context Protocol) server — without adding auth logic to the backend.

> Each demo directory below has its own detailed `README.md` with step-by-step `curl` commands, expected outputs, and deep dives into the NGF, NJS, and Rego configurations.

---

## Architecture

```
                                   ┌──────────────────────────────────────┐
                                   │           OPA (PDP)                  │
                                   │  • demo2 (MCP tool scopes)           │
                                   │  • demo3 (delegation + PoP)          │
                                   └──────────────────▲───────────────────┘
                                                      │ /v1/data/<policy>
┌───────────────────┐   mTLS (x509-SVID)   ┌──────────┴──────────┐   X-Client-SPIFFE-ID   ┌─────────────────────┐
│   Calling Agent   │ ───────────────────► │ NGINX Gateway Fabric│ ─────────────────────► │   Mock MCP Server   │
│ (mTLS + JWT + MCP)│   + Bearer JWT       │  (PEP + NJS)        │   POST /mcp            │  (nginx + NJS mock) │
└───────────────────┘                      └─────────────────────┘                        └─────────────────────┘
```

- **NGINX Gateway Fabric** terminates mTLS (`AllowValidOnly`), extracts the agent's SPIFFE ID from the client certificate's SAN URI via NJS, inspects MCP JSON-RPC 2.0 `tools/call` payloads in `js_access`, and enforces OPA's decision using RFC 6750 HTTP responses (`401`/`403` + `WWW-Authenticate`).
- **Open Policy Agent** evaluates declarative Rego policies for MCP tool-to-scope matching, RFC 8693 delegation proof-of-possession, and authorized delegation paths.
- **Mock MCP Server** runs on `nginx:alpine` + NJS (`POST /mcp` supporting `initialize`, `tools/list`, and `tools/call`) with zero custom container builds and zero auth code.

---

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/)
- [k3d](https://k3d.io/)
- [kubectl](https://kubernetes.io/docs/tasks/tools/)
- [Helm](https://helm.sh/)
- `openssl`, `curl`, `jq`
- *(Optional)* [jwt-cli](https://github.com/mike-engel/jwt-cli) (`brew install jwt-cli`) for inspecting generated JWTs

---

## Quick Start

### 1. Configure `.env`

```bash
cp .env.example .env
```

Review `.env` (defaults create a `k3d` cluster named `nginx-opa-agent-id-check` exposing HTTPS on port `8443`). If you are behind a corporate proxy, set `CA_CERT_PATH`.

### 2. Deploy the base infrastructure

```bash
./0-setup/setup.sh
```

This creates the `k3d` cluster and deploys:
- **NGINX Gateway Fabric** (experimental Gateway API CRDs + snippets enabled, with shared NJS modules mounted from [`0-setup/ngf/njs/`](0-setup/ngf/njs/))
- **Open Policy Agent** ([`0-setup/opa/`](0-setup/opa/); Rego policies are loaded per demo in Demos 2 & 3)
- **Mock MCP Server** in namespace `backend` ([`0-setup/backend/`](0-setup/backend/))

### 3. Run the demos in order

The three demos build progressively on one another. Open each demo's `README.md` for full explanations and manual `curl` walkthroughs, or run each demo's `setup.sh` and `test.sh`:

| Demo | Question Answered | What It Enforces | Quick Run |
|---|---|---|---|
| **[1. Authenticating Agent Identity](1-authenticating-agent-identity/README.md)** | *"Who is this agent?"* | mTLS (`AllowValidOnly`) + Gateway `SnippetsPolicy` extracting SPIFFE ID (`X-Client-SPIFFE-ID`) | `cd 1-authenticating-agent-identity && ./setup.sh && ./test.sh` |
| **[2. Authorizing Agent Actions](2-authorizing-agent-actions/README.md)** | *"Can this agent call this MCP tool?"* | `SnippetsPolicy` + 2-line `SnippetsFilter` (`js_access`) → OPA `demo2` mapping MCP tools to JWT scopes + RFC 6750 `WWW-Authenticate` | `cd 2-authorizing-agent-actions && ./setup.sh && ./test.sh` |
| **[3. Validating Delegated Access](3-validating-delegated-access/README.md)** | *"Who delegated to whom?"* | 1-line `SnippetsFilter` swap to OPA `demo3`: RFC 8693 nested `act` chain (`alice` → `assistant-agent` → `orchestrator-agent`), SPIFFE ID proof-of-possession, and `allowed_delegators` path checks | `cd 3-validating-delegated-access && ./setup.sh && ./test.sh` |

> **Note:** Demo 1 generates short-lived client certs (`24h`). If certs expire between sessions, re-run `./1-authenticating-agent-identity/setup.sh`, then re-run Demo 2's `setup.sh` (and Demo 3's `setup.sh` if running Demo 3) to re-attach the OPA `SnippetsFilter`.

---

## Repository Structure

```text
.
├── .env.example                          # Cluster & NGF version configuration template
├── 0-setup/                              # Base infrastructure (k3d, NGF, OPA, mock MCP server)
│   ├── setup.sh                          # End-to-end cluster + component deployment
│   ├── cleanup.sh                        # Tear down the k3d cluster
│   ├── create-cluster.sh                 # Create local k3d cluster
│   ├── deploy-ngf.sh                     # Install NGF + NJS ConfigMap
│   ├── deploy-opa.sh                     # Deploy OPA engine
│   ├── deploy-backend.sh                 # Deploy mock MCP backend
│   ├── backend/                          # Mock MCP JSON-RPC 2.0 server (nginx:alpine + NJS)
│   ├── ngf/njs/                          # Shared NJS modules (extract-identity.js, x509.js, authz.js)
│   └── opa/                              # OPA deployment & service (policies loaded by Demos 2 & 3)
├── 1-authenticating-agent-identity/      # Demo 1: mTLS + SPIFFE ID extraction (see README.md)
├── 2-authorizing-agent-actions/          # Demo 2: MCP tool scope enforcement + opa/policy.rego (see README.md)
├── 3-validating-delegated-access/        # Demo 3: RFC 8693 nested delegation + opa/policy.rego (see README.md)
└── article/                              # Accompanying article draft & architecture diagram
```

---

## Cleanup

Delete the local `k3d` cluster when finished:

```bash
./0-setup/cleanup.sh
```
