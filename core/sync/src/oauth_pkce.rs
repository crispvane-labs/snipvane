use std::net::{SocketAddr, TcpListener};

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use rand::RngCore;
use sha2::{Digest, Sha256};

use crate::protocol::{DRIVE_APPDATA_SCOPE, OPENID_SCOPE};
use crate::SyncError;

/// Google OAuth 2.0 authorization endpoint for RFC 8252 desktop loopback + mobile PKCE flows.
pub const GOOGLE_AUTH_ENDPOINT: &str = "https://accounts.google.com/o/oauth2/v2/auth";

/// Google OAuth 2.0 token exchange endpoint.
pub const GOOGLE_TOKEN_ENDPOINT: &str = "https://oauth2.googleapis.com/token";

/// PKCE verifier and S256 challenge pair.
#[derive(Debug, Clone)]
pub struct PkceChallenge {
    pub verifier: String,
    pub challenge: String,
}

impl PkceChallenge {
    /// Generates a 64-byte CSPRNG verifier and its SHA-256 base64url (unpadded) challenge.
    pub fn generate() -> Self {
        let mut raw = [0u8; 64];
        rand::rngs::OsRng.fill_bytes(&mut raw);
        let verifier = URL_SAFE_NO_PAD.encode(raw);
        let digest = Sha256::digest(verifier.as_bytes());
        let challenge = URL_SAFE_NO_PAD.encode(digest);
        Self {
            verifier,
            challenge,
        }
    }
}

/// Parsed query fields from the loopback OAuth redirect callback.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OAuthCallbackParams {
    pub code: Option<String>,
    pub state: Option<String>,
    pub error: Option<String>,
}

/// Builds the Google OAuth 2.0 authorization URL strictly scoped to `openid` and `drive.appdata`.
pub fn build_google_auth_url(
    client_id: &str,
    redirect_uri: &str,
    pkce: &PkceChallenge,
    state: &str,
) -> String {
    let scopes = format!("{OPENID_SCOPE} {DRIVE_APPDATA_SCOPE}");
    format!(
        "{GOOGLE_AUTH_ENDPOINT}?client_id={}&redirect_uri={}&response_type=code&scope={}&code_challenge={}&code_challenge_method=S256&state={}&access_type=offline&prompt=consent",
        percent_encode(client_id),
        percent_encode(redirect_uri),
        percent_encode(&scopes),
        percent_encode(&pkce.challenge),
        percent_encode(state),
    )
}

/// Builds a Google OAuth 2.0 PKCE URL for GMS-free mobile/spatial/tablet system-browser
/// redirects (HarmonyOS NEXT `ohos.want.action.viewData`, GMS-free Android forks such as
/// GrapheneOS/LineageOS/`/e/OS`, Fire OS, iOS/iPadOS `ASWebAuthenticationSession`, and visionOS).
/// Rejects empty or non-loopback plaintext `http://` redirect URIs.
pub fn build_custom_scheme_auth_url(
    client_id: &str,
    custom_redirect_uri: &str,
    pkce: &PkceChallenge,
    state: &str,
) -> Result<String, SyncError> {
    let trimmed = custom_redirect_uri.trim();
    if trimmed.is_empty() || !trimmed.contains("://") {
        return Err(SyncError::OAuth(
            "custom scheme redirect URI must be non-empty and contain `://`".to_string(),
        ));
    }
    if trimmed.starts_with("http://") && !is_loopback(trimmed) {
        return Err(SyncError::OAuth(
            "insecure non-loopback http:// redirect URI is not permitted".to_string(),
        ));
    }
    Ok(build_google_auth_url(client_id, trimmed, pkce, state))
}

/// Builds a Google OAuth 2.0 PKCE URL for ChromeOS / Googlebook Chrome MV3
/// `chrome.identity.launchWebAuthFlow` extensions (`https://<ext-id>.chromiumapp.org/...`).
pub fn build_chrome_web_auth_flow_url(
    client_id: &str,
    extension_redirect_uri: &str,
    pkce: &PkceChallenge,
    state: &str,
) -> Result<String, SyncError> {
    let trimmed = extension_redirect_uri.trim();
    if !is_subdomain(trimmed, ".chromiumapp.org") {
        return Err(SyncError::OAuth(
            "Chrome extension redirect URI must be https://<id>.chromiumapp.org/...".to_string(),
        ));
    }
    Ok(build_google_auth_url(client_id, trimmed, pkce, state))
}

/// Builds a Google OAuth 2.0 PKCE URL for Cross-Browser WebExtensions (Chrome, Edge, Brave, Arc,
/// Firefox `browser.identity.launchWebAuthFlow`, and Safari desktop extensions).
/// Permits Chromium (`*.chromiumapp.org`), Firefox (`*.extensions.allizom.org`), or custom schemes
/// (for Safari extensions), while rejecting non-loopback `http://` and untrusted HTTPS origins.
pub fn build_web_extension_auth_url(
    client_id: &str,
    extension_redirect_uri: &str,
    pkce: &PkceChallenge,
    state: &str,
) -> Result<String, SyncError> {
    let trimmed = extension_redirect_uri.trim();
    if trimmed.starts_with("https://") {
        if !is_subdomain(trimmed, ".chromiumapp.org")
            && !is_subdomain(trimmed, ".extensions.allizom.org")
        {
            return Err(SyncError::OAuth(
                "WebExtension HTTPS redirect URI must use *.chromiumapp.org or *.extensions.allizom.org"
                    .to_string(),
            ));
        }
        return Ok(build_google_auth_url(client_id, trimmed, pkce, state));
    }

    if trimmed.starts_with("http://") || !trimmed.contains("://") {
        return Err(SyncError::OAuth(
            "WebExtension redirect URI must use trusted extension HTTPS or a custom extension scheme"
                .to_string(),
        ));
    }

    Ok(build_google_auth_url(client_id, trimmed, pkce, state))
}

/// Builds a Google OAuth 2.0 PKCE URL for the static Web Vault PWA (`https://...` in production,
/// or `http://127.0.0.1` / `http://localhost` during local development).
pub fn build_web_pwa_auth_url(
    client_id: &str,
    pwa_redirect_uri: &str,
    pkce: &PkceChallenge,
    state: &str,
) -> Result<String, SyncError> {
    let trimmed = pwa_redirect_uri.trim();
    let is_https = trimmed.starts_with("https://") && trimmed.len() > "https://".len();
    if !is_https && !is_loopback(trimmed) {
        return Err(SyncError::OAuth(
            "Web Vault PWA redirect URI must use https:// (or localhost/127.0.0.1 for local dev)"
                .to_string(),
        ));
    }
    Ok(build_google_auth_url(client_id, trimmed, pkce, state))
}

/// Returns the host of an address. An address with a user name (`user@host`) has none here, because the user name
/// can be made to look like a trusted host.
fn host<'a>(address: &'a str, scheme: &str) -> Option<&'a str> {
    let authority = address
        .strip_prefix(scheme)?
        .split(['/', '\\', '?', '#'])
        .next()?;
    if authority.contains('@') {
        return None;
    }
    authority.split(':').next()
}

fn is_loopback(address: &str) -> bool {
    matches!(host(address, "http://"), Some("127.0.0.1" | "localhost"))
}

fn is_subdomain(address: &str, domain_with_dot: &str) -> bool {
    host(address, "https://")
        .and_then(|host| host.strip_suffix(domain_with_dot))
        .is_some_and(|name| !name.is_empty())
}

/// Constructs form parameters for a public-client OAuth 2.0 PKCE token exchange (no client secret).
pub fn build_token_exchange_form(
    client_id: &str,
    code: &str,
    redirect_uri: &str,
    code_verifier: &str,
) -> Vec<(&'static str, String)> {
    vec![
        ("client_id", client_id.to_string()),
        ("code", code.to_string()),
        ("redirect_uri", redirect_uri.to_string()),
        ("code_verifier", code_verifier.to_string()),
        ("grant_type", "authorization_code".to_string()),
    ]
}

/// Binds an ephemeral RFC 8252 loopback listener on `127.0.0.1:0` and returns `(listener, redirect_uri)`.
pub fn bind_loopback_listener() -> Result<(TcpListener, String), SyncError> {
    let addr: SocketAddr = "127.0.0.1:0"
        .parse()
        .map_err(|e| SyncError::OAuth(format!("invalid loopback address: {e}")))?;
    let listener = TcpListener::bind(addr)
        .map_err(|e| SyncError::OAuth(format!("failed to bind loopback OAuth port: {e}")))?;
    let local_addr = listener
        .local_addr()
        .map_err(|e| SyncError::OAuth(format!("failed to read loopback port: {e}")))?;
    let redirect_uri = format!("http://127.0.0.1:{}/callback", local_addr.port());
    Ok((listener, redirect_uri))
}

/// Parses `code`, `state`, and `error` from an HTTP GET request target such as `/callback?code=...&state=...`.
pub fn parse_callback_query(request_target: &str) -> OAuthCallbackParams {
    let query = request_target
        .split_once('?')
        .map(|(_, q)| q)
        .unwrap_or(request_target);

    let mut parsed = OAuthCallbackParams {
        code: None,
        state: None,
        error: None,
    };

    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            let val = percent_decode(v);
            match k {
                "code" => parsed.code = Some(val),
                "state" => parsed.state = Some(val),
                "error" => parsed.error = Some(val),
                _ => {}
            }
        }
    }

    parsed
}

fn percent_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for byte in input.bytes() {
        let is_unreserved =
            byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~');
        if is_unreserved {
            out.push(byte as char);
        } else {
            use std::fmt::Write as _;
            let _ = write!(&mut out, "%{byte:02X}");
        }
    }
    out
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'+' {
            out.push(b' ');
            i += 1;
        } else if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_hex_str_or_fallback(hex) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
            out.push(bytes[i]);
            i += 1;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

trait HexExt {
    fn from_hex_str_or_fallback(s: &str) -> Result<u8, ()>;
}

impl HexExt for u8 {
    fn from_hex_str_or_fallback(s: &str) -> Result<u8, ()> {
        u8::from_str_radix(s, 16).map_err(|_| ())
    }
}
