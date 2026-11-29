// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 Vijay A. Halolume (formerly HapticGlow): https://github.com/Halolume/Halolume
// Additional attribution terms under GPLv3 section 7(b): see NOTICE.md.
// One-time move of the app's data folders from the HapticGlow names to the Halolume names.
import Foundation

enum LegacyMigration {
    /// Moves `<base>/HapticGlow` to `<base>/Halolume` for each base, then leaves a symlink at the old path
    /// so stored file URLs (and the current desktop picture) keep resolving. Returns one line per action taken.
    /// Does nothing when the new folder already exists or the old one is missing or is not a real directory.
    @discardableResult
    static func run(applicationSupport: URL, logs: URL) -> [String] {
        migrate(base: applicationSupport) + migrate(base: logs)
    }

    static func migrate(base: URL) -> [String] {
        let fm = FileManager.default
        let old = base.appendingPathComponent("HapticGlow", isDirectory: true)
        let new = base.appendingPathComponent("Halolume", isDirectory: true)
        let oldType = (try? fm.attributesOfItem(atPath: old.path))?[.type] as? FileAttributeType
        guard oldType == .typeDirectory else { return [] }   // missing, or already a symlink
        // attributesOfItem does not follow symlinks, so a dangling link at `new` still counts as existing.
        if (try? fm.attributesOfItem(atPath: new.path)) != nil {
            return ["both \(old.path) and \(new.path) exist; left as they are"]
        }
        do {
            try fm.moveItem(at: old, to: new)
        } catch {
            return ["could not move \(old.path) to \(new.path): \(error.localizedDescription)"]
        }
        do {
            try fm.createSymbolicLink(atPath: old.path, withDestinationPath: new.path)
            return ["moved \(old.path) to \(new.path), symlink left at the old path"]
        } catch {
            return ["moved \(old.path) to \(new.path); symlink failed: \(error.localizedDescription)"]
        }
    }

    /// Runs against the real Library folders. Call first thing at launch, before anything reads those paths.
    static func runAtLaunch() {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let notes = run(applicationSupport: lib.appendingPathComponent("Application Support", isDirectory: true),
                        logs: lib.appendingPathComponent("Logs", isDirectory: true))
        for n in notes { Log.write("[migrate] \(n)") }
    }
}
