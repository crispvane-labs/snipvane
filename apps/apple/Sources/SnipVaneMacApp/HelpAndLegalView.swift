#if os(macOS)
import AppKit
import SwiftUI
import TextExpanderAppleCore
import TextExpanderAppleUI

public enum HelpLegalTab: String, CaseIterable, Identifiable {
    case help = "Help & Macros"
    case privacy = "Privacy & Security"
    case legal = "Legal & Licenses"
    case about = "About"

    public var id: String { rawValue }
}

/// User-facing Help, Macro Cheat Sheet, Privacy Notice, ACL-Compliant Disclaimers,
/// Open-Source Licenses, Trademark Notice, and Zero-PII Diagnostics window.
public struct HelpAndLegalView: View {
    @ObservedObject var model: AppleVaultViewModel
    @ObservedObject var expander: GlobalMacExpander
    @Binding var selectedTab: HelpLegalTab
    let onDismiss: () -> Void

    @State private var copiedNotice: String = ""

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("SnipVane — Help, Privacy & Legal")
                    .font(.title3.bold())
                Spacer()
                Button("Done") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            TabView(selection: $selectedTab) {
                helpTab
                    .tabItem { Label("Help & Macros", systemImage: "questionmark.circle") }
                    .tag(HelpLegalTab.help)

                privacyTab
                    .tabItem { Label("Privacy & Security", systemImage: "hand.raised.fill") }
                    .tag(HelpLegalTab.privacy)

                legalTab
                    .tabItem { Label("Legal & Licenses", systemImage: "doc.text.fill") }
                    .tag(HelpLegalTab.legal)

                aboutTab
                    .tabItem { Label("About", systemImage: "info.circle") }
                    .tag(HelpLegalTab.about)
            }
            .padding(16)
        }
        .frame(width: 680, height: 560)
    }

    // MARK: - Tab 1: Help & Macros

    private var helpTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Quick Start") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Create a snippet with a short trigger (for example, ;date) and a replacement phrase.")
                        Text("2. Try it immediately in the Live Test Pad by typing ;date followed by a space.")
#if MAC_APP_STORE
                        Text("3. Click Copy on any snippet in the Vault or Menu Bar icon to expand macros and copy the result to your clipboard.")
                        Text("4. Choose a custom Markdown folder anytime via Change Folder… (persisted securely with macOS Security-Scoped Bookmarks).")
#else
                        Text("3. For typing expansion across all macOS apps, click Enable Global Expansion… and toggle SnipVane on under System Settings → Privacy & Security → Accessibility.")
                        Text("4. Press Backspace immediately after an expansion to undo it and restore your original trigger. If Return or Tab completed the trigger, this only works in apps that let SnipVane check the text before the cursor.")
#endif
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Macros & Cursor Placement") {
                    VStack(alignment: .leading, spacing: 6) {
                        macroRow("{{date}}", "Inserts today's date (YYYY-MM-DD).")
                        macroRow("{{time}}", "Inserts the current local time (HH:mm).")
                        macroRow("{{clipboard}}", "Inserts current plain-text clipboard content.")
                        macroRow("{{snippet:;other}}", "Embeds another snippet by trigger (recursion-guarded).")
                        macroRow("$|", "Places the text cursor at this position after expansion.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Markdown (.md) Snippets Folder") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Each snippet is saved as an individual .md file in your selected folder (default: ~/Documents/SnipVane). Adding or editing any .md file in Finder or another editor automatically updates SnipVane.")
                            .font(.callout)
                        Text("""
                        ---
                        trigger: ;meet
                        boundary: wordBoundary
                        caseMode: exact
                        ---
                        Notes {{date}}:
                        - $|
                        """)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                        Text("Plain .md files without YAML frontmatter also work automatically: the filename becomes the trigger and the file body becomes the replacement.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Keyboard Shortcuts & Troubleshooting") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("• ⌘N — Focus New Snippet trigger field   • ⌘F — Search snippets   • ⌘⇧P — Pause / Resume   • ⌘? — Open Help & Legal")
                            .font(.callout)
                        Text("• Password Protection: SnipVane automatically pauses and clears its volatile buffer whenever macOS Secure Input is active (password fields, Keychain, terminal sudo).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("• After Updating SnipVane: If system-wide expansion stops after replacing SnipVane.app, toggle SnipVane off and back on in System Settings → Privacy & Security → Accessibility.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
            .padding(.trailing, 8)
        }
    }

    private func macroRow(_ token: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(token)
                .font(.system(.caption, design: .monospaced).bold())
                .frame(width: 145, alignment: .leading)
            Text(desc)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Tab 2: Privacy & Security

    private var privacyTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Local-First & Zero-Telemetry Summary") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("• Zero Developer Servers & Zero Telemetry: SnipVane collects no analytics, crash telemetry, advertising identifiers, or keystroke logs.")
                        Text("• Deterministic Local Engine (Zero ADM / Zero Generative AI): In line with Australian Privacy Act 1988 (Cth) APP 1.7–1.9 (10 December 2026) and EU AI Act Art. 50, SnipVane performs strictly deterministic local text replacement with no automated decision-making or cloud AI inference.")
                        Text("• Volatile Keystroke Buffers & Secure Input: Live keystrokes are held only in bounded in-memory buffers and cleared immediately in password/Secure Input fields.")
                        Text("• Full Local Data Ownership: Snippets are plain .md files under your chosen folder. You can erase all local snippets, cache, and Keychain items anytime via Delete All Local Snippets & Cache (two-step failsafe).")
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                bundledDocumentBox(
                    title: "Privacy Policy (PRIVACY.md)",
                    filename: "PRIVACY.md",
                    fallback: "SnipVane operates 100% local-first with zero developer-operated servers and zero personal data collection."
                )

                bundledDocumentBox(
                    title: "Security & Vulnerability Reporting (SECURITY.md — EU CRA Art. 14)",
                    filename: "SECURITY.md",
                    fallback: "Report suspected security vulnerabilities privately via GitHub Private Vulnerability Reporting on crispvane-labs/snipvane."
                )
            }
            .padding(.trailing, 8)
        }
    }

    // MARK: - Tab 3: Legal & Licenses

    private var legalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Copyright, Warranty & Australian Consumer Law (ACL)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Copyright © 2026 Crispvane Labs Contributors. Dual-licensed under MIT OR Apache-2.0.")
                            .font(.callout.bold())
                        Text("Warranty and liability disclaimers apply only to the maximum extent permitted by applicable law and never exclude, restrict, or modify any non-excludable statutory consumer guarantee, right, or remedy under the Australian Consumer Law (Schedule 2 to the Competition and Consumer Act 2010 (Cth)) or equivalent mandatory consumer protection laws.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("Independent Software Non-Affiliation: SnipVane is an independent software project and is not affiliated with, endorsed by, or sponsored by Apple Inc., Alphabet Inc., Google LLC, Microsoft Corporation, Mozilla Foundation, or Huawei Device Co. All trademarks remain the property of their respective owners.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                bundledDocumentBox(
                    title: "Trademark & Brand Notice (TRADEMARK_NOTICE.md)",
                    filename: "TRADEMARK_NOTICE.md",
                    fallback: "The SnipVane name, logo, and icon assets are reserved and not licensed under MIT or Apache-2.0."
                )

                bundledDocumentBox(
                    title: "Open-Source License (LICENSE)",
                    filename: "LICENSE",
                    fallback: "Dual-licensed under MIT OR Apache-2.0."
                )

                bundledDocumentBox(
                    title: "Third-Party Open-Source Notices (THIRD_PARTY_NOTICES.md)",
                    filename: "THIRD_PARTY_NOTICES.md",
                    fallback: "Third-party open-source component notices are included in the repository THIRD_PARTY_NOTICES.md."
                )
            }
            .padding(.trailing, 8)
        }
    }

    // MARK: - Tab 4: About & Diagnostics

    private var aboutTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("SnipVane")
                        .font(.title2.bold())
                    Text("Version \(appVersionString) • macOS Native (\(architectureDescription))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Copyright © 2026 Crispvane Labs Contributors • MIT OR Apache-2.0")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            GroupBox("Zero-PII Runtime Diagnostics") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• Active Snippets: \(model.entries.count)")
#if MAC_APP_STORE
                    Text("• Distribution Mode: Mac App Store (App Sandbox)")
#else
                    Text("• Accessibility Permission: \(expander.isAccessibilityTrusted ? "Granted" : "Not Granted")")
                    Text("• Global Event Tap: \(expander.isTapRunning ? "Running" : "Stopped")")
                    Text("• Secure Input Active: \(expander.isSecureInputActive ? "Yes (Paused)" : "No")")
#endif
                    Text("• macOS Version: \(ProcessInfo.processInfo.operatingSystemVersionString)")
                    HStack {
                        Button("Copy Zero-PII Diagnostics") {
#if MAC_APP_STORE
                            let summary = """
                            SnipVane \(appVersionString) (Mac App Store Sandbox)
                            macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
                            Snippets: \(model.entries.count)
                            """
#else
                            let summary = """
                            SnipVane \(appVersionString)
                            macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
                            Snippets: \(model.entries.count)
                            AccessibilityTrusted: \(expander.isAccessibilityTrusted)
                            EventTapRunning: \(expander.isTapRunning)
                            SecureInputActive: \(expander.isSecureInputActive)
                            Paused: \(expander.isPaused)
                            """
#endif
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(summary, forType: .string)
                            copiedNotice = "Copied zero-PII diagnostics to clipboard."
                        }
                        .buttonStyle(.bordered)
                        if !copiedNotice.isEmpty {
                            Text(copiedNotice)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            Spacer()
        }
    }

    // MARK: - Helpers

    private var appVersionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var architectureDescription: String {
        switch Bundle.main.executableArchitectures?.map(\.intValue) {
        case [NSBundleExecutableArchitectureARM64]: "Apple silicon"
        case [NSBundleExecutableArchitectureX86_64]: "Intel"
        default: "Universal"
        }
    }

    private func bundledDocumentBox(title: String, filename: String, fallback: String) -> some View {
        let text = loadBundledLegalText(filename) ?? fallback
        return GroupBox(title) {
            ScrollView {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
            .padding(6)
        }
    }

    private func loadBundledLegalText(_ filename: String) -> String? {
        guard let resURL = Bundle.main.resourceURL else { return nil }
        let fileURL = resURL.appendingPathComponent("Legal", isDirectory: true).appendingPathComponent(filename)
        return try? String(contentsOf: fileURL, encoding: .utf8)
    }
}
#endif
