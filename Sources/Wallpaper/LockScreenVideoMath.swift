// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 Vijay A. Halolume (formerly HapticGlow): https://github.com/Halolume/Halolume
// Additional attribution terms under GPLv3 section 7(b): see NOTICE.md.
// Pure helpers for lock-screen video: reading which Desktop choice macOS uses, and turning frame luminance into backlight level.
// Foundation only, so Tools/lockscreen_video_tests.swift can compile this file on its own.
import Foundation

/// What the wallpaper store says the Desktop (and so the lock screen) shows.
struct DesktopChoice: Equatable, Sendable {
    var provider: String?
    var isAerial: Bool
    /// The aerial names one of our clips (its asset id is in the choice's configuration).
    var isOurs: Bool
    var assetID: String?
}

enum DesktopChoiceReader {
    typealias Dict = [String: Any]

    /// Reads (never writes) Index.plist data and classifies the Desktop choice of the all-Spaces default,
    /// falling back to the system default. `ourIDs` are the asset ids of our installed clips (any case).
    static func classify(indexData: Data, ourIDs: Set<String>) -> DesktopChoice? {
        var fmt = PropertyListSerialization.PropertyListFormat.binary
        guard let root = (try? PropertyListSerialization.propertyList(from: indexData, options: [], format: &fmt)) as? Dict else { return nil }
        return classify(root: root, ourIDs: ourIDs)
    }

    static func classify(root: Dict, ourIDs: Set<String>) -> DesktopChoice? {
        for top in ["AllSpacesAndDisplays", "SystemDefault"] {
            guard let desktop = (root[top] as? Dict)?["Desktop"] as? Dict,
                  let content = desktop["Content"] as? Dict,
                  let choice = (content["Choices"] as? [Dict])?.first else { continue }
            return classify(choice: choice, ourIDs: ourIDs)
        }
        return nil
    }

    static func classify(choice: Dict, ourIDs: Set<String>) -> DesktopChoice {
        let provider = choice["Provider"] as? String
        let aerial = isAerialProvider(provider)
        var id: String?
        if aerial {
            var strings: [String] = []
            collect(choice["Configuration"], into: &strings)
            collect(choice["Files"], into: &strings)
            id = ourIDs.first { o in strings.contains { $0.lowercased().contains(o.lowercased()) } }
        }
        return DesktopChoice(provider: provider, isAerial: aerial, isOurs: id != nil, assetID: id)
    }

    static func isAerialProvider(_ p: String?) -> Bool { (p ?? "").lowercased().contains("aerial") }

    /// The Desktop choice one display shows in a given Space, which is what its lock screen shows:
    /// that Space's entry for the display, then the Space's default, then the display's own entry, then the all-Spaces default.
    static func classify(root: Dict, display: String, space: String?, ourIDs: Set<String>) -> DesktopChoice? {
        var nodes: [Dict?] = []
        if let space, let s = lookup(root["Spaces"] as? Dict, space) as? Dict {
            nodes.append(lookup(s["Displays"] as? Dict, display) as? Dict)
            nodes.append(s["Default"] as? Dict)
        }
        nodes.append(lookup(root["Displays"] as? Dict, display) as? Dict)
        for case let node? in nodes {
            if let choice = (((node["Desktop"] as? Dict)?["Content"] as? Dict)?["Choices"] as? [Dict])?.first {
                return classify(choice: choice, ourIDs: ourIDs)
            }
        }
        return classify(root: root, ourIDs: ourIDs)
    }

    /// Current Space per display, from com.apple.spaces SpacesDisplayConfiguration › Management Data › Monitors.
    /// Keys are upper-case display UUIDs; the monitor named "Main" is `mainDisplay`.
    static func currentSpaces(monitors: [Dict], mainDisplay: String) -> [String: String] {
        var out: [String: String] = [:]
        for m in monitors {
            guard let id = m["Display Identifier"] as? String,
                  let space = (m["Current Space"] as? Dict)?["uuid"] as? String, !space.isEmpty else { continue }
            out[(id == "Main" ? mainDisplay : id).uppercased()] = space
        }
        return out
    }

    private static func lookup(_ d: Dict?, _ key: String) -> Any? {
        d?.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    /// Every string inside a value; a Data value is tried as a nested property list (Configuration usually is one).
    private static func collect(_ v: Any?, into out: inout [String], depth: Int = 0) {
        guard depth < 8, let v else { return }
        switch v {
        case let s as String: out.append(s)
        case let d as Data:
            if let o = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) { collect(o, into: &out, depth: depth + 1) }
            else if let s = String(data: d, encoding: .utf8) { out.append(s) }
        case let d as Dict: for x in d.values { collect(x, into: &out, depth: depth + 1) }
        case let a as [Any]: for x in a { collect(x, into: &out, depth: depth + 1) }
        default: break
        }
    }
}

/// Frame luminance to keyboard backlight.
enum VideoLuma {
    /// Mean Rec.709 luma (0...1) of a tightly packed RGBA8 (or BGRA8 with `bgra`) buffer. Values are gamma-encoded, as stored.
    static func meanLuma(rgba: UnsafeBufferPointer<UInt8>, bgra: Bool = false) -> Float {
        let n = rgba.count / 4
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<n {
            let r = Float(rgba[i * 4 + (bgra ? 2 : 0)]), g = Float(rgba[i * 4 + 1]), b = Float(rgba[i * 4 + (bgra ? 0 : 2)])
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return sum / Float(n) / 255
    }

    /// Perceived backlight level for a frame: a black frame is off, anything else lies between `floor` and `ceiling`.
    static func level(forLuma l: Float, floor: Float = 0.12, ceiling: Float = 1) -> Float {
        let x = min(max(l, 0), 1)
        if x < 0.01 { return 0 }
        return floor + (max(ceiling, floor) - floor) * x
    }

    /// One-pole follower with a fast attack and a slower release, stable for any `dt`.
    static func smooth(_ cur: Float, toward target: Float, dt: Double, attack: Double = 0.12, release: Double = 0.5) -> Float {
        let tau = target > cur ? attack : release
        return cur + (target - cur) * Float(1 - exp(-max(dt, 0) / max(tau, 1e-3)))
    }

    /// Sampling period: 15 Hz, 8 Hz on battery saver.
    static func interval(saver: Bool) -> Double { saver ? 1.0 / 8 : 1.0 / 15 }
}

enum LockScreenPassthrough {
    /// A video can be copied into the lock-screen loop without re-encoding when the export would not change a pixel:
    /// HEVC, already 3840x2160 and upright, filled (fill of a 16:9 4K frame into the 4K canvas is the identity for any
    /// screen shape), at a normal frame rate.
    /// `rec709`: the track is tagged Rec.709 (primaries, transfer and matrix). The lock screen shows an untagged clip
    /// as black, so untagged video is encoded (the encoder tags it).
    static func eligible(fill: Bool, width: Double, height: Double, upright: Bool, hevc: Bool, rec709: Bool, fps: Double) -> Bool {
        fill && upright && hevc && rec709 && width == 3840 && height == 2160 && fps >= 23.5 && fps <= 60.5
    }
}
