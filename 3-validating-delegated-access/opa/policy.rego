package demo3

import rego.v1

default allow := false

# MCP handshake and discovery methods allowed when delegation (if present) is valid
public_mcp_methods := {"initialize", "tools/list"}

# Map MCP tools to required scopes
required_scope := {
    "get-balance":    "finance:read",
    "update-balance": "finance:write",
    "create-user":    "admin:create",
}

# Map each calling agent to the prior agents allowed to delegate to it
allowed_delegators := {
    "spiffe://cluster.local/ns/default/sa/orchestrator-agent": {
        "spiffe://cluster.local/ns/default/sa/assistant-agent",
    },
}

# Allow MCP handshake and tool discovery (still verifying delegation if present)
allow if {
    input.mcp_method in public_mcp_methods
    check_delegation
}

# Allow tools/call if:
#   1. The JWT scope covers the requested MCP tool
#   2. If an act (actor) claim is present:
#      a. Outermost act.sub matches the caller's mTLS SPIFFE ID (proof-of-possession)
#      b. Prior actor (act.act.sub) is an authorized delegator for this caller
allow if {
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    required in input.scopes

    # If delegation claim present, verify proof-of-possession and authorized delegator
    check_delegation
}

# Report the missing scope when delegation is valid so NGF can return an RFC 6750 challenge
missing_scope := required if {
    check_delegation
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    not required in input.scopes
}

# No act claim = direct call, no delegation check needed
check_delegation if {
    not input.act
}

# act claim present:
#   1. Outermost act.sub matches caller's mTLS SPIFFE ID (RFC 8693 §4.1 PoP)
#   2. Prior actor (act.act.sub) is in allowed_delegators for this caller
#   3. No deeper unverified hops behind the authorized delegator
check_delegation if {
    input.act.sub == input.client_identity
    input.act.act.sub in allowed_delegators[input.act.sub]
    not input.act.act.act
}
