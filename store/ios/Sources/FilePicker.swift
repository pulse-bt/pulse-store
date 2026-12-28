import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The system file picker in copy mode. SwiftUI's fileImporter opens files in place,
/// which iOS often refuses to apps signed with a personal certificate.
struct FilePicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data], asCopy: true)
        picker.delegate = context.coordinator
        picker.shouldShowFileExtensions = true
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var parent: FilePicker
        init(_ parent: FilePicker) { self.parent = parent }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { parent.onPick(url) }
            parent.dismiss()
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.dismiss() }
    }
}

/// Files for a new certificate, chosen in the store or opened from the Files app
@MainActor
final class CertificateDraft: ObservableObject {
    struct Item { let name: String; let data: Data }
    @Published var p12: Item?
    @Published var profile: Item?
    @Published var problem: String?

    /// The extension decides which file it is, so the order of picking does not matter
    func take(_ url: URL) {
        let open = url.startAccessingSecurityScopedResource()
        defer {
            if open { url.stopAccessingSecurityScopedResource() }
            // iOS made this copy for us; a key should not stay behind in it
            if url.path.contains("/tmp/") || url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
        }
        do {
            let kind = url.pathExtension.lowercased()
            guard ["p12", "pfx", "mobileprovision"].contains(kind) else {
                throw Problem(kind == "zip" ? "Это архив. Открой его в «Файлах» и выбери файлы изнутри" : "Нужен файл .p12 или .mobileprovision")
            }
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 5_000_000 else { throw Problem("Это не тот файл: слишком большой") }
            let item = Item(name: url.lastPathComponent, data: try Data(contentsOf: url))
            if kind == "mobileprovision" { profile = item } else { p12 = item }
            problem = nil
        } catch { problem = error.localizedDescription }
    }
    func clear() { p12 = nil; profile = nil; problem = nil }
}
