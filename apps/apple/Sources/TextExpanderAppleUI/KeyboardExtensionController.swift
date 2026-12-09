#if canImport(UIKit) && !os(watchOS)
import Foundation
import TextExpanderAppleCore
import UIKit

/// Strict low-RAM (< 30 MB Jetsam safe), offline `UIInputViewController` operating identically
/// with Allow Full Access OFF by reading only the `TXPX` index from the App Group container.
open class KeyboardExtensionController: UIInputViewController {
    let engine = CompactKeyboardEngine()
    /// What the engine believed was before the caret when the previous key was pressed.
    private var previousContext = ""
    private let stripStack = UIStackView()

    open var appGroupIdentifier: String {
        AppGroupIndexStore.defaultGroupID
    }

    open override func viewDidLoad() {
        super.viewDidLoad()
        configureSuggestionStrip()
        reloadCompactIndex()
    }

    open override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        let secure = textDocumentProxy.isSecureTextEntry == true
        engine.setSecureField(secure)
    }

    open override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        engine.handleMemoryWarning()
    }

    public func reloadCompactIndex() {
        guard let store = try? AppGroupIndexStore.forAppGroup(appGroupIdentifier),
              let entries = try? store.loadEntries() else {
            return
        }
        engine.loadEntries(entries)
        rebuildSnippetButtons()
    }

    public func commitTypedCharacter(_ ch: Character) {
        let proxy = textDocumentProxy
        let isSecure = proxy.isSecureTextEntry == true
        engine.setSecureField(isSecure)
        if isSecure {
            proxy.insertText(String(ch))
            return
        }

        syncEngineWithTextBeforeCaret()
        if let expansion = try? engine.processCharacter(ch, context: .current()) {
            // The last key is never inserted, so there is one character fewer to delete.
            for _ in 0..<max(0, expansion.deleteCharacters - 1) {
                proxy.deleteBackward()
            }
            proxy.insertText(expansion.insertText)
            if expansion.cursorBackCharacters > 0 {
                proxy.adjustTextPosition(byCharacterOffset: -expansion.cursorBackCharacters)
            }
            return
        }

        proxy.insertText(String(ch))
    }

    public func handleBackspaceKey() {
        let proxy = textDocumentProxy
        syncEngineWithTextBeforeCaret()
        guard let undo = engine.processBackspace() else {
            proxy.deleteBackward()
            return
        }
        if !undo.textAfterCaret.isEmpty {
            proxy.adjustTextPosition(byCharacterOffset: undo.textAfterCaret.count)
        }
        for _ in 0..<undo.fullInsertedCount {
            proxy.deleteBackward()
        }
        proxy.insertText(undo.restoreText)
    }

    /// Notices when the caret was moved or the text was changed without this keyboard.
    ///
    /// iOS reports only the end of the text before the caret, often just the current line. That is no reason to forget
    /// the rest, and neither is a report that is one key behind.
    private func syncEngineWithTextBeforeCaret() {
        let reported = textDocumentProxy.documentContextBeforeInput ?? ""
        let expected = engine.contextBeforeCursor
        let isEndOfExpected = reported.isEmpty ? expected.hasSuffix("\n") : expected.hasSuffix(reported)
        if !isEndOfExpected {
            engine.syncContextBeforeCursor(reported, olderContexts: [previousContext])
        }
        previousContext = expected
    }

    private func configureSuggestionStrip() {
        stripStack.axis = .horizontal
        stripStack.spacing = 8
        stripStack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stripStack)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            scroll.heightAnchor.constraint(equalToConstant: 44),
            stripStack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stripStack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stripStack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stripStack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
        ])
    }

    private func rebuildSnippetButtons() {
        stripStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in engine.activeEntries().prefix(12) {
            let button = UIButton(type: .system)
            button.setTitle(entry.trigger, for: .normal)
            button.addAction(
                UIAction { [weak self] _ in
                    guard let self else { return }
                    if let expanded = try? self.engine.expandByTrigger(entry.trigger, context: .current()) {
                        self.textDocumentProxy.insertText(expanded.text)
                        if expanded.cursorBackCharacters > 0 {
                            self.textDocumentProxy.adjustTextPosition(
                                byCharacterOffset: -expanded.cursorBackCharacters
                            )
                        }
                    }
                },
                for: .touchUpInside
            )
            stripStack.addArrangedSubview(button)
        }
    }
}
#endif
