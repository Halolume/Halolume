// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 Vijay A. Halolume (formerly HapticGlow): https://github.com/Halolume/Halolume
// Run (see build.sh for the VFS overlay flags needed on Command Line Tools):
//   swiftc -parse-as-library -vfsoverlay build/overlay.yaml -Xcc -ivfsoverlay -Xcc build/overlay.yaml \
//     -target arm64-apple-macos26.0 Sources/App/LegacyMigration.swift Tools/legacy_migration_tests.swift \
//     -o build/lmt && build/lmt
// Only touches temp directories.
import Foundation

enum Log { static func write(_ s: String) { print(s) } }

@main struct LegacyMigrationTests {
    nonisolated(unsafe) static var failed = 0
    static func check(_ c: Bool, _ m: String) { if !c { failed += 1; print("FAIL: \(m)") } }

    static func main() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("legacy-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let support = tmp.appendingPathComponent("Application Support", isDirectory: true)
        let logs = tmp.appendingPathComponent("Logs", isDirectory: true)
        for d in [support, logs] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        func link(_ u: URL) -> String? { try? fm.destinationOfSymbolicLink(atPath: u.path) }

        // 1. Old exists, new missing: moved, symlink left, contents reachable through both paths.
        let oldWall = support.appendingPathComponent("HapticGlow/Wallpapers", isDirectory: true)
        try fm.createDirectory(at: oldWall, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: oldWall.appendingPathComponent("a.mp4"))
        try fm.createDirectory(at: logs.appendingPathComponent("HapticGlow"), withIntermediateDirectories: true)
        try Data("log".utf8).write(to: logs.appendingPathComponent("HapticGlow/hapticglow.log"))
        let notes = LegacyMigration.run(applicationSupport: support, logs: logs)
        check(notes.count == 2, "two actions, got \(notes)")
        check(fm.fileExists(atPath: support.appendingPathComponent("Halolume/Wallpapers/a.mp4").path), "moved file present")
        check(fm.fileExists(atPath: support.appendingPathComponent("HapticGlow/Wallpapers/a.mp4").path), "old path resolves via symlink")
        check(link(support.appendingPathComponent("HapticGlow")) == support.appendingPathComponent("Halolume").path, "symlink target")
        check(fm.fileExists(atPath: logs.appendingPathComponent("Halolume/hapticglow.log").path), "log moved")
        check(link(logs.appendingPathComponent("HapticGlow")) != nil, "log symlink")

        // 2. Second run is a no-op (old is a symlink now).
        check(LegacyMigration.run(applicationSupport: support, logs: logs).isEmpty, "idempotent")

        // 3. Both real directories: left alone, logged.
        let s2 = tmp.appendingPathComponent("s2", isDirectory: true)
        try fm.createDirectory(at: s2.appendingPathComponent("HapticGlow"), withIntermediateDirectories: true)
        try fm.createDirectory(at: s2.appendingPathComponent("Halolume"), withIntermediateDirectories: true)
        let n3 = LegacyMigration.migrate(base: s2)
        check(n3.count == 1 && n3[0].contains("left as they are"), "both exist logged: \(n3)")
        check(link(s2.appendingPathComponent("HapticGlow")) == nil, "old untouched, still a real directory")

        // 4. Nothing there: no-op, nothing created.
        let s4 = tmp.appendingPathComponent("s4", isDirectory: true)
        try fm.createDirectory(at: s4, withIntermediateDirectories: true)
        check(LegacyMigration.migrate(base: s4).isEmpty, "empty base no-op")
        check(!fm.fileExists(atPath: s4.appendingPathComponent("Halolume").path), "nothing created")

        print(failed == 0 ? "OK" : "\(failed) failure(s)")
        exit(failed == 0 ? 0 : 1)
    }
}
