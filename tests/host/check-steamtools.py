#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Host checks for SteamTools / LuaTools support (app/Madeira/BCDSteamTools/).

Part A verifies source wiring across BCDSteamTools, DepotDownloader, SteamOwnedLibrary,
BCDAddGame, BCDAddGameLive, and Madeira.xcodeproj/project.pbxproj.
Part B (when swiftc is available, e.g. on macOS) compiles LuaManifestParser.swift
and runs unit assertions against sample .lua scripts and manifest filenames.
"""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
APP = ROOT / "app" / "Madeira"
PBXPROJ = ROOT / "app" / "Madeira.xcodeproj" / "project.pbxproj"


def read(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


def check_sources() -> None:
    required_files = [
        APP / "BCDSteamTools" / "LuaManifestParser.swift",
        APP / "BCDSteamTools" / "SteamToolsService.swift",
        APP / "BCDSteamTools" / "BCDSteamToolsView.swift",
    ]
    for path in required_files:
        assert path.is_file(), f"Missing {path}"

    pbx = read(PBXPROJ)
    for rel in [
        "BCDSteamTools/LuaManifestParser.swift",
        "BCDSteamTools/SteamToolsService.swift",
        "BCDSteamTools/BCDSteamToolsView.swift",
    ]:
        assert rel in pbx, f"{rel} not registered in project.pbxproj"

    downloader = read(APP / "SwiftSteam" / "Content" / "DepotDownloader.swift")
    assert "depotOverrides: [UInt32: SteamToolsDepotOverride]" in downloader, "DepotDownloader missing depotOverrides"
    assert "localManifestData: Data?" in downloader, "DepotDownloader.fetchManifest missing localManifestData"

    library = read(APP / "SteamOwnedLibrary.swift")
    assert "func installFromLuaTools(_ pkg: LuaAppPackage" in library, "SteamOwnedLibrary missing installFromLuaTools"
    assert "SteamToolsService.shared.depotOverrides" in library, "SteamOwnedLibrary missing depotOverrides call"
    assert "SteamToolsService.shared.writeSteamSettings" in library, "SteamOwnedLibrary missing writeSteamSettings call"

    add_game = read(APP / "BCDAddGame.swift")
    assert "BCDSteamToolsView" in add_game, "BCDAddGame missing BCDSteamToolsView sheet"
    assert "supportsSteamTools" in add_game, "BCDAddGame missing supportsSteamTools"

    add_live = read(APP / "BCDAddGameLive.swift")
    assert "func importSteamTools(urls: [URL])" in add_live, "BCDAddGameLive missing importSteamTools"
    assert "func installSteamTools(appID: UInt32)" in add_live, "BCDAddGameLive missing installSteamTools"


SWIFT_DRIVER = r'''
import Foundation

let sample = """
-- SteamTools sample
addappid(1245620)
addappid(1245621, 1, "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff")
addappid(1245622) -- DLC
setManifestid(1245620, 1245621, "9876543210987654321", 1024)
--[[ block comment
addappid(999999)
]]
"""

let pkg = try LuaManifestParser.parse(sample, defaultName: "Elden Ring")
assert(pkg.baseAppID == 1245620)
assert(pkg.dlcAppIDs == [1245622])
assert(pkg.depots.count == 1)
let depot = pkg.depots[1245621]!
assert(depot.manifestGID == 9876543210987654321)
assert(depot.size == 1024)
assert(depot.keyData?.count == 32)

let parsed = LuaManifestParser.parseManifestFilename("1245621_9876543210987654321.manifest")
assert(parsed?.depotID == 1245621)
assert(parsed?.manifestGID == 9876543210987654321)
print("swift-ok")
'''


def check_swift() -> None:
    swiftc = shutil.which("swiftc")
    if not swiftc:
        return
    parser_src = APP / "BCDSteamTools" / "LuaManifestParser.swift"
    with tempfile.TemporaryDirectory() as tmp:
        driver = pathlib.Path(tmp) / "main.swift"
        exe = pathlib.Path(tmp) / "check"
        driver.write_text(SWIFT_DRIVER, encoding="utf-8")
        res = subprocess.run([swiftc, str(parser_src), str(driver), "-o", str(exe)], capture_output=True, text=True)
        if res.returncode != 0:
            raise AssertionError(f"swiftc failed:\n{res.stderr}")
        run = subprocess.run([str(exe)], capture_output=True, text=True, check=True)
        assert "swift-ok" in run.stdout


def main() -> int:
    check_sources()
    check_swift()
    print("check-steamtools: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
