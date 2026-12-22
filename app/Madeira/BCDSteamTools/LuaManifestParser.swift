// SPDX-License-Identifier: GPL-3.0-or-later
// Madeira Converter Exception: see LICENSE-EXCEPTION.md

import Foundation

/// A depot entry parsed from a SteamTools / LuaTools `.lua` script.
struct LuaDepotEntry: Codable, Equatable, Sendable {
    var depotID: UInt32
    var appID: UInt32?
    var flags: Int = 0
    var keyHex: String?
    var manifestGID: UInt64?
    var size: UInt64?

    /// 32-byte AES-256 decryption key decoded from `keyHex`, or nil if missing/invalid.
    var keyData: Data? {
        guard let keyHex, keyHex.count == 64 else { return nil }
        return Self.decodeHex(keyHex)
    }

    static func decodeHex(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var data = Data(capacity: chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let hi = hexValue(chars[index]), let lo = hexValue(chars[index + 1]) else { return nil }
            data.append((hi << 4) | lo)
            index += 2
        }
        return data
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}

/// Parsed representation of a SteamTools / LuaTools `.lua` manifest script.
struct LuaAppPackage: Codable, Equatable, Sendable, Identifiable {
    var baseAppID: UInt32
    var name: String?
    var appIDs: [UInt32]
    var depots: [UInt32: LuaDepotEntry]
    var importedAt: Date

    var id: UInt32 { baseAppID }

    /// Additional AppIDs (typically DLCs) declared alongside `baseAppID`.
    var dlcAppIDs: [UInt32] {
        appIDs.filter { $0 != baseAppID }
    }

    /// Depot entries sorted by depot ID.
    var sortedDepots: [LuaDepotEntry] {
        depots.values.sorted { $0.depotID < $1.depotID }
    }
}

enum LuaManifestParserError: LocalizedError, Equatable {
    case emptyScript
    case noAppIDFound
    case invalidHexKey(depotID: UInt32)

    var errorDescription: String? {
        switch self {
        case .emptyScript:
            return "The .lua script is empty."
        case .noAppIDFound:
            return "No addappid() or setManifestid() entries were found in the .lua script."
        case .invalidHexKey(let depotID):
            return "Depot \(depotID) has an invalid decryption key (expected 64 hex characters)."
        }
    }
}

/// Parses declarative SteamTools / LuaTools `.lua` scripts (`addappid`, `setManifestid`).
enum LuaManifestParser {

    /// Parses a `.lua` script into a `LuaAppPackage`.
    ///
    /// Supported calls:
    /// - `addappid(appID)`
    /// - `addappid(appID, flags)`
    /// - `addappid(depotID, flags, "64-hex-char-key")`
    /// - `setManifestid(appID, depotID, "manifestGID" [, size])`
    static func parse(_ source: String, defaultName: String? = nil) throws -> LuaAppPackage {
        let stripped = stripComments(source)
        guard !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LuaManifestParserError.emptyScript
        }

        var orderedAppIDs: [UInt32] = []
        var seenAppIDs = Set<UInt32>()
        var depots: [UInt32: LuaDepotEntry] = [:]
        var manifestAppID: UInt32?

        for call in extractCalls(from: stripped) {
            switch call.name {
            case "addappid":
                guard let first = call.args.first, let id = parseUInt32(first) else { continue }
                let flags = call.args.count >= 2 ? (parseInt(call.args[1]) ?? 0) : 0
                let rawKey = call.args.count >= 3 ? unquote(call.args[2]) : nil

                if let rawKey, !rawKey.isEmpty {
                    guard rawKey.count == 64, LuaDepotEntry.decodeHex(rawKey) != nil else {
                        throw LuaManifestParserError.invalidHexKey(depotID: id)
                    }
                    var entry = depots[id] ?? LuaDepotEntry(depotID: id)
                    entry.flags = flags
                    entry.keyHex = rawKey.lowercased()
                    depots[id] = entry
                } else {
                    if seenAppIDs.insert(id).inserted {
                        orderedAppIDs.append(id)
                    }
                }

            case "setmanifestid":
                guard call.args.count >= 3,
                      let appID = parseUInt32(call.args[0]),
                      let depotID = parseUInt32(call.args[1]),
                      let gidStr = unquote(call.args[2]),
                      let gid = UInt64(gidStr) else { continue }

                if manifestAppID == nil { manifestAppID = appID }
                let size = call.args.count >= 4 ? parseUInt64(call.args[3]) : nil

                var entry = depots[depotID] ?? LuaDepotEntry(depotID: depotID)
                entry.appID = appID
                entry.manifestGID = gid
                if let size { entry.size = size }
                depots[depotID] = entry

            default:
                continue
            }
        }

        guard let baseAppID = orderedAppIDs.first ?? manifestAppID else {
            throw LuaManifestParserError.noAppIDFound
        }
        if seenAppIDs.insert(baseAppID).inserted {
            orderedAppIDs.insert(baseAppID, at: 0)
        }

        return LuaAppPackage(
            baseAppID: baseAppID,
            name: defaultName,
            appIDs: orderedAppIDs,
            depots: depots,
            importedAt: Date()
        )
    }

    /// Extracts `(depotID, manifestGID)` from a standard Steam manifest filename
    /// such as `123456_7890123456789012345.manifest`.
    static func parseManifestFilename(_ filename: String) -> (depotID: UInt32, manifestGID: UInt64)? {
        let stem = (filename as NSString).lastPathComponent
        guard stem.lowercased().hasSuffix(".manifest") else { return nil }
        let base = String(stem.dropLast(".manifest".count))
        let parts = base.split(separator: "_", maxSplits: 1)
        guard parts.count == 2,
              let depotID = UInt32(parts[0]),
              let gid = UInt64(parts[1]) else { return nil }
        return (depotID, gid)
    }

    // MARK: - Lexer helpers

    private struct ParsedCall {
        let name: String
        let args: [String]
    }

    private static func stripComments(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        let chars = Array(input)
        var i = 0
        var quote: Character?

        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                out.append(c)
                if c == "\\" && i + 1 < chars.count {
                    i += 1
                    out.append(chars[i])
                } else if c == q {
                    quote = nil
                }
                i += 1
                continue
            }

            if c == "\"" || c == "'" {
                quote = c
                out.append(c)
                i += 1
                continue
            }

            if c == "-" && i + 1 < chars.count && chars[i + 1] == "-" {
                if i + 3 < chars.count && chars[i + 2] == "[" && chars[i + 3] == "[" {
                    i += 4
                    while i + 1 < chars.count && !(chars[i] == "]" && chars[i + 1] == "]") {
                        i += 1
                    }
                    i += 2
                } else {
                    i += 2
                    while i < chars.count && chars[i] != "\n" && chars[i] != "\r" {
                        i += 1
                    }
                }
                continue
            }

            out.append(c)
            i += 1
        }
        return out
    }

    private static func extractCalls(from input: String) -> [ParsedCall] {
        var calls: [ParsedCall] = []
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c.isLetter || c == "_" {
                let start = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                let ident = String(chars[start..<i]).lowercased()
                while i < chars.count && chars[i].isWhitespace { i += 1 }
                if i < chars.count && chars[i] == "(" {
                    i += 1
                    let argStart = i
                    var depth = 1
                    var quote: Character?
                    while i < chars.count && depth > 0 {
                        let ch = chars[i]
                        if let q = quote {
                            if ch == "\\" && i + 1 < chars.count {
                                i += 2
                                continue
                            }
                            if ch == q { quote = nil }
                        } else {
                            if ch == "\"" || ch == "'" { quote = ch }
                            else if ch == "(" { depth += 1 }
                            else if ch == ")" { depth -= 1 }
                        }
                        if depth > 0 { i += 1 }
                    }
                    if depth == 0 {
                        let argBody = String(chars[argStart..<i])
                        calls.append(ParsedCall(name: ident, args: splitArgs(argBody)))
                        i += 1
                    }
                }
            } else {
                i += 1
            }
        }
        return calls
    }

    private static func splitArgs(_ body: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        let chars = Array(body)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let q = quote {
                current.append(ch)
                if ch == "\\" && i + 1 < chars.count {
                    i += 1
                    current.append(chars[i])
                } else if ch == q {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
            } else if ch == "," {
                args.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            } else {
                current.append(ch)
            }
            i += 1
        }
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { args.append(trimmed) }
        return args
    }

    private static func unquote(_ token: String) -> String? {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2, (t.first == "\"" && t.last == "\"") || (t.first == "'" && t.last == "'") else {
            return t.isEmpty ? nil : t
        }
        return String(t.dropFirst().dropLast())
    }

    private static func parseUInt32(_ token: String) -> UInt32? {
        unquote(token).flatMap { UInt32($0) }
    }

    private static func parseUInt64(_ token: String) -> UInt64? {
        unquote(token).flatMap { UInt64($0) }
    }

    private static func parseInt(_ token: String) -> Int? {
        unquote(token).flatMap { Int($0) }
    }
}
