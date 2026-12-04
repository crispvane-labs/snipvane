#if canImport(UIKit) && !os(watchOS)
import Foundation
import TextExpanderAppleCore
import UIKit

/// Strict low-RAM (< 30 MB Jetsam safe), offline `UIInputViewController` operating identically
/// with Allow Full Access OFF by reading only the `TXPX` index from the App Group container.
open class KeyboardExtensionController: UIInputViewController {
    private let engine = CompactKeyboardEngine()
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

        if let expansion = try? engine.processCharacter(ch, context: .current()) {
            proxy.insertText(String(ch))
            for _ in 0..<expansion.deleteCharacters {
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
        proxy.deleteBackward()
        if let undo = engine.processBackspace() {
            for _ in 0..<undo.deleteCharacters {
                proxy.deleteBackward()
            }
            proxy.insertText(undo.restoreText)
        }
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
