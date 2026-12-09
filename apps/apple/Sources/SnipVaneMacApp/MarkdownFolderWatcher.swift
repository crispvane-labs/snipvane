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
    private var check: Task<Void, Never>?

    public init(store: MarkdownSnippetStore, onChange: @escaping @MainActor () -> Void) {
        self.store = store
        self.onChange = onChange
        restartWatching()
    }

    public func restartWatching() {
        stopWatching()
        lastFingerprint = store.directoryFingerprint()

        let path = store.folderURL.path
        let fd = open(path, O_EVTONLY)
        if fd >= 0 {
            fileDescriptor = fd
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend, .attrib],
                queue: .main
            )
            src.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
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

    /// Looks at the folder in the background. The main thread also handles every key press on the system, so a large
    /// folder or a slow drive must not hold it up.
    public func checkForChanges() {
        guard check == nil else { return }
        check = Task { [weak self, store] in
            let current = await Task.detached(priority: .utility) { store.directoryFingerprint() }.value
            guard let self, !Task.isCancelled else { return }
            check = nil
            guard current != lastFingerprint else { return }
            lastFingerprint = current
            onChange()
        }
    }

    public func stopWatching() {
        check?.cancel()
        check = nil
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
