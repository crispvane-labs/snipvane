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

/// Plain-English entry describing one of SnipVane's trigger Match Modes for everyday users.
public struct MatchModeGuideItem: Identifiable, Equatable, Sendable {
    public let boundary: AppleTriggerBoundary
    public let title: String
    public let badge: String
    public let plainSummary: String
    public let howToUse: String
    public let expandsExample: String
    public let doesNotExpandExample: String
    public let bestFor: String

    public var id: AppleTriggerBoundary { boundary }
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
        .frame(width: 700, height: 610)
    }

    public static let matchModeGuideItems: [MatchModeGuideItem] = [
        MatchModeGuideItem(
            boundary: .wordBoundary,
            title: "Word Boundary (Space)",
            badge: "Recommended Default",
            plainSummary: "Waits until you finish typing your shortcut and press Space, Return, Tab, or punctuation (such as . or ,). Your space or punctuation is kept automatically.",
            howToUse: "Type your shortcut as its own word, then press Space, Return, Tab, or punctuation to expand it.",
            expandsExample: "\"ty \" → \"Thank you! \"   •   \"hello ty.\" → \"hello Thank you!.\"   •   \"(ty)\" → \"(Thank you!)\"",
            doesNotExpandExample: "\"party \" stays \"party \" (never interrupts another word containing \"ty\").",
            bestFor: "Everyday phrases, greetings, email sign-offs, and short letter triggers like \"ty\" or \"omw\"."
        ),
        MatchModeGuideItem(
            boundary: .delimiter,
            title: "Delimiter (After Space)",
            badge: "Instant After Space",
            plainSummary: "Expands immediately the moment you type the last letter of your shortcut—no Spacebar needed afterward—as long as it starts right after a Space, Return (new line), Tab, or in an empty text box.",
            howToUse: "Start in an empty box, on a new line, or after pressing Space, then type your shortcut. It replaces right away on the last character.",
            expandsExample: "Empty box \"ty\" → \"Thank you!\"   •   \"hello ty\" → \"hello Thank you!\"   •   New line \"ty\" → \"Thank you!\"",
            doesNotExpandExample: "\"party\" stays \"party\"   •   \"hello.ty\" stays \"hello.ty\" (punctuation before the shortcut does not trigger it).",
            bestFor: "Fast typing with no extra space afterward—ideal when inserting names, dates, or quick replies on the spot."
        ),
        MatchModeGuideItem(
            boundary: .immediate,
            title: "Immediate (Anywhere)",
            badge: "Instant Everywhere",
            plainSummary: "Expands immediately on the last letter no matter what sits right before it—even attached to another word, number, or symbol.",
            howToUse: "Use a unique symbol prefix like \";\" or \"@\" so it never fires by mistake, then type it anywhere.",
            expandsExample: "\";addr\" expands immediately anywhere—even right after text or symbols like \"home;addr\".",
            doesNotExpandExample: "Watch out: Avoid plain-letter shortcuts like \"ty\" here, because typing \"party\" would turn into \"parThank you!\".",
            bestFor: "Unique symbol shortcuts (such as \";sig\", \";date\", or \"@@\") that you want to work inside URLs, forms, or code."
        ),
    ]

    public static func shortMatchHint(for boundary: AppleTriggerBoundary) -> String {
        switch boundary {
        case .wordBoundary:
            return "Word Boundary: Press Space, Return, Tab, or punctuation after the trigger to expand (safest default)."
        case .delimiter:
            return "Delimiter: Expands instantly on the last letter after a Space, new line, Tab, or empty box (no Space needed after)."
        case .immediate:
            return "Immediate: Expands instantly anywhere, even mid-word (best with unique prefixes like ;sig or @@)."
        }
    }

    // MARK: - Tab 1: Help & Macros

    private var helpTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Quick Start") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Create a snippet with a short trigger (for example, ;date or ty) and a replacement phrase.")
                        Text("2. Choose a Match mode (Word Boundary is the safest default) and test it immediately in the Live Test Pad.")
#if MAC_APP_STORE
                        Text("3. Click Copy on any snippet in the Vault or Menu Bar icon to expand macros and copy the result to your clipboard.")
                        Text("4. Choose a custom Markdown folder anytime via Change Folder… (persisted securely with macOS Security-Scoped Bookmarks).")
#else
                        Text("3. For typing expansion across all macOS apps, click Enable Global Expansion… and toggle SnipVane on under System Settings → Privacy & Security → Accessibility.")
                        Text("4. Press Backspace immediately after an expansion to undo it and restore your original trigger. If Return or Tab completed the trigger, this only works in apps that let SnipVane check the text before the cursor.")
#endif
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Match Modes — Choosing When a Snippet Expands") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("When creating a snippet, the Match menu controls when SnipVane swaps your shortcut for the full phrase. Imagine you create a snippet where typing \"ty\" expands to \"Thank you!\":")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)

                        ForEach(Self.matchModeGuideItems) { item in
                            matchModeCard(item)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Quick Pick — Not Sure Which One to Choose?")
                                .font(.callout.bold())
                            Text("• Start with Word Boundary (Space) if you want SnipVane to wait until you press Space or punctuation.")
                            Text("• Pick Delimiter (After Space) if you want instant expansion without pressing Space afterward, while staying safe inside normal words.")
                            Text("• Pick Immediate (Anywhere) only for unique shortcuts like ;sig or @@ that you want to expand even attached to another word.")
                            Text("• Tip: Try any snippet safely in the Live Test Pad on the right side of the main window before using it in emails or documents.")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    }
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
#if MAC_APP_STORE
                        Text("Each snippet is saved as an individual .md file in SnipVane's App Sandbox Documents container by default, or in any folder you choose via Change Folder… (persisted with macOS Security-Scoped Bookmarks). Adding or editing any .md file automatically updates SnipVane.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
#else
                        Text("Each snippet is saved as an individual .md file in your selected folder (default: ~/Documents/SnipVane). Adding or editing any .md file in Finder or another editor automatically updates SnipVane.")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
#endif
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
                        Text("Valid boundary values in YAML frontmatter: wordBoundary (Space/punctuation after), delimiter (instant after Space/new line/Tab), or immediate (instant anywhere). Plain .md files without YAML frontmatter also work automatically: the filename becomes the trigger and the file body becomes the replacement.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                GroupBox("Keyboard Shortcuts & Troubleshooting") {
                    VStack(alignment: .leading, spacing: 6) {
#if MAC_APP_STORE
                        Text("• ⌘N — Focus New Snippet trigger field   • ⌘F — Search snippets   • ⌘? — Open Help & Legal")
                            .font(.callout)
                        Text("• App Sandbox Folder Access: Use Change Folder… to grant persistent read/write access to any folder on your Mac via macOS Security-Scoped Bookmarks.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
#else
                        Text("• ⌘N — Focus New Snippet trigger field   • ⌘F — Search snippets   • ⌘⇧P — Pause / Resume   • ⌘? — Open Help & Legal")
                            .font(.callout)
                        Text("• Password Protection: SnipVane automatically pauses and clears its volatile buffer whenever macOS Secure Input is active (password fields, Keychain, terminal sudo).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("• After Updating SnipVane: If system-wide expansion stops after replacing SnipVane.app, toggle SnipVane off and back on in System Settings → Privacy & Security → Accessibility.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
#endif
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
            .padding(.trailing, 8)
        }
    }

    private func matchModeCard(_ item: MatchModeGuideItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(item.title)
                    .font(.callout.bold())
                Text(item.badge)
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .foregroundStyle(.secondary)
            }
            Text(item.plainSummary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                Text("How to use: \(item.howToUse)")
                Text("Expands: \(item.expandsExample)")
                Text("Stays untouched: \(item.doesNotExpandExample)")
                Text("Best for: \(item.bestFor)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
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
