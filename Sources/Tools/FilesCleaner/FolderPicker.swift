import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Native iOS folder picker (`UIDocumentPickerViewController` targeting `.folder`)
/// that generates a security-scoped `.minimalBookmark` for persistent folder access.
struct FolderPickerSheet: UIViewControllerRepresentable {
    let onFolderPicked: (SavedFolderBookmark) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFolderPicked: onFolderPicked, onError: onError)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onFolderPicked: (SavedFolderBookmark) -> Void
        private let onError: (String) -> Void

        init(
            onFolderPicked: @escaping (SavedFolderBookmark) -> Void,
            onError: @escaping (String) -> Void
        ) {
            self.onFolderPicked = onFolderPicked
            self.onError = onError
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let folderURL = urls.first else { return }

            let started = folderURL.startAccessingSecurityScopedResource()
            defer {
                if started {
                    folderURL.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let data = try folderURL.bookmarkData(
                    options: [.minimalBookmark],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                let folderName = folderURL.lastPathComponent.isEmpty ? L10n.pick("Folder", ar: "مجلد") : folderURL.lastPathComponent
                let bookmark = SavedFolderBookmark(name: folderName, bookmarkData: data)
                Task { @MainActor in
                    self.onFolderPicked(bookmark)
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    self.onError(L10n.pick("Could not save folder access: \(message)", ar: "تعذّر حفظ الوصول إلى المجلد: \(message)"))
                }
            }
        }
    }
}
