use std::process::ExitCode;

use text_expander_desktop::driver::{
    DesktopTriggerHost, HostEventOutcome, InputEvent, MockSecureProbe, SimulatedDesktopSink,
};
use text_expander_desktop::ipc::{
    DesktopIpcEnvelope, DesktopIpcRequest, DesktopIpcServer, IpcSnippet,
};
use text_expander_desktop::platform::{detect_host_platform, inspect_host_capabilities};
use text_expander_ffi::TextExpanderCore;

fn run_ipc_and_host_selftest() -> Result<serde_json::Value, String> {
    let core =
        TextExpanderCore::open_in_memory("cli-selftest".to_string()).map_err(|e| e.to_string())?;
    let ipc = DesktopIpcServer::new(core.clone());

    let upsert = serde_json::to_string(&DesktopIpcEnvelope {
        auth_token: ipc.auth_token().to_string(),
        request: DesktopIpcRequest::UpsertSnippet {
            snippet: IpcSnippet {
                id: None,
                trigger: ";ping".to_string(),
                replacement: "Ready {{date}}".to_string(),
                boundary: "WordBoundary".to_string(),
                case_mode: "Exact".to_string(),
                folder: "Selftest".to_string(),
                tags: vec![],
                app_exclusions: vec![],
                platform_exclusions: vec![],
                enabled: true,
                deleted: false,
            },
            now_ms: 100,
        },
    })
    .map_err(|e| e.to_string())?;
    let upsert_reply: serde_json::Value =
        serde_json::from_str(&ipc.handle_json(&upsert)).map_err(|e| e.to_string())?;
    if upsert_reply["status"] != "ok" {
        return Err(format!("IPC upsert failed: {upsert_reply}"));
    }

    let platform = detect_host_platform();
    let sink = SimulatedDesktopSink::default();
    let probe = MockSecureProbe::new(false, false, None);
    let mut host =
        DesktopTriggerHost::new(core, platform, sink, probe).map_err(|e| e.to_string())?;

    let mut matched = false;
    for (idx, ch) in ";ping ".chars().enumerate() {
        host.sink_mut().push_user_char(ch);
        let outcome = host
            .handle_event(InputEvent::KeyChar {
                ch,
                now_ms: 200 + idx as u64,
                synthetic_tag: None,
            })
            .map_err(|e| e.to_string())?;
        if matches!(outcome, HostEventOutcome::Expanded { .. }) {
            matched = true;
        }
    }

    if !matched {
        return Err("Trigger expansion did not fire during host selftest".to_string());
    }

    Ok(serde_json::json!({
        "selftest": "passed",
        "expanded_output": host.sink().typed_buffer,
        "capabilities": inspect_host_capabilities(),
    }))
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() || args.iter().any(|a| a == "--status") {
        let caps = inspect_host_capabilities();
        match serde_json::to_string_pretty(&caps) {
            Ok(json) => {
                println!("{json}");
                ExitCode::SUCCESS
            }
            Err(err) => {
                eprintln!("Error formatting status: {err}");
                ExitCode::FAILURE
            }
        }
    } else if args.iter().any(|a| a == "--ipc-selftest") {
        match run_ipc_and_host_selftest() {
            Ok(summary) => {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&summary).unwrap_or_default()
                );
                ExitCode::SUCCESS
            }
            Err(err) => {
                eprintln!("Selftest failed: {err}");
                ExitCode::FAILURE
            }
        }
    } else if args.iter().any(|a| a == "--help" || a == "-h") {
        println!(
            "text-expander-desktop [--status | --ipc-selftest | --help]\n\
             Zero-mutation desktop host diagnostics, authenticated IPC, and trigger service core."
        );
        ExitCode::SUCCESS
    } else {
        eprintln!("Unknown arguments: {:?}. Use --help for usage.", args);
        ExitCode::from(2)
    }
}
