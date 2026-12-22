// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

import SwiftUI
import UniformTypeIdentifiers

/// Sheet for importing SteamTools / LuaTools `.lua` + `.manifest` files and queuing CDN installs.
struct BCDSteamToolsView: View {
    let backend: BCDAddGameBackend?
    let close: () -> Void

    @State private var packages: [BCDSteamToolsPackageSummary] = []
    @State private var showingImporter = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("Choose .lua and .manifest files", systemImage: "doc.badge.plus")
                    }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("Select a .lua script (containing addappid / setManifestid) and any matching .manifest files.")
                }

                if !packages.isEmpty {
                    Section("Imported Packages") {
                        ForEach(packages) { pkg in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(pkg.name)
                                        .font(.headline)
                                    Spacer()
                                    Text("App \(pkg.appID)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(pkg.depotCount) depot(s) · \(pkg.manifestCount) manifest(s) · \(pkg.dlcCount) DLC(s)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 12) {
                                    Button("Download & Install") {
                                        do {
                                            try backend?.installSteamTools(appID: pkg.appID)
                                            statusMessage = "Queued App \(pkg.appID) for download."
                                            errorMessage = nil
                                        } catch {
                                            errorMessage = error.localizedDescription
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)

                                    Button("Remove", role: .destructive) {
                                        backend?.removeSteamTools(appID: pkg.appID)
                                        reload()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                .padding(.top, 2)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("SteamTools Import")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: close)
                }
            }
            .onAppear(perform: reload)
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data, .plainText, .item],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    do {
                        let imported = try backend?.importSteamTools(urls: urls)
                        if let imported {
                            statusMessage = "Imported \(imported.name) (App \(imported.appID))."
                            errorMessage = nil
                        }
                        reload()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func reload() {
        packages = backend?.listSteamTools() ?? []
    }
}
