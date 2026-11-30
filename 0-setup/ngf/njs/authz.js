/**
 * NJS authorization script for NGF → OPA (MCP JSON-RPC 2.0 aware).
 *
 * Called via js_access in NGINX's access phase. Reads the client request body
 * asynchronously via r.readRequestText() (cached on the request so proxy_pass
 * still forwards it upstream), decodes the JWT, extracts the MCP method and
 * tool name from the JSON-RPC 2.0 payload, and queries OPA.
 *
 * Flow:
 * 1. Decodes the JWT from the Authorization header
 * 2. Reads the MCP JSON-RPC 2.0 payload (method + params.name)
 * 3. Extracts the caller's SPIFFE ID from the mTLS client cert (via extract-identity.js)
 * 4. Sends {sub, scopes, mcp_method, tool, client_identity, act} to OPA
 * 5. Returns cleanly (allow → proxy_pass) or sends RFC 6750 401/403/500 JSON (deny)
 *
 * Used by Demo 2 (tool scope authz) and Demo 3 (delegation + PoP).
 * The client_identity and act fields are only relevant when the OPA policy
 * checks delegation — Demo 2's policy simply ignores them.
 */

import identity from 'extract-identity.js';

function sendGatewayError(r, httpStatus, payload, wwwAuthenticate) {
    if (wwwAuthenticate) {
        r.headersOut['WWW-Authenticate'] = wwwAuthenticate;
    }
    r.headersOut['Content-Type'] = 'application/json';
    r.return(httpStatus, JSON.stringify(payload));
}

function formatActChain(act) {
    var chain = [];
    var cur = act;
    while (cur && typeof cur === 'object' && chain.length < 16) {
        if (cur.sub) chain.push(cur.sub);
        cur = cur.act;
    }
    return chain.length ? chain.join(' <- ') : 'none';
}

async function authorize(r) {
    // Extract JWT payload
    var authHeader = r.headersIn['Authorization'] || '';
    var token = authHeader.replace(/^Bearer\s+/i, '');
    var claims = {};

    if (token) {
        try {
            var parts = token.split('.');
            var payload = Buffer.from(parts[1], 'base64url').toString();
            claims = JSON.parse(payload);
        } catch (e) {
            r.error('Failed to decode JWT: ' + e.message);
            sendGatewayError(r, 401, { error: 'invalid_token' }, 'Bearer error="invalid_token"');
            return;
        }
    } else {
        sendGatewayError(r, 401, { error: 'unauthorized' }, 'Bearer');
        return;
    }

    // Read the client request body asynchronously (cached for upstream proxy_pass)
    var body = '';
    try {
        body = await r.readRequestText();
    } catch (e) {
        r.warn('Failed to read request body: ' + e.message);
    }

    // Extract MCP JSON-RPC 2.0 fields (method + params.name for tools/call)
    var mcpMethod = '';
    var tool = '';
    try {
        if (body) {
            var req = JSON.parse(body);
            mcpMethod = req.method || '';
            if (req.params && typeof req.params.name === 'string') {
                tool = req.params.name;
            }
        }
    } catch (e) {
        // No body or not JSON — mcpMethod and tool stay empty
    }

    // Build OPA input (extract SPIFFE ID from client cert SAN URI, fallback to DN)
    var scopes = (claims.scope || '').split(' ').filter(Boolean);
    var clientIdentity = identity.setIdentityHeaders(r);
    var opaInput = {
        input: {
            sub: claims.sub || '',
            scopes: scopes,
            mcp_method: mcpMethod,
            tool: tool,
            client_identity: clientIdentity,
        }
    };

    // Include act claim if present (delegation chain)
    if (claims.act) {
        opaInput.input.act = claims.act;
    }

    // Call OPA (route selects the policy package via js_var $opa_policy)
    var policy = r.variables.opa_policy || 'demo2';
    try {
        var resp = await r.subrequest('/opa-authz/' + policy, {
            method: 'POST',
            body: JSON.stringify(opaInput),
        });

        var opaResult = JSON.parse(resp.responseText);
        var result = opaResult.result || {};
        if (result.allow === true) {
            // Returning without calling r.return() grants access in js_access
            // and allows NGINX to continue to proxy_pass.
            return;
        } else {
            r.warn('OPA denied: sub=' + claims.sub
                + ' act=' + formatActChain(claims.act)
                + ' client=' + (clientIdentity || 'none')
                + ' mcp_method=' + mcpMethod
                + ' tool=' + tool);
            if (result.missing_scope) {
                sendGatewayError(
                    r,
                    403,
                    { error: 'insufficient_scope' },
                    'Bearer error="insufficient_scope", scope="' + result.missing_scope + '"'
                );
            } else {
                sendGatewayError(r, 403, { error: 'forbidden' });
            }
            return;
        }
    } catch (e) {
        r.error('OPA call failed: ' + e.message);
        sendGatewayError(r, 500, { error: 'policy_check_failed' });
        return;
    }
}

export default { authorize };
