#if os(macOS)
import Dispatch
import Foundation
import TextExpanderAppleCore

/// Watches the configured SnipVane Markdown folder using both a kernel `DispatchSourceFileSystemObject`
/// (instant notification when `.md` files are added/renamed/deleted in Finder) and a lightweight
/// periodic fingerprint check (catches in-place edits inside existing `.md` files).
@MainActor
public final class MarkdownFolderWatcher: ObservableObject {
    private let store: MarkdownSnippetStore
    private let onChange: @MainActor () -> Void
    private var fileDescriptor: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var pollTimer: Timer?
    private var lastFingerprint: String = ""

    public init(store: MarkdownSnippetStore, onChange: @escaping @MainActor () -> Void) {
        self.store = store
        self.onChange = onChange
        restartWatching()
    }

    public func restartWatching() {
        stopWatching()
        try? store.ensureFolderExists()
        lastFingerprint = store.directoryFingerprint()

        let path = store.folderURL.path
        let fd = open(path, O_EVTONLY)
        if fd >= 0 {
            fileDescriptor = fd
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend, .attrib],
                queue: DispatchQueue.global(qos: .utility)
            )
            src.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.checkForChanges()
                }
            }
            src.setCancelHandler {
                close(fd)
            }
            source = src
            src.resume()
        }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkForChanges()
            }
        }
    }

    public func checkForChanges() {
        let current = store.directoryFingerprint()
        guard current != lastFingerprint else { return }
        lastFingerprint = current
        onChange()
    }

    public func stopWatching() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let src = source {
            src.cancel()
            source = nil
            fileDescriptor = -1
        } else if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
    }
}
#endif
