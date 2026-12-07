import { common, Want } from '@kit.AbilityKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import {
  ALLOWED_OHOS_SCOPES,
  GOOGLE_AUTH_ENDPOINT,
  GOOGLE_TOKEN_ENDPOINT,
  OHOS_CUSTOM_REDIRECT_URI,
  buildOhosTokenExchangeParams,
  parseOhosOAuthCallback,
  validateOhosRedirectUri,
  validateOhosRequestedScopes,
} from '../common/HarmonySecurityGuard';
import { AssetStoreVault } from './AssetStoreVault';

const KEY_PKCE_VERIFIER = 'txp_ohos_pkce_verifier';
const KEY_CSRF_STATE = 'txp_ohos_csrf_state';
const KEY_OAUTH_CLIENT_ID = 'txp_ohos_client_id';
const KEY_ACCESS_TOKEN = 'txp_ohos_access_token';
const KEY_ACCOUNT_SUB = 'txp_ohos_account_sub';

function toBase64Url(bytes: Uint8Array): string {
  const helper = new util.Base64Helper();
  return helper
    .encodeToStringSync(bytes)
    .replace(/\+/g, '-')
    .replace(new RegExp('/', 'g'), '_')
    .replace(/=+$/, '');
}

export class HarmonyOAuthCoordinator {
  static async generatePkceS256(): Promise<{ verifier: string; challenge: string; state: string }> {
    const rand = cryptoFramework.createRandom();
    const verifierBlob = await rand.generateRandom(48);
    const stateBlob = await rand.generateRandom(24);
    const verifier = toBase64Url(verifierBlob.data);
    const state = toBase64Url(stateBlob.data);

    const md = cryptoFramework.createMd('SHA256');
    const encoder = new util.TextEncoder();
    await md.update({ data: encoder.encodeInto(verifier) });
    const digestBlob = await md.digest();
    const challenge = toBase64Url(digestBlob.data);
    return { verifier, challenge, state };
  }

  /**
   * Launches the system browser via `ohos.want.action.viewData` strictly after the user
   * explicitly confirms the mandatory localized Prominent Disclosure dialog.
   */
  static async startBrowserPkce(
    context: common.UIAbilityContext,
    clientId: string,
    disclosureAccepted: boolean
  ): Promise<void> {
    if (!disclosureAccepted) {
      throw new Error('Prominent Disclosure must be accepted before launching external browser OAuth');
    }
    const cleanClient = clientId.trim();
    if (!cleanClient) {
      throw new Error('Google OAuth Client ID is required');
    }

    const scopes = validateOhosRequestedScopes(ALLOWED_OHOS_SCOPES);
    const redirectUri = validateOhosRedirectUri(OHOS_CUSTOM_REDIRECT_URI);
    const pkce = await HarmonyOAuthCoordinator.generatePkceS256();

    await AssetStoreVault.putSecret(KEY_PKCE_VERIFIER, pkce.verifier);
    await AssetStoreVault.putSecret(KEY_CSRF_STATE, pkce.state);
    await AssetStoreVault.putSecret(KEY_OAUTH_CLIENT_ID, cleanClient);

    const authUrl =
      `${GOOGLE_AUTH_ENDPOINT}?client_id=${encodeURIComponent(cleanClient)}` +
      `&redirect_uri=${encodeURIComponent(redirectUri)}` +
      `&response_type=code` +
      `&scope=${encodeURIComponent(scopes.join(' '))}` +
      `&code_challenge=${encodeURIComponent(pkce.challenge)}` +
      `&code_challenge_method=S256` +
      `&state=${encodeURIComponent(pkce.state)}` +
      `&prompt=select_account`;

    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri: authUrl,
    };
    await context.startAbility(want);
  }

  static async handleRedirectUri(callbackUri: string): Promise<boolean> {
    const expectedState = (await AssetStoreVault.getSecret(KEY_CSRF_STATE)) ?? '';
    const verifier = (await AssetStoreVault.getSecret(KEY_PKCE_VERIFIER)) ?? '';
    const clientId = (await AssetStoreVault.getSecret(KEY_OAUTH_CLIENT_ID)) ?? '';

    const code = parseOhosOAuthCallback(callbackUri, expectedState);
    const params = buildOhosTokenExchangeParams(clientId, code, verifier);
    const formBody = Object.entries(params)
      .map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`)
      .join('&');

    const req = http.createHttp();
    try {
      const response = await req.request(GOOGLE_TOKEN_ENDPOINT, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/x-www-form-urlencoded' },
        extraData: formBody,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`PKCE token exchange failed (${response.responseCode})`);
      }
      const parsed = JSON.parse(String(response.result)) as {
        access_token?: string;
        id_token?: string;
      };
      if (parsed.access_token) {
        await AssetStoreVault.putSecret(KEY_ACCESS_TOKEN, parsed.access_token);
      }
      if (parsed.id_token) {
        await AssetStoreVault.putSecret(KEY_ACCOUNT_SUB, parsed.id_token);
      }
      return Boolean(parsed.access_token);
    } finally {
      req.destroy();
    }
  }

  static async wipeAllAuthAndCloudSecrets(): Promise<void> {
    await AssetStoreVault.wipeAll();
  }
}
