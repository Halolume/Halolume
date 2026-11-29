// Run (see build.sh for the VFS overlay flags needed on Command Line Tools):
//   swiftc -parse-as-library Sources/Wallpaper/LockScreenVideoMath.swift Sources/Wallpaper/LockScreenCatalog.swift Sources/Wallpaper/WallpaperMath.swift Tools/lockscreen_video_tests.swift -o build/lsv && build/lsv
import Foundation

@main struct LockScreenVideoTests {
    nonisolated(unsafe) static var failed = 0
    static func check(_ c: Bool, _ m: String) { if !c { failed += 1; print("FAIL: \(m)") } }

    static func index(_ provider: String, _ conf: Data?) -> Data {
        var ch: [String: Any] = ["Provider": provider]
        if let conf { ch["Configuration"] = conf }
        let root: [String: Any] = ["AllSpacesAndDisplays": ["Desktop": ["Content": ["Choices": [ch]]]]]
        return try! PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }
    static func plist(_ d: [String: Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0) }

    static func main() {
        let white: [UInt8] = [255, 255, 255, 255, 255, 255, 255, 255]
        check(white.withUnsafeBufferPointer { abs(VideoLuma.meanLuma(rgba: $0) - 1) < 1e-4 }, "white luma")
        let red: [UInt8] = [255, 0, 0, 255]
        check(red.withUnsafeBufferPointer { abs(VideoLuma.meanLuma(rgba: $0) - 0.2126) < 1e-4 }, "red luma RGBA")
        check(red.withUnsafeBufferPointer { abs(VideoLuma.meanLuma(rgba: $0, bgra: true) - 0.0722) < 1e-4 }, "red as BGRA is blue")
        check(VideoLuma.level(forLuma: 0) == 0, "black is off")
        check(VideoLuma.level(forLuma: 0.02) >= 0.12, "floor")
        check(abs(VideoLuma.level(forLuma: 1) - 1) < 1e-6, "white is full")
        var s: Float = 0
        for _ in 0..<200 { s = VideoLuma.smooth(s, toward: 1, dt: 0.02) }
        check(s > 0.99, "attack converges")
        check(VideoLuma.smooth(0, toward: 1, dt: 0.05) > 1 - VideoLuma.smooth(1, toward: 0, dt: 0.05), "release slower than attack")
        check(VideoLuma.interval(saver: true) > VideoLuma.interval(saver: false), "saver slower")

        let ours = "6C0E4A1B-0000-5000-8000-000000000001"
        let a = DesktopChoiceReader.classify(indexData: index("com.apple.wallpaper.choice.aerials", plist(["assetID": ours.lowercased()])), ourIDs: [ours])
        check(a?.isAerial == true && a?.isOurs == true && a?.assetID == ours, "our aerial")
        let b = DesktopChoiceReader.classify(indexData: index("com.apple.wallpaper.choice.aerials", plist(["assetID": "ZZZ"])), ourIDs: [ours])
        check(b?.isAerial == true && b?.isOurs == false, "apple aerial")
        let c = DesktopChoiceReader.classify(indexData: index("com.apple.wallpaper.choice.image", nil), ourIDs: [ours])
        check(c?.isAerial == false && c?.isOurs == false, "image")
        check(DesktopChoiceReader.classify(indexData: Data([1, 2, 3]), ourIDs: []) == nil, "garbage")

        // Lock screen follows the live wallpaper when the Halolume group (or the live entry) is the Desktop choice.
        let group = [LockScreenCatalog.categoryID, LockScreenCatalog.subcategoryID, LockScreenCatalog.liveAssetID]
        let g = DesktopChoiceReader.classify(indexData: index("com.apple.wallpaper.choice.aerials", plist(["assetID": LockScreenCatalog.subcategoryID.lowercased()])), ourIDs: Set([ours] + group))
        check(g?.isOurs == true && LockScreenCatalog.followsLive(choiceID: g?.assetID), "group choice follows live")
        check(LockScreenCatalog.followsLive(choiceID: LockScreenCatalog.liveAssetID.lowercased()), "live entry follows")
        check(!LockScreenCatalog.followsLive(choiceID: ours) && !LockScreenCatalog.followsLive(choiceID: nil), "single clip does not follow")
        check(LockScreenCatalog.liveAssetID == LockScreenCatalog.assetID(for: "halolume.live"), "live id stable")

        // Passthrough only when re-encoding would not change a pixel.
        check(LockScreenPassthrough.eligible(fill: true, width: 3840, height: 2160, upright: true, hevc: true, rec709: true, fps: 30), "4K HEVC fill copies")
        check(!LockScreenPassthrough.eligible(fill: false, width: 3840, height: 2160, upright: true, hevc: true, rec709: true, fps: 30), "fit mode re-encodes")
        check(!LockScreenPassthrough.eligible(fill: true, width: 1920, height: 1080, upright: true, hevc: true, rec709: true, fps: 30), "1080p re-encodes")
        check(!LockScreenPassthrough.eligible(fill: true, width: 3840, height: 2160, upright: true, hevc: false, rec709: true, fps: 30), "H.264 re-encodes")
        check(!LockScreenPassthrough.eligible(fill: true, width: 3840, height: 2160, upright: false, hevc: true, rec709: true, fps: 30), "rotated re-encodes")
        check(!LockScreenPassthrough.eligible(fill: true, width: 3840, height: 2160, upright: true, hevc: true, rec709: true, fps: 120), "120 fps re-encodes")
        check(!LockScreenPassthrough.eligible(fill: true, width: 3840, height: 2160, upright: true, hevc: true, rec709: false, fps: 30), "untagged colour re-encodes")

        // Each screen gets the rendering closest to its shape.
        let sizes = [CGSize(width: 3840, height: 2160), CGSize(width: 3600, height: 2338)]
        check(WallpaperVariantPicker.bestIndex(sizes: sizes, screen: CGSize(width: 3024, height: 1964)) == 1, "MacBook panel picks the Mac cut")
        check(WallpaperVariantPicker.bestIndex(sizes: sizes, screen: CGSize(width: 3840, height: 2160)) == 0, "4K display picks 16:9")
        check(WallpaperVariantPicker.bestIndex(sizes: sizes, screen: CGSize(width: 5120, height: 1440)) == 0, "ultrawide picks the wider one")
        check(WallpaperVariantPicker.bestIndex(sizes: [sizes[0]], screen: CGSize(width: 3024, height: 1964)) == 0, "single rendering")
        check(WallpaperVariantPicker.bestIndex(sizes: sizes, screen: .zero) == 0, "unknown screen keeps the main one")

        // Pixel-art fit covers the screen; whole-number scale only when it crops at most 1% more.
        check(WallpaperLayout.pixelArtScale(content: CGSize(width: 640, height: 360), screenPixels: CGSize(width: 3840, height: 2160)) == 6, "640x360 on 4K is 6x")
        let k = WallpaperLayout.pixelArtScale(content: CGSize(width: 640, height: 360), screenPixels: CGSize(width: 3600, height: 2338))
        check(abs(k - 2338.0 / 360) < 1e-9, "MacBook screen uses fill scale, got \(k)")
        let r = WallpaperLayout.rect(fit: .pixelArt, content: CGSize(width: 640, height: 360), bounds: CGSize(width: 1800, height: 1169), backing: 2)
        check(r.minX <= 0 && r.minY <= 0 && r.maxX >= 1800 && r.maxY >= 1169, "pixel art covers screen, got \(r)")
        // Per display: the current Space's entry wins (the Dell showed a still there while the Mac played the clip).
        func desk(_ provider: String, _ conf: Data?) -> [String: Any] {
            var ch: [String: Any] = ["Provider": provider]; if let conf { ch["Configuration"] = conf }
            return ["Desktop": ["Content": ["Choices": [ch]]]]
        }
        let aer = desk("com.apple.wallpaper.choice.aerials", plist(["assetID": ours]))
        let img = desk("com.apple.wallpaper.choice.image", nil)
        let store: [String: Any] = [
            "SystemDefault": aer,
            "Displays": ["DELL-0001": aer, "MAC-0001": img],
            "Spaces": ["S1": ["Displays": ["mac-0001": aer]], "S2": ["Displays": ["DELL-0001": img]], "S3": ["Default": img]],
        ]
        check(DesktopChoiceReader.classify(root: store, display: "MAC-0001", space: "S1", ourIDs: [ours])?.isOurs == true, "space entry, any case")
        check(DesktopChoiceReader.classify(root: store, display: "DELL-0001", space: "S2", ourIDs: [ours])?.isAerial == false, "space still wins over display aerial")
        check(DesktopChoiceReader.classify(root: store, display: "DELL-0001", space: "S3", ourIDs: [ours])?.isAerial == false, "space default")
        check(DesktopChoiceReader.classify(root: store, display: "DELL-0001", space: "gone", ourIDs: [ours])?.isOurs == true, "unknown space falls back to display")
        check(DesktopChoiceReader.classify(root: store, display: "OTHER", space: nil, ourIDs: [ours])?.isOurs == true, "falls back to system default")
        let mon: [[String: Any]] = [["Display Identifier": "Main", "Current Space": ["uuid": "S1"]],
                                    ["Display Identifier": "dell-0001", "Current Space": ["uuid": "S2"]],
                                    ["Display Identifier": "OLD-0001"]]
        let cur = DesktopChoiceReader.currentSpaces(monitors: mon, mainDisplay: "mac-0001")
        check(cur == ["MAC-0001": "S1", "DELL-0001": "S2"], "current spaces, got \(cur)")
        print(failed == 0 ? "all passed" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
