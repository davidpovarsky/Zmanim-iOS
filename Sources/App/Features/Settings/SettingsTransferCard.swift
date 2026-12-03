import SwiftUI
import UniformTypeIdentifiers

struct SettingsTransferCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var exportedDocument: BackupDocument?
    @State private var backupToImport: ZmanimSettingsBackup?
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var confirmingImport = false
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("settings.backup_title")
                .font(.headline)
            Text("settings.backup_help")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("settings.backup_export", systemImage: "square.and.arrow.up", action: exportBackup)
            Button("settings.backup_import", systemImage: "square.and.arrow.down") {
                status = nil
                showingImporter = true
            }
            if let status {
                Text(status)
                    .font(.subheadline)
            }
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .fileExporter(
            isPresented: $showingExporter,
            document: exportedDocument,
            contentType: .json,
            defaultFilename: "Zmanim-Settings"
        ) { result in
            if case .failure(let error) = result {
                status = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json], onCompletion: readBackup)
        .confirmationDialog("settings.backup_confirm", isPresented: $confirmingImport, presenting: backupToImport) { backup in
            Button("settings.backup_import") {
                Task {
                    do {
                        try await model.importSettingsBackup(backup)
                        status = String(localized: "settings.backup_imported")
                    } catch {
                        status = error.localizedDescription
                    }
                }
            }
        } message: { _ in
            Text("settings.backup_confirm_message")
        }
    }

    private func exportBackup() {
        do {
            status = nil
            exportedDocument = try BackupDocument(data: JSONEncoder().encode(model.settingsBackup()))
            showingExporter = true
        } catch {
            status = error.localizedDescription
        }
    }

    private func readBackup(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { url.stopAccessingSecurityScopedResource() }
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: ZmanimSettingsBackup.maximumSize + 1) ?? Data()
            backupToImport = try ZmanimSettingsBackup.decode(data)
            confirmingImport = true
        } catch {
            status = error.localizedDescription
        }
    }
}

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) throws {
        guard data.count <= ZmanimSettingsBackup.maximumSize else {
            throw ZmanimSettingsBackup.BackupError.invalidFile
        }
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw ZmanimSettingsBackup.BackupError.invalidFile
        }
        try self.init(data: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
