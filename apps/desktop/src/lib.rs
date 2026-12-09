pub mod driver;
pub mod ipc;
pub mod oauth_loopback;
pub mod platform;

use thiserror::Error;

/// Unified error type for the desktop host trigger daemon, IPC server, and loopback OAuth flow.
#[derive(Debug, Error)]
pub enum DesktopError {
    #[error("FFI core error: {0}")]
    Ffi(#[from] text_expander_ffi::FfiError),
    #[error("Sync error: {0}")]
    Sync(#[from] text_expander_sync::SyncError),
    #[error("JSON serialization error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("OAuth error: {0}")]
    OAuth(String),
    #[error("Input driver error: {0}")]
    Driver(String),
    #[error("IPC error: {0}")]
    Ipc(String),
}

#[cfg(test)]
mod tests {
    use std::io::{Cursor, Read, Write};
    use std::time::Duration;

    use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
    use text_expander_engine::PlatformKind;
    use text_expander_ffi::{FfiCaseMode, FfiSnippet, FfiTriggerBoundary, TextExpanderCore};
    use text_expander_sync::{build_token_exchange_form, DRIVE_APPDATA_SCOPE, OPENID_SCOPE};

    use crate::driver::{
        DesktopTriggerHost, HostEventOutcome, InputEvent, MockSecureProbe, SimulatedDesktopSink,
        SYNTHETIC_EVENT_TAG,
    };
    use crate::ipc::{DesktopIpcEnvelope, DesktopIpcRequest, DesktopIpcServer, IpcSnippet};
    use crate::oauth_loopback::{
        extract_subject_from_id_token, handle_loopback_stream, LoopbackOAuthSession,
    };
    use crate::platform::{
        detect_host_platform, inspect_host_capabilities, is_blocked_security_app,
    };

    struct MockHttpCursor {
        read_cur: Cursor<Vec<u8>>,
        written: Vec<u8>,
    }

    impl MockHttpCursor {
        fn new(request: &str) -> Self {
            Self {
                read_cur: Cursor::new(request.as_bytes().to_vec()),
                written: Vec::new(),
            }
        }
    }

    impl Read for MockHttpCursor {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            self.read_cur.read(buf)
        }
    }

    impl Write for MockHttpCursor {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            self.written.extend_from_slice(buf);
            Ok(buf.len())
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    fn make_ffi_snippet(trigger: &str, replacement: &str) -> FfiSnippet {
        FfiSnippet {
            id: None,
            trigger: trigger.to_string(),
            replacement: replacement.to_string(),
            boundary: FfiTriggerBoundary::WordBoundary,
            case_mode: FfiCaseMode::Exact,
            folder: "Desktop".to_string(),
            tags: vec![],
            app_exclusions: vec![],
            platform_exclusions: vec![],
            enabled: true,
            deleted: false,
        }
    }

    #[test]
    fn platform_detection_and_security_blocklist() {
        let host = detect_host_platform();
        assert_ne!(host, PlatformKind::Unknown);

        let caps = inspect_host_capabilities();
        assert!(!caps.arch.is_empty());
        assert!(!caps.input_driver_strategy.is_empty());
        assert!(!caps.clipboard_concealment_marker.is_empty());
        assert!(!caps.keychain_backend.is_empty());

        assert!(is_blocked_security_app("1password", PlatformKind::MacOs));
        assert!(is_blocked_security_app("Bitwarden", PlatformKind::Windows));
        assert!(is_blocked_security_app(
            "com.apple.keychainaccess",
            PlatformKind::MacOs
        ));
        assert!(is_blocked_security_app(
            "org.gnome.seahorse",
            PlatformKind::Linux
        ));
        assert!(!is_blocked_security_app(
            "com.apple.Notes",
            PlatformKind::MacOs
        ));
    }

    #[test]
    fn desktop_host_anti_loop_secure_fields_long_clipboard_cursor_and_undo() {
        let core = TextExpanderCore::open_in_memory("desk-host-1".to_string()).unwrap();
        core.upsert_snippet(make_ffi_snippet(";short", "Hi {{clipboard}}"), 100)
            .unwrap();
        core.upsert_snippet(
            make_ffi_snippet(
                ";long",
                "Line one is definitely long enough for paste\nLine two $| end",
            ),
            101,
        )
        .unwrap();

        let sink = SimulatedDesktopSink::with_clipboard("ORIGINAL", false);
        let probe = MockSecureProbe::new(false, false, Some("notes.app".to_string()));
        let mut host = DesktopTriggerHost::new(core, PlatformKind::MacOs, sink, probe.clone())
            .expect("create desktop trigger host");

        // Self-injected synthetic events must be dropped immediately to avoid loops.
        assert_eq!(
            host.handle_event(InputEvent::KeyChar {
                ch: ';',
                now_ms: 110,
                synthetic_tag: Some(SYNTHETIC_EVENT_TAG),
            })
            .unwrap(),
            HostEventOutcome::IgnoredSynthetic
        );

        // Short snippet uses keystrokes and interpolates non-concealed clipboard.
        for (idx, ch) in ";short ".chars().enumerate() {
            host.sink_mut().push_user_char(ch);
            let outcome = host
                .handle_event(InputEvent::KeyChar {
                    ch,
                    now_ms: 200 + idx as u64,
                    synthetic_tag: None,
                })
                .unwrap();
            if ch == ' ' {
                assert_eq!(
                    outcome,
                    HostEventOutcome::Expanded {
                        trigger: ";short".to_string(),
                        used_clipboard: false,
                        cursor_back_graphemes: 0,
                    }
                );
            }
        }
        assert_eq!(host.sink().typed_buffer, "Hi ORIGINAL ");

        // Immediate Backspace restores the typed trigger and trailing space.
        host.sink_mut().simulate_backspace();
        let undo_outcome = host
            .handle_event(InputEvent::Backspace {
                synthetic_tag: None,
            })
            .unwrap();
        assert_eq!(
            undo_outcome,
            HostEventOutcome::Undone {
                restore_text: ";short ".to_string(),
            }
        );
        assert_eq!(host.sink().typed_buffer, ";short ");
        host.handle_event(InputEvent::EscapePressed).unwrap();
        host.sink_mut().typed_buffer.clear();
        host.sink_mut().caret_grapheme = 0;

        // Concealed password-manager clipboards must not leak into {{clipboard}}.
        host.sink_mut().clipboard = Some("TOP_SECRET_PW".to_string());
        host.sink_mut().clipboard_concealed = true;
        for (idx, ch) in ";short ".chars().enumerate() {
            host.sink_mut().push_user_char(ch);
            host.handle_event(InputEvent::KeyChar {
                ch,
                now_ms: 300 + idx as u64,
                synthetic_tag: None,
            })
            .unwrap();
        }
        assert_eq!(host.sink().typed_buffer, "Hi  ");

        // Long/multi-line snippets use concealed clipboard paste + restore original clipboard
        // and position caret back past `$|`.
        host.sink_mut().typed_buffer.clear();
        host.sink_mut().caret_grapheme = 0;
        host.sink_mut().clipboard = Some("KEEP_ME".to_string());
        host.sink_mut().clipboard_concealed = false;
        for (idx, ch) in ";long ".chars().enumerate() {
            host.sink_mut().push_user_char(ch);
            let outcome = host
                .handle_event(InputEvent::KeyChar {
                    ch,
                    now_ms: 400 + idx as u64,
                    synthetic_tag: None,
                })
                .unwrap();
            if ch == ' ' {
                assert_eq!(
                    outcome,
                    HostEventOutcome::Expanded {
                        trigger: ";long".to_string(),
                        used_clipboard: true,
                        cursor_back_graphemes: 5,
                    }
                );
            }
        }
        assert_eq!(
            host.sink().typed_buffer,
            "Line one is definitely long enough for paste\nLine two  end "
        );
        assert_eq!(host.sink().restored_clipboards, vec!["KEEP_ME".to_string()]);
        assert_eq!(host.sink().clipboard.as_deref(), Some("KEEP_ME"));
        let expected_caret = "Line one is definitely long enough for paste\nLine two ".len();
        assert_eq!(host.sink().caret_grapheme, expected_caret);

        // Secure field, screen lock, and blocked security app suppress all matching.
        host.sink_mut().typed_buffer.clear();
        host.sink_mut().caret_grapheme = 0;
        probe.set_secure_field(true);
        assert_eq!(
            host.handle_event(InputEvent::KeyChar {
                ch: ';',
                now_ms: 500,
                synthetic_tag: None,
            })
            .unwrap(),
            HostEventOutcome::Suppressed
        );

        probe.set_secure_field(false);
        probe.set_screen_locked(true);
        assert_eq!(
            host.handle_event(InputEvent::KeyChar {
                ch: ';',
                now_ms: 510,
                synthetic_tag: None,
            })
            .unwrap(),
            HostEventOutcome::Suppressed
        );

        probe.set_screen_locked(false);
        probe.set_active_app(Some("1password".to_string()));
        host.handle_event(InputEvent::FocusChanged {
            app_id: Some("1password".to_string()),
        })
        .unwrap();
        assert_eq!(
            host.handle_event(InputEvent::KeyChar {
                ch: ';',
                now_ms: 520,
                synthetic_tag: None,
            })
            .unwrap(),
            HostEventOutcome::Suppressed
        );
    }

    #[test]
    fn loopback_oauth_session_pkce_scopes_and_csrf_validation() {
        let session = LoopbackOAuthSession::start("desk-client.apps.googleusercontent.com")
            .expect("bind loopback listener");
        let auth_url = session.auth_url().to_string();
        assert!(auth_url.starts_with("https://accounts.google.com/o/oauth2/v2/auth?"));
        assert!(auth_url.contains("code_challenge_method=S256"));
        assert!(auth_url.contains("openid"));
        assert!(auth_url.contains("drive.appdata"));
        assert!(!auth_url.contains("drive.readonly"));
        assert!(session.redirect_uri().starts_with("http://127.0.0.1:"));

        // Test CSRF rejection cleanly on in-memory HTTP stream.
        let mut bad_stream = MockHttpCursor::new(
            "GET /callback?code=c1&state=wrong-state HTTP/1.1\r\nHost: localhost\r\n\r\n",
        );
        let err = handle_loopback_stream(
            &mut bad_stream,
            session.state(),
            "verifier123",
            session.redirect_uri(),
        )
        .unwrap_err();
        assert!(err.to_string().contains("CSRF"));
        let bad_resp = String::from_utf8_lossy(&bad_stream.written);
        assert!(bad_resp.starts_with("HTTP/1.1 400 Bad Request"));

        // Test user-declined OAuth cancellation response cleanly.
        let mut declined_stream = MockHttpCursor::new(
            "GET /callback?error=access_denied HTTP/1.1\r\nHost: localhost\r\n\r\n",
        );
        let declined_err = handle_loopback_stream(
            &mut declined_stream,
            session.state(),
            "verifier123",
            session.redirect_uri(),
        )
        .unwrap_err();
        assert!(declined_err.to_string().contains("access_denied"));
        let declined_resp = String::from_utf8_lossy(&declined_stream.written);
        assert!(declined_resp.starts_with("HTTP/1.1 400 Bad Request"));

        // Test valid callback HTTP stream extraction without network sockets.
        let req = format!(
            "GET /callback?code=authcode999&state={} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
            session.state()
        );
        let mut ok_stream = MockHttpCursor::new(&req);
        let callback_res = handle_loopback_stream(
            &mut ok_stream,
            session.state(),
            "verifier123",
            session.redirect_uri(),
        )
        .expect("extract loopback OAuth callback");
        let http_reply = String::from_utf8_lossy(&ok_stream.written);
        assert!(http_reply.starts_with("HTTP/1.1 200 OK"));
        assert!(!http_reply.contains("authcode999"));
        assert_eq!(callback_res.code, "authcode999");

        // Exercise real non-blocking accept timeout path hermetically.
        let timeout_err = session
            .wait_for_callback(Duration::from_millis(25))
            .unwrap_err();
        assert!(timeout_err.to_string().contains("timed out"));

        // Verify token exchange form uses PKCE verifier and omits client_secret.
        let form = build_token_exchange_form(
            "desk-client",
            &callback_res.code,
            &callback_res.redirect_uri,
            &callback_res.code_verifier,
        );
        assert!(form
            .iter()
            .any(|(k, v)| *k == "code_verifier" && !v.is_empty()));
        assert!(!form.iter().any(|(k, _)| *k == "client_secret"));
        assert!(OPENID_SCOPE == "openid" && DRIVE_APPDATA_SCOPE.ends_with("drive.appdata"));

        // Verify local JWT `sub` extraction.
        let payload_b64 = URL_SAFE_NO_PAD.encode(br#"{"sub":"desk-subject-42"}"#);
        let sub = extract_subject_from_id_token(&format!("hdr.{payload_b64}.sig")).unwrap();
        assert_eq!(sub, "desk-subject-42");
    }

    #[test]
    fn authenticated_local_ipc_enforces_bearer_token_and_dispatches_vault_ops() {
        let core = TextExpanderCore::open_in_memory("ipc-desk-1".to_string()).unwrap();
        let server = DesktopIpcServer::new(core);

        let unauth = serde_json::to_string(&DesktopIpcEnvelope {
            auth_token: "forged-token".to_string(),
            request: DesktopIpcRequest::Ping,
        })
        .unwrap();
        let unauth_reply: serde_json::Value =
            serde_json::from_str(&server.handle_json(&unauth)).unwrap();
        assert_eq!(unauth_reply["status"], "unauthorized");

        let send = |request: DesktopIpcRequest| -> serde_json::Value {
            let raw = serde_json::to_string(&DesktopIpcEnvelope {
                auth_token: server.auth_token().to_string(),
                request,
            })
            .unwrap();
            serde_json::from_str(&server.handle_json(&raw)).unwrap()
        };

        assert_eq!(send(DesktopIpcRequest::Ping)["data"]["pong"], true);

        let upsert = send(DesktopIpcRequest::UpsertSnippet {
            snippet: IpcSnippet {
                id: None,
                trigger: ";desk".to_string(),
                replacement: "Desktop OK {{date}}".to_string(),
                boundary: "WordBoundary".to_string(),
                case_mode: "Exact".to_string(),
                folder: "Work".to_string(),
                tags: vec!["desktop".to_string()],
                app_exclusions: vec![],
                platform_exclusions: vec![],
                enabled: true,
                deleted: false,
            },
            now_ms: 500,
        });
        assert_eq!(upsert["status"], "ok");
        let snippet_id = upsert["data"]["id"].as_str().unwrap().to_string();

        let expanded = send(DesktopIpcRequest::ExpandByTrigger {
            trigger: ";desk".to_string(),
            date_str: "2026-12-04".to_string(),
            time_str: "12:00".to_string(),
            clipboard_text: None,
        });
        assert_eq!(expanded["data"]["text"], "Desktop OK 2026-12-04");

        let compact = send(DesktopIpcRequest::ExportCompactIndex {
            platform: "MacOs".to_string(),
        });
        assert!(compact["data"]["byte_len"].as_u64().unwrap() > 0);

        let status = send(DesktopIpcRequest::GetStatus);
        assert_eq!(status["data"]["active_snippet_count"], 1);

        let del = send(DesktopIpcRequest::DeleteSnippet {
            snippet_id,
            now_ms: 600,
        });
        assert_eq!(del["data"]["deleted"], true);

        let list_active = send(DesktopIpcRequest::ListSnippets {
            include_deleted: false,
        });
        assert_eq!(list_active["data"].as_array().unwrap().len(), 0);

        let wipe = send(DesktopIpcRequest::WipeLocalVault);
        assert_eq!(wipe["data"]["wiped"], true);
        let left_over = send(DesktopIpcRequest::ListSnippets {
            include_deleted: true,
        });
        assert_eq!(left_over["data"], serde_json::json!([]));
    }

    #[test]
    fn sign_in_survives_other_connections_to_the_callback_port() {
        use std::net::TcpStream;

        let session = LoopbackOAuthSession::start("client").unwrap();
        let address = session
            .redirect_uri()
            .trim_start_matches("http://")
            .trim_end_matches("/callback")
            .to_string();
        let state = session.state().to_string();
        let browser = std::thread::spawn(move || {
            // Browsers open connections ahead of time and ask for an icon, and other programs can use the port too.
            drop(TcpStream::connect(&address).unwrap());
            for request in [
                "GET /favicon.ico",
                "GET /callback?error=x",
                "GET /callback?code=x&state=y",
            ] {
                let mut stream = TcpStream::connect(&address).unwrap();
                write!(stream, "{request} HTTP/1.1\r\nHost: {address}\r\n\r\n").unwrap();
                let _ = stream.read_to_end(&mut Vec::new());
            }
            let mut stream = TcpStream::connect(&address).unwrap();
            write!(stream, "GET /callback?code=the-code&").unwrap();
            std::thread::sleep(Duration::from_millis(50));
            write!(stream, "state={state} HTTP/1.1\r\nHost: {address}\r\n\r\n").unwrap();
            let mut reply = String::new();
            stream.read_to_string(&mut reply).unwrap();
            reply
        });

        let result = session.wait_for_callback(Duration::from_secs(5)).unwrap();
        assert_eq!(result.code, "the-code");
        assert!(browser.join().unwrap().starts_with("HTTP/1.1 200 OK"));
    }
}
