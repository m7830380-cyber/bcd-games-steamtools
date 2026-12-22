// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

import Foundation

/// Per-depot overrides injected into `DepotDownloader` from a SteamTools `.lua` + `.manifest` package.
struct SteamToolsDepotOverride: Sendable {
    var depotID: UInt32
    var key: Data?
    var manifestGID: UInt64?
    var localManifestData: Data?
}

/// Manages imported SteamTools / LuaTools `.lua` + `.manifest` packages, validates manifests,
/// and writes `steam_appid.txt` / `steam_settings/` for local Steam API emulation.
@MainActor
final class SteamToolsService: ObservableObject {
    static let shared = SteamToolsService()

    @Published private(set) var packages: [LuaAppPackage] = []
    @Published var lastError: String?

    private let rootURL: URL

    init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.rootURL = support.appendingPathComponent("Madeira/steamtools", isDirectory: true)
        }
        reload()
    }

    func reload() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else {
            packages = []
            return
        }
        var loaded: [LuaAppPackage] = []
        let decoder = JSONDecoder()
        for dir in entries {
            let file = dir.appendingPathComponent("package.json")
            guard let data = try? Data(contentsOf: file),
                  let pkg = try? decoder.decode(LuaAppPackage.self, from: data) else { continue }
            loaded.append(pkg)
        }
        packages = loaded.sorted { $0.baseAppID < $1.baseAppID }
    }

    func package(for appID: UInt32) -> LuaAppPackage? {
        packages.first { $0.baseAppID == appID }
    }

    /// Imports a `.lua` file and any accompanying `.manifest` files into Application Support.
    @discardableResult
    func importPackage(luaURL: URL, manifestURLs: [URL] = []) throws -> LuaAppPackage {
        let luaAccess = luaURL.startAccessingSecurityScopedResource()
        defer { if luaAccess { luaURL.stopAccessingSecurityScopedResource() } }

        let source = try String(contentsOf: luaURL, encoding: .utf8)
        let defaultName = luaURL.deletingPathExtension().lastPathComponent
        var pkg = try LuaManifestParser.parse(source, defaultName: defaultName)

        let appDir = rootURL.appendingPathComponent("\(pkg.baseAppID)", isDirectory: true)
        let manifestsDir = appDir.appendingPathComponent("manifests", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: manifestsDir, withIntermediateDirectories: true)

        for manifestURL in manifestURLs {
            let scoped = manifestURL.startAccessingSecurityScopedResource()
            defer { if scoped { manifestURL.stopAccessingSecurityScopedResource() } }

            let data = try Data(contentsOf: manifestURL)
            guard let parsed = LuaManifestParser.parseManifestFilename(manifestURL.lastPathComponent) else { continue }

            let key = pkg.depots[parsed.depotID]?.keyData
            let validated = try DepotManifest.parse(depotID: parsed.depotID, manifestGID: parsed.manifestGID, data: data, depotKey: key)

            var entry = pkg.depots[parsed.depotID] ?? LuaDepotEntry(depotID: parsed.depotID)
            if entry.manifestGID == nil { entry.manifestGID = parsed.manifestGID }
            if entry.size == nil { entry.size = validated.totalUncompressedSize }
            pkg.depots[parsed.depotID] = entry

            let dest = manifestsDir.appendingPathComponent("\(parsed.depotID)_\(parsed.manifestGID).manifest")
            try data.write(to: dest, options: .atomic)
        }

        let encoded = try JSONEncoder().encode(pkg)
        try encoded.write(to: appDir.appendingPathComponent("package.json"), options: .atomic)
        SteamLog.event("[steamtools] imported app=\(pkg.baseAppID) depots=\(pkg.depots.count) dlcs=\(pkg.dlcAppIDs.count)")
        reload()
        return pkg
    }

    func removePackage(appID: UInt32) {
        let appDir = rootURL.appendingPathComponent("\(appID)", isDirectory: true)
        try? FileManager.default.removeItem(at: appDir)
        reload()
    }

    /// Builds `DepotDownloader` overrides for a stored `LuaAppPackage`, loading any matching `.manifest` files from disk.
    func depotOverrides(for pkg: LuaAppPackage) -> [UInt32: SteamToolsDepotOverride] {
        let manifestsDir = rootURL
            .appendingPathComponent("\(pkg.baseAppID)", isDirectory: true)
            .appendingPathComponent("manifests", isDirectory: true)
        var overrides: [UInt32: SteamToolsDepotOverride] = [:]
        for entry in pkg.depots.values {
            var localManifest: Data?
            if let gid = entry.manifestGID {
                let file = manifestsDir.appendingPathComponent("\(entry.depotID)_\(gid).manifest")
                localManifest = try? Data(contentsOf: file)
            }
            overrides[entry.depotID] = SteamToolsDepotOverride(
                depotID: entry.depotID,
                key: entry.keyData,
                manifestGID: entry.manifestGID,
                localManifestData: localManifest
            )
        }
        return overrides
    }

    /// Writes `steam_appid.txt` and `steam_settings/DLC.txt` + `depots.txt` into `installFolder`
    /// so a local Steam API emulator (`steam_api64.dll` / `steamclient64.dll`) recognizes the AppID and DLCs.
    func writeSteamSettings(for pkg: LuaAppPackage, into installFolder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: installFolder, withIntermediateDirectories: true)

        let appIDFile = installFolder.appendingPathComponent("steam_appid.txt")
        try "\(pkg.baseAppID)\n".write(to: appIDFile, atomically: true, encoding: .utf8)

        let settingsDir = installFolder.appendingPathComponent("steam_settings", isDirectory: true)
        try fm.createDirectory(at: settingsDir, withIntermediateDirectories: true)

        let dlcLines = pkg.dlcAppIDs.sorted().map { "\($0)=DLC_\($0)" }.joined(separator: "\n")
        try (dlcLines.isEmpty ? "" : dlcLines + "\n")
            .write(to: settingsDir.appendingPathComponent("DLC.txt"), atomically: true, encoding: .utf8)

        let depotLines = pkg.sortedDepots.map { String($0.depotID) }.joined(separator: "\n")
        try (depotLines.isEmpty ? "" : depotLines + "\n")
            .write(to: settingsDir.appendingPathComponent("depots.txt"), atomically: true, encoding: .utf8)

        SteamLog.event("[steamtools] wrote steam_settings app=\(pkg.baseAppID) dlcs=\(pkg.dlcAppIDs.count)")
    }
}
