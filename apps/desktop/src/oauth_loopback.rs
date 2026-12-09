use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::time::{Duration, Instant};

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use rand::RngCore;
use serde::Deserialize;
use text_expander_sync::oauth_pkce::GOOGLE_TOKEN_ENDPOINT;
use text_expander_sync::{
    bind_loopback_listener, build_google_auth_url, build_token_exchange_form, parse_callback_query,
    PkceChallenge,
};

use crate::DesktopError;

const MAX_HTTP_REQUEST_BYTES: usize = 8192;

/// How long one connection may take to send its request before the next one gets its turn.
const CONNECTION_TIMEOUT: Duration = Duration::from_secs(2);

/// Completed RFC 8252 authorization callback payload ready for public-client PKCE token exchange.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LoopbackAuthorizationResult {
    pub code: String,
    pub code_verifier: String,
    pub redirect_uri: String,
}

/// Active RFC 8252 `127.0.0.1:<port>` OAuth session for desktop system-browser sign-in.
pub struct LoopbackOAuthSession {
    listener: TcpListener,
    pkce: PkceChallenge,
    state: String,
    redirect_uri: String,
    auth_url: String,
}

impl LoopbackOAuthSession {
    /// Binds an ephemeral `127.0.0.1:<port>` listener and builds a Google OAuth URL strictly
    /// scoped to Non-Sensitive `openid` and `drive.appdata`.
    pub fn start(client_id: &str) -> Result<Self, DesktopError> {
        let trimmed = client_id.trim();
        if trimmed.is_empty() {
            return Err(DesktopError::OAuth(
                "Google OAuth Client ID must not be empty".to_string(),
            ));
        }

        let (listener, redirect_uri) = bind_loopback_listener()?;
        let pkce = PkceChallenge::generate();
        let mut state_bytes = [0u8; 24];
        rand::rngs::OsRng.fill_bytes(&mut state_bytes);
        let state = URL_SAFE_NO_PAD.encode(state_bytes);
        let auth_url = build_google_auth_url(trimmed, &redirect_uri, &pkce, &state);

        Ok(Self {
            listener,
            pkce,
            state,
            redirect_uri,
            auth_url,
        })
    }

    pub fn redirect_uri(&self) -> &str {
        &self.redirect_uri
    }

    pub fn auth_url(&self) -> &str {
        &self.auth_url
    }

    pub fn state(&self) -> &str {
        &self.state
    }

    /// Waits up to `timeout` for the callback of this sign-in. Browsers also open spare connections or ask for an
    /// icon, and any other program can use the port, so requests without the right `state` do not end the sign-in.
    pub fn wait_for_callback(
        self,
        timeout: Duration,
    ) -> Result<LoopbackAuthorizationResult, DesktopError> {
        let deadline = Instant::now() + timeout;
        loop {
            let mut stream = accept_until(&self.listener, deadline)?;
            let _ = stream.set_read_timeout(Some(CONNECTION_TIMEOUT));
            let _ = stream.set_write_timeout(Some(CONNECTION_TIMEOUT));
            let Ok(target) = read_request_target(&mut stream) else {
                continue;
            };
            let result = answer_callback(
                &mut stream,
                &target,
                &self.state,
                &self.pkce.verifier,
                &self.redirect_uri,
            );
            if parse_callback_query(&target).state.as_deref() == Some(self.state.as_str()) {
                return result;
            }
        }
    }
}

fn accept_until(listener: &TcpListener, deadline: Instant) -> Result<TcpStream, DesktopError> {
    listener.set_nonblocking(true)?;
    loop {
        match listener.accept() {
            Ok((stream, _)) => {
                let _ = stream.set_nonblocking(false);
                return Ok(stream);
            }
            Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                if Instant::now() >= deadline {
                    return Err(DesktopError::OAuth(
                        "timed out waiting for localhost OAuth callback".to_string(),
                    ));
                }
                std::thread::sleep(Duration::from_millis(10));
            }
            Err(err) => return Err(DesktopError::Io(err)),
        }
    }
}

/// Processes a single HTTP request stream on a loopback listener, verifying CSRF state
/// and writing a minimal static HTML response without echoing raw OAuth codes.
pub fn handle_loopback_stream<S: Read + Write>(
    stream: &mut S,
    expected_state: &str,
    code_verifier: &str,
    redirect_uri: &str,
) -> Result<LoopbackAuthorizationResult, DesktopError> {
    let target = read_request_target(stream)?;
    answer_callback(stream, &target, expected_state, code_verifier, redirect_uri)
}

/// Reads the first line of an HTTP request, which can arrive in pieces, and returns the address it asks for.
fn read_request_target<S: Read>(stream: &mut S) -> Result<String, DesktopError> {
    let mut request = Vec::new();
    let mut buf = [0u8; 1024];
    while !request.contains(&b'\n') && request.len() < MAX_HTTP_REQUEST_BYTES {
        let read_bytes = stream.read(&mut buf)?;
        if read_bytes == 0 {
            break;
        }
        request.extend_from_slice(&buf[..read_bytes]);
    }
    if request.is_empty() {
        return Err(DesktopError::OAuth(
            "empty HTTP callback received on loopback port".to_string(),
        ));
    }

    let request_text = String::from_utf8_lossy(&request);
    let request_line = request_text.lines().next().unwrap_or("");
    let target = request_line.split_whitespace().nth(1).unwrap_or("");
    Ok(target.to_string())
}

fn answer_callback<S: Write>(
    stream: &mut S,
    target: &str,
    expected_state: &str,
    code_verifier: &str,
    redirect_uri: &str,
) -> Result<LoopbackAuthorizationResult, DesktopError> {
    let parsed = parse_callback_query(target);

    if let Some(err) = parsed.error {
        let _ = write_http_response(
            stream,
            "400 Bad Request",
            "Sign-in was canceled or declined. You can close this browser tab.",
        );
        return Err(DesktopError::OAuth(format!("OAuth callback error: {err}")));
    }

    if parsed.state.as_deref() != Some(expected_state) {
        let _ = write_http_response(
            stream,
            "400 Bad Request",
            "Invalid OAuth state parameter. You can close this browser tab.",
        );
        return Err(DesktopError::OAuth("OAuth CSRF state mismatch".to_string()));
    }

    let Some(code) = parsed.code.filter(|c| !c.is_empty()) else {
        let _ = write_http_response(
            stream,
            "400 Bad Request",
            "Authorization code missing. You can close this browser tab.",
        );
        return Err(DesktopError::OAuth(
            "missing authorization code in loopback callback".to_string(),
        ));
    };

    write_http_response(
        stream,
        "200 OK",
        "Sign-in complete. Return to SnipVane Desktop — you may close this tab.",
    )?;

    Ok(LoopbackAuthorizationResult {
        code,
        code_verifier: code_verifier.to_string(),
        redirect_uri: redirect_uri.to_string(),
    })
}

fn write_http_response<W: Write>(
    writer: &mut W,
    status: &str,
    message: &str,
) -> Result<(), DesktopError> {
    let body = format!(
        "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>SnipVane OAuth</title><body style=\"font-family:sans-serif;padding:2rem\"><h1>SnipVane</h1><p>{message}</p></body></html>"
    );
    let response = format!(
        "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    writer.write_all(response.as_bytes())?;
    writer.flush()?;
    Ok(())
}

/// Parses the pseudonymous OpenID `sub` claim from an OAuth ID token JWT without external calls.
pub fn extract_subject_from_id_token(id_token: &str) -> Result<String, DesktopError> {
    let mut parts = id_token.split('.');
    let _header = parts.next();
    let Some(payload_b64) = parts.next() else {
        return Err(DesktopError::OAuth("malformed OpenID ID token".to_string()));
    };
    if parts.next().is_none() || payload_b64.is_empty() {
        return Err(DesktopError::OAuth("malformed OpenID ID token".to_string()));
    }

    let payload_bytes = URL_SAFE_NO_PAD
        .decode(payload_b64)
        .map_err(|e| DesktopError::OAuth(format!("invalid JWT base64url payload: {e}")))?;

    #[derive(Deserialize)]
    struct IdClaims {
        sub: Option<String>,
    }

    let claims: IdClaims = serde_json::from_slice(&payload_bytes)?;
    let Some(sub) = claims.sub.filter(|s| !s.trim().is_empty()) else {
        return Err(DesktopError::OAuth(
            "OpenID ID token did not include a non-empty sub claim".to_string(),
        ));
    };
    Ok(sub)
}

/// OAuth token response returned by `exchange_authorization_code`.
#[derive(Debug, Clone, Deserialize)]
pub struct TokenExchangeResponse {
    pub access_token: String,
    pub refresh_token: Option<String>,
    pub id_token: Option<String>,
    pub expires_in: Option<u64>,
}

/// Exchanges a loopback authorization code via public-client PKCE (zero client secret).
pub fn exchange_authorization_code(
    client_id: &str,
    auth_result: &LoopbackAuthorizationResult,
) -> Result<TokenExchangeResponse, DesktopError> {
    let form_owned = build_token_exchange_form(
        client_id.trim(),
        &auth_result.code,
        &auth_result.redirect_uri,
        &auth_result.code_verifier,
    );
    let form_refs: Vec<(&str, &str)> = form_owned.iter().map(|(k, v)| (*k, v.as_str())).collect();

    let agent = ureq::AgentBuilder::new()
        .timeout(Duration::from_secs(20))
        .build();
    let resp = agent
        .post(GOOGLE_TOKEN_ENDPOINT)
        .send_form(&form_refs)
        .map_err(|e| DesktopError::OAuth(format!("token exchange failed: {e}")))?;
    let parsed: TokenExchangeResponse = resp
        .into_json()
        .map_err(|e| DesktopError::OAuth(format!("invalid token response JSON: {e}")))?;
    Ok(parsed)
}
