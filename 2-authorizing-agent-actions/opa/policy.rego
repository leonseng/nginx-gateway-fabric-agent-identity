package demo2

import rego.v1

default allow := false

# MCP handshake and discovery methods allowed for any authenticated agent
public_mcp_methods := {"initialize", "tools/list"}

# Map MCP tools to required scopes
required_scope := {
    "get-balance":    "finance:read",
    "update-balance": "finance:write",
    "create-user":    "admin:create",
}

# Allow MCP handshake and tool discovery
allow if {
    input.mcp_method in public_mcp_methods
}

# Allow tools/call if the JWT contains the scope required for the requested MCP tool
allow if {
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    required in input.scopes
}

# Report the missing scope so NGF can return an RFC 6750 insufficient_scope challenge
missing_scope := required if {
    input.mcp_method == "tools/call"
    required := required_scope[input.tool]
    not required in input.scopes
}
