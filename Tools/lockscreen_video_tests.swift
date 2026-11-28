// Run (see build.sh for the VFS overlay flags needed on Command Line Tools):
//   swiftc -parse-as-library Sources/Wallpaper/LockScreenVideoMath.swift Tools/lockscreen_video_tests.swift -o build/lsv && build/lsv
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
        print(failed == 0 ? "all passed" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
