/**
 * NJS script to extract the SPIFFE ID from a client certificate's SAN URI.
 *
 * Uses the x509.js ASN.1 parser from the official njs-examples repo:
 * https://github.com/nginx/njs-examples/#reading-subject-alternative-from-client-certificate
 *
 * Falls back to $ssl_client_s_dn if no SPIFFE ID is found.
 */

import x509 from 'x509.js';

function extractSpiffeId(r) {
    var cert = r.variables.ssl_client_raw_cert;
    if (!cert) {
        return r.variables.ssl_client_s_dn || '';
    }

    try {
        var parsed = x509.parse_pem_cert(cert);

        // subjectAltName OID is 2.5.29.17
        var san = x509.get_oid_value(parsed, "2.5.29.17");
        if (san && Array.isArray(san)) {
            // san is a nested array; walk it to find a spiffe:// URI
            var flat = JSON.stringify(san);
            var match = flat.match(/spiffe:\/\/[^"]+/);
            if (match) {
                return match[0];
            }
        }
    } catch (e) {
        r.error('Failed to parse client cert for SPIFFE ID: ' + e);
    }

    // Fallback to Subject DN
    return r.variables.ssl_client_s_dn || '';
}

function setIdentityHeaders(r) {
    return extractSpiffeId(r);
}

export default { setIdentityHeaders };
