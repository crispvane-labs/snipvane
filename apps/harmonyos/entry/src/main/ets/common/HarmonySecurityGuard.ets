export const OPENID_SCOPE = 'openid';
export const DRIVE_APPDATA_SCOPE = 'https://www.googleapis.com/auth/drive.appdata';
export const ALLOWED_OHOS_SCOPES = [OPENID_SCOPE, DRIVE_APPDATA_SCOPE];
export const OHOS_CUSTOM_REDIRECT_URI = 'com.crispvane.snipvane://oauth2/callback';
export const GOOGLE_AUTH_ENDPOINT = 'https://accounts.google.com/o/oauth2/v2/auth';
export const GOOGLE_TOKEN_ENDPOINT = 'https://oauth2.googleapis.com/token';

export function validateOhosRequestedScopes(scopes: string[]): string[] {
  if (!scopes || scopes.length === 0) {
    throw new Error('OAuth scopes must not be empty');
  }
  const unique: string[] = [];
  for (const s of scopes) {
    if (!ALLOWED_OHOS_SCOPES.includes(s)) {
      throw new Error(`Disallowed OAuth scope requested: ${s}`);
    }
    if (!unique.includes(s)) {
      unique.push(s);
    }
  }
  if (!unique.includes(OPENID_SCOPE) || !unique.includes(DRIVE_APPDATA_SCOPE)) {
    throw new Error('Both openid and drive.appdata scopes are required');
  }
  return unique;
}

export function validateOhosRedirectUri(uri: string): string {
  const trimmed = uri.trim();
  if (!trimmed.startsWith('com.crispvane.snipvane://')) {
    throw new Error('HarmonyOS redirect URI must use com.crispvane.snipvane://');
  }
  return trimmed;
}

export function buildOhosTokenExchangeParams(
  clientId: string,
  code: string,
  codeVerifier: string,
  redirectUri: string = OHOS_CUSTOM_REDIRECT_URI
): Record<string, string> {
  if (!clientId.trim() || !code || !codeVerifier) {
    throw new Error('clientId, code, and codeVerifier are required');
  }
  return {
    client_id: clientId.trim(),
    code,
    redirect_uri: validateOhosRedirectUri(redirectUri),
    code_verifier: codeVerifier,
    grant_type: 'authorization_code',
  };
}

export function parseOhosOAuthCallback(uri: string, expectedState: string): string {
  const qIndex = uri.indexOf('?');
  const query = qIndex >= 0 ? uri.slice(qIndex + 1) : uri;
  const pairs = query.split('&');
  let code = '';
  let state = '';
  let error = '';

  for (const pair of pairs) {
    const eq = pair.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    const k = decodeURIComponent(pair.slice(0, eq));
    const v = decodeURIComponent(pair.slice(eq + 1));
    if (k === 'code') {
      code = v;
    } else if (k === 'state') {
      state = v;
    } else if (k === 'error') {
      error = v;
    }
  }

  if (error) {
    throw new Error(`OAuth callback error: ${error}`);
  }
  if (!expectedState || state !== expectedState) {
    throw new Error('OAuth CSRF state mismatch');
  }
  if (!code) {
    throw new Error('Missing authorization code');
  }
  return code;
}
