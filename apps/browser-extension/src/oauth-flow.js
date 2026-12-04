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

export function base64UrlEncode(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) {
    binary += String.fromCharCode(bytes[i]);
  }
  const base64 =
    typeof btoa === "function" ? btoa(binary) : Buffer.from(bytes).toString("base64");
  return base64.replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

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
 * Validates extension redirect URIs identically to `core/sync::build_web_extension_auth_url`:
 * permits `https://<id>.chromiumapp.org/...`, `https://<id>.extensions.allizom.org/...`,
 * or Safari custom extension schemes while rejecting `http://` and untrusted HTTPS origins.
 */
export function validateExtensionRedirectUri(redirectUri) {
  const trimmed = String(redirectUri || "").trim();
  if (!trimmed || !trimmed.includes("://")) {
    throw new Error("Extension redirect URI must be non-empty and contain a scheme");
  }
  if (trimmed.startsWith("http://")) {
    throw new Error("Plaintext http:// extension redirect URIs are not permitted");
  }
  if (trimmed.startsWith("https://")) {
    const parsed = new URL(trimmed);
    const host = parsed.hostname.toLowerCase();
    const isChromium =
      host.endsWith(".chromiumapp.org") && host.length > ".chromiumapp.org".length;
    const isFirefox =
      host.endsWith(".extensions.allizom.org") && host.length > ".extensions.allizom.org".length;
    if (!isChromium && !isFirefox) {
      throw new Error(
        "WebExtension HTTPS redirect URI must use *.chromiumapp.org or *.extensions.allizom.org",
      );
    }
  }
  return trimmed;
}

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

export async function generatePkcePair() {
  const cryptoApi = getCrypto();
  const verifierBytes = new Uint8Array(48);
  const stateBytes = new Uint8Array(24);
  cryptoApi.getRandomValues(verifierBytes);
  cryptoApi.getRandomValues(stateBytes);

  const codeVerifier = base64UrlEncode(verifierBytes);
  const state = base64UrlEncode(stateBytes);
  const digest = new Uint8Array(
    await cryptoApi.subtle.digest("SHA-256", new TextEncoder().encode(codeVerifier)),
  );
  const codeChallenge = base64UrlEncode(digest);

  return {
    codeVerifier,
    codeChallenge,
    codeChallengeMethod: "S256",
    state,
  };
}

export function buildWebExtensionAuthUrl({
  clientId,
  redirectUri,
  codeChallenge,
  state,
  scopes = ALLOWED_SCOPES,
}) {
  if (!clientId || !String(clientId).trim()) {
    throw new Error("OAuth Client ID is required");
  }
  if (!codeChallenge || !state) {
    throw new Error("PKCE codeChallenge and CSRF state are required");
  }
  const safeRedirect = validateExtensionRedirectUri(redirectUri);
  const validatedScopes = validateRequestedScopes(scopes);

  const url = new URL(GOOGLE_AUTH_ENDPOINT);
  url.searchParams.set("client_id", String(clientId).trim());
  url.searchParams.set("redirect_uri", safeRedirect);
  url.searchParams.set("response_type", "code");
  url.searchParams.set("scope", validatedScopes.join(" "));
  url.searchParams.set("code_challenge", codeChallenge);
  url.searchParams.set("code_challenge_method", "S256");
  url.searchParams.set("state", state);
  url.searchParams.set("include_granted_scopes", "false");
  url.searchParams.set("prompt", "select_account");
  return url.toString();
}

export function parseOAuthCallback(redirectedUrl, expectedState) {
  const raw = String(redirectedUrl || "");
  const queryStart = raw.indexOf("?");
  const queryStr = queryStart >= 0 ? raw.slice(queryStart + 1) : raw;
  const params = new URLSearchParams(queryStr);

  const err = params.get("error");
  if (err) {
    const desc = params.get("error_description") || err;
    throw new Error(`OAuth authorization failed: ${desc}`);
  }

  const state = params.get("state");
  if (!expectedState || state !== expectedState) {
    throw new Error("OAuth CSRF state mismatch");
  }

  const code = params.get("code");
  if (!code) {
    throw new Error("OAuth callback omitted authorization code");
  }
  return { code, state };
}

export function buildTokenExchangeBody({ clientId, redirectUri, code, codeVerifier }) {
  if (!clientId || !redirectUri || !code || !codeVerifier) {
    throw new Error("clientId, redirectUri, code, and codeVerifier are required");
  }
  return new URLSearchParams({
    client_id: String(clientId).trim(),
    redirect_uri: validateExtensionRedirectUri(redirectUri),
    code: String(code),
    code_verifier: String(codeVerifier),
    grant_type: "authorization_code",
  });
}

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
    const msg = await response.text().catch(() => "");
    throw new Error(`Token exchange failed (${response.status}): ${msg || "unknown error"}`);
  }
  const json = await response.json();
  if (!json || !json.access_token) {
    throw new Error("OAuth token response omitted access_token");
  }
  return json;
}

export function extractSubjectFromIdToken(idToken) {
  if (!idToken || typeof idToken !== "string") {
    throw new Error("ID token is required to extract pseudonymous account subject");
  }
  const parts = idToken.split(".");
  if (parts.length !== 3 || !parts[1]) {
    throw new Error("Malformed OpenID ID token");
  }
  const payload = JSON.parse(new TextDecoder().decode(base64UrlDecodeToBytes(parts[1])));
  if (!payload || typeof payload.sub !== "string" || !payload.sub.trim()) {
    throw new Error("OpenID ID token omitted valid sub claim");
  }
  return payload.sub;
}

export async function revokeOAuthToken(token, fetchImpl = globalThis.fetch) {
  if (!token || typeof fetchImpl !== "function") {
    return false;
  }
  const body = new URLSearchParams({ token: String(token) });
  const res = await fetchImpl(GOOGLE_REVOKE_ENDPOINT, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: body.toString(),
  });
  return res.ok;
}

export async function runLaunchWebAuthFlow({ api, clientId, fetchImpl = globalThis.fetch }) {
  const redirectUri = validateExtensionRedirectUri(api.identity.getRedirectURL("oauth2"));
  const pkce = await generatePkcePair();
  const authUrl = buildWebExtensionAuthUrl({
    clientId,
    redirectUri,
    codeChallenge: pkce.codeChallenge,
    state: pkce.state,
  });

  const redirectedUrl = await api.identity.launchWebAuthFlow({
    url: authUrl,
    interactive: true,
  });
  const { code } = parseOAuthCallback(redirectedUrl, pkce.state);
  const tokens = await exchangeCodeForTokens({
    clientId,
    redirectUri,
    code,
    codeVerifier: pkce.codeVerifier,
    fetchImpl,
  });
  const accountSub = tokens.id_token
    ? extractSubjectFromIdToken(tokens.id_token)
    : "extension-sub-session";
  return {
    accessToken: tokens.access_token,
    accountSub,
    redirectUri,
  };
}
