export const GOOGLE_AUTH_ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth";
export const GOOGLE_TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token";
export const GOOGLE_REVOKE_ENDPOINT = "https://oauth2.googleapis.com/revoke";

export const OPENID_SCOPE = "openid";
export const DRIVE_APPDATA_SCOPE = "https://www.googleapis.com/auth/drive.appdata";
export const ALLOWED_SCOPES = Object.freeze([OPENID_SCOPE, DRIVE_APPDATA_SCOPE]);

function getCrypto() {
  if (!globalThis.crypto || !globalThis.crypto.subtle || !globalThis.crypto.getRandomValues) {
    throw new Error("WebCrypto API is unavailable in this environment");
  }
  return globalThis.crypto;
}

/**
 * Encodes raw bytes as unpadded base64url (RFC 7636 / RFC 4648).
 * @param {Uint8Array} bytes
 * @returns {string}
 */
export function base64UrlEncode(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  const base64 =
    typeof btoa === "function"
      ? btoa(binary)
      : Buffer.from(bytes).toString("base64");
  return base64.replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

/**
 * Decodes an unpadded or padded base64url string to bytes.
 * @param {string} input
 * @returns {Uint8Array}
 */
export function base64UrlDecodeToBytes(input) {
  const normalized = input.replace(/-/g, "+").replace(/_/g, "/");
  const paddingNeeded = (4 - (normalized.length % 4)) % 4;
  const padded = normalized + "=".repeat(paddingNeeded);
  if (typeof atob === "function") {
    const raw = atob(padded);
    const out = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i += 1) {
      out[i] = raw.charCodeAt(i);
    }
    return out;
  }
  return new Uint8Array(Buffer.from(padded, "base64"));
}

/**
 * Generates an RFC 7636 S256 PKCE verifier/challenge pair plus CSRF state token.
 * @returns {Promise<{ codeVerifier: string, codeChallenge: string, codeChallengeMethod: "S256", state: string }>}
 */
export async function generatePkcePair() {
  const cryptoApi = getCrypto();
  const verifierBytes = new Uint8Array(48);
  const stateBytes = new Uint8Array(24);
  cryptoApi.getRandomValues(verifierBytes);
  cryptoApi.getRandomValues(stateBytes);

  const codeVerifier = base64UrlEncode(verifierBytes);
  const state = base64UrlEncode(stateBytes);

  const encoded = new TextEncoder().encode(codeVerifier);
  const digest = new Uint8Array(await cryptoApi.subtle.digest("SHA-256", encoded));
  const codeChallenge = base64UrlEncode(digest);

  return {
    codeVerifier,
    codeChallenge,
    codeChallengeMethod: "S256",
    state,
  };
}

/**
 * Enforces strict Non-Sensitive scope policy (only `openid` and `drive.appdata`).
 * @param {string[]} scopes
 * @returns {string[]}
 */
export function validateRequestedScopes(scopes) {
  if (!Array.isArray(scopes) || scopes.length === 0) {
    throw new Error("OAuth scopes must be a non-empty array");
  }
  const unique = [];
  for (const scope of scopes) {
    if (!ALLOWED_SCOPES.includes(scope)) {
      throw new Error(`Disallowed OAuth scope requested: ${scope}`);
    }
    if (!unique.includes(scope)) {
      unique.push(scope);
    }
  }
  if (!unique.includes(OPENID_SCOPE) || !unique.includes(DRIVE_APPDATA_SCOPE)) {
    throw new Error("OAuth scopes must include both openid and drive.appdata");
  }
  return unique;
}

/**
 * Builds the Google OAuth 2.0 PKCE authorization URL for the static Web PWA.
 */
export function buildWebPwaAuthUrl({
  clientId,
  redirectUri,
  codeChallenge,
  state,
  scopes = ALLOWED_SCOPES,
}) {
  if (!clientId || !String(clientId).trim()) {
    throw new Error("OAuth Client ID is required");
  }
  if (!redirectUri || !String(redirectUri).trim()) {
    throw new Error("Redirect URI is required");
  }
  if (!codeChallenge || !state) {
    throw new Error("PKCE codeChallenge and CSRF state are required");
  }
  const validatedScopes = validateRequestedScopes(scopes);

  const url = new URL(GOOGLE_AUTH_ENDPOINT);
  url.searchParams.set("client_id", String(clientId).trim());
  url.searchParams.set("redirect_uri", String(redirectUri).trim());
  url.searchParams.set("response_type", "code");
  url.searchParams.set("scope", validatedScopes.join(" "));
  url.searchParams.set("code_challenge", codeChallenge);
  url.searchParams.set("code_challenge_method", "S256");
  url.searchParams.set("state", state);
  url.searchParams.set("include_granted_scopes", "false");
  url.searchParams.set("prompt", "select_account");
  return url.toString();
}

/**
 * Parses and validates OAuth 2.0 redirect parameters against expected CSRF state.
 * @param {string} urlOrSearch
 * @param {string} expectedState
 * @returns {{ code: string, state: string }}
 */
export function parseOAuthCallback(urlOrSearch, expectedState) {
  let params;
  if (urlOrSearch.startsWith("http://") || urlOrSearch.startsWith("https://")) {
    params = new URL(urlOrSearch).searchParams;
  } else {
    const stripped = urlOrSearch.startsWith("?") ? urlOrSearch.slice(1) : urlOrSearch;
    params = new URLSearchParams(stripped);
  }

  const error = params.get("error");
  if (error) {
    const desc = params.get("error_description") || error;
    throw new Error(`OAuth authorization error: ${desc}`);
  }

  const state = params.get("state");
  if (!expectedState || state !== expectedState) {
    throw new Error("OAuth state mismatch (possible CSRF attempt)");
  }

  const code = params.get("code");
  if (!code) {
    throw new Error("Missing authorization code in OAuth callback");
  }

  return { code, state };
}

/**
 * Builds the `application/x-www-form-urlencoded` body for public PKCE code exchange
 * without embedding any client secret.
 */
export function buildTokenExchangeBody({ clientId, redirectUri, code, codeVerifier }) {
  if (!clientId || !redirectUri || !code || !codeVerifier) {
    throw new Error("clientId, redirectUri, code, and codeVerifier are required for token exchange");
  }
  return new URLSearchParams({
    client_id: String(clientId).trim(),
    redirect_uri: String(redirectUri).trim(),
    code: String(code),
    code_verifier: String(codeVerifier),
    grant_type: "authorization_code",
  });
}

/**
 * Exchanges an authorization code for access and ID tokens via Google's token endpoint.
 */
export async function exchangeCodeForTokens({
  clientId,
  redirectUri,
  code,
  codeVerifier,
  fetchImpl = globalThis.fetch,
}) {
  if (typeof fetchImpl !== "function") {
    throw new Error("fetch implementation is required for OAuth token exchange");
  }
  const body = buildTokenExchangeBody({ clientId, redirectUri, code, codeVerifier });
  const response = await fetchImpl(GOOGLE_TOKEN_ENDPOINT, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: body.toString(),
  });

  if (!response.ok) {
    const errText = await response.text().catch(() => "");
    throw new Error(`Token exchange failed (${response.status}): ${errText || "unknown error"}`);
  }

  const payload = await response.json();
  if (!payload || !payload.access_token) {
    throw new Error("Token exchange response omitted access_token");
  }
  return payload;
}

/**
 * Extracts the pseudonymous OpenID `sub` claim locally from an ID token JWT payload.
 * @param {string} idToken
 * @returns {string}
 */
export function extractSubjectFromIdToken(idToken) {
  if (!idToken || typeof idToken !== "string") {
    throw new Error("ID token is required to derive pseudonymous account subject");
  }
  const parts = idToken.split(".");
  if (parts.length !== 3 || !parts[1]) {
    throw new Error("Malformed OpenID ID token format");
  }
  const payloadBytes = base64UrlDecodeToBytes(parts[1]);
  const payload = JSON.parse(new TextDecoder().decode(payloadBytes));
  if (!payload || typeof payload.sub !== "string" || !payload.sub.trim()) {
    throw new Error("OpenID ID token does not contain a valid sub claim");
  }
  return payload.sub;
}

/**
 * Revokes an active OAuth access or refresh token against Google's revocation endpoint.
 */
export async function revokeOAuthToken(token, fetchImpl = globalThis.fetch) {
  if (!token || typeof fetchImpl !== "function") {
    return false;
  }
  const body = new URLSearchParams({ token: String(token) });
  const response = await fetchImpl(GOOGLE_REVOKE_ENDPOINT, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: body.toString(),
  });
  return response.ok;
}
