/**
 * Lightweight mock MCP (Model Context Protocol) JSON-RPC 2.0 server in NJS.
 *
 * Implements Streamable HTTP POST /mcp with:
 *   - initialize
 *   - tools/list
 *   - tools/call (get-balance, update-balance, create-user)
 *
 * Every JSON-RPC response includes `_meta.identity` echoing the verified
 * client identity headers injected by NGINX Gateway Fabric.
 */

var TOOLS = [
    {
        name: 'get-balance',
        description: 'Read the current balance for a finance account',
        inputSchema: {
            type: 'object',
            properties: {
                account_id: { type: 'string', description: 'Account identifier' }
            },
            required: ['account_id']
        }
    },
    {
        name: 'update-balance',
        description: 'Update the balance for a finance account',
        inputSchema: {
            type: 'object',
            properties: {
                account_id: { type: 'string', description: 'Account identifier' },
                amount: { type: 'number', description: 'New balance amount' }
            },
            required: ['account_id', 'amount']
        }
    },
    {
        name: 'create-user',
        description: 'Create a new user account (admin only)',
        inputSchema: {
            type: 'object',
            properties: {
                username: { type: 'string', description: 'Username to create' },
                role: { type: 'string', description: 'Assigned role' }
            },
            required: ['username']
        }
    }
];

function extractIdentity(r) {
    return {
        'X-Client-SPIFFE-ID': r.headersIn['X-Client-SPIFFE-ID'] || '',
        'Host': r.headersIn['Host'] || ''
    };
}

function jsonRpcResult(r, id, result) {
    r.headersOut['Content-Type'] = 'application/json';
    r.return(200, JSON.stringify({
        jsonrpc: '2.0',
        id: id !== undefined ? id : null,
        result: result
    }));
}

function jsonRpcError(r, httpStatus, id, code, message, data) {
    var err = { code: code, message: message };
    if (data !== undefined) {
        err.data = data;
    }
    r.headersOut['Content-Type'] = 'application/json';
    r.return(httpStatus, JSON.stringify({
        jsonrpc: '2.0',
        id: id !== undefined ? id : null,
        error: err
    }));
}

function executeTool(name, args) {
    var a = args || {};

    if (name === 'get-balance') {
        return {
            account_id: a.account_id || 'acct-123',
            balance: 42500.00,
            currency: 'USD'
        };
    }

    if (name === 'update-balance') {
        return {
            account_id: a.account_id || 'acct-123',
            balance: a.amount !== undefined ? a.amount : 45000.00,
            currency: 'USD',
            status: 'updated'
        };
    }

    if (name === 'create-user') {
        return {
            user_id: 'usr-001',
            username: a.username || 'alice',
            role: a.role || 'viewer',
            status: 'created'
        };
    }

    return null;
}

async function handleMcp(r) {
    if (r.method !== 'POST') {
        jsonRpcError(r, 405, null, -32600, 'MCP endpoint requires HTTP POST');
        return;
    }

    var body = '';
    try {
        body = await r.readRequestText();
    } catch (e) {
        jsonRpcError(r, 400, null, -32700, 'Failed to read request body: ' + e.message);
        return;
    }

    var req;
    try {
        req = JSON.parse(body);
    } catch (e) {
        jsonRpcError(r, 400, null, -32700, 'Parse error: invalid JSON');
        return;
    }

    if (!req || req.jsonrpc !== '2.0' || typeof req.method !== 'string') {
        jsonRpcError(r, 400, req ? req.id : null, -32600, 'Invalid Request: expected JSON-RPC 2.0 payload');
        return;
    }

    var identity = extractIdentity(r);

    if (req.method === 'initialize') {
        jsonRpcResult(r, req.id, {
            protocolVersion: '2025-03-26',
            capabilities: { tools: {} },
            serverInfo: {
                name: 'mock-mcp-server',
                version: '0.1.0'
            },
            _meta: { identity: identity }
        });
        return;
    }

    if (req.method === 'tools/list') {
        jsonRpcResult(r, req.id, {
            tools: TOOLS,
            _meta: { identity: identity }
        });
        return;
    }

    if (req.method === 'tools/call') {
        var params = req.params || {};
        var toolName = params.name || '';
        var output = executeTool(toolName, params.arguments);

        if (!output) {
            jsonRpcError(r, 400, req.id, -32602, 'Unknown tool: ' + toolName);
            return;
        }

        jsonRpcResult(r, req.id, {
            content: [
                {
                    type: 'text',
                    text: JSON.stringify(output)
                }
            ],
            isError: false,
            _meta: { identity: identity }
        });
        return;
    }

    jsonRpcError(r, 400, req.id, -32601, 'Method not found: ' + req.method);
}

function handleInfo(r) {
    r.headersOut['Content-Type'] = 'application/json';
    r.return(200, JSON.stringify({
        status: 'ok',
        server: 'mock-mcp-server',
        protocol: 'MCP JSON-RPC 2.0',
        endpoint: '/mcp',
        identity: extractIdentity(r)
    }));
}

export default { handleMcp, handleInfo };
