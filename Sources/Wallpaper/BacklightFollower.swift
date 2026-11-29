// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 Vijay A. Halolume (formerly HapticGlow): https://github.com/Halolume/Halolume
// Additional attribution terms under GPLv3 section 7(b): see NOTICE.md.
// "Backlight follows video": keyboard brightness tracks the mean luminance of the wallpaper.
// Unlocked: samples the frame the engine shows. Locked: the lock screen plays the Aerial clip in another process,
// so a low-res proxy of the same media is decoded here and looped from the moment the screen locks.
import AppKit
import AVFoundation
import ImageIO

/// Decodes a tiny copy of an item's media in real time and publishes the mean luma of the frame due now.
final class LockProxy: @unchecked Sendable {
    private let info: WallpaperInfo
    private let mediaURL: URL
    private let latestBox = Locked<Float?>(nil)
    private var task: Task<Void, Never>?

    init(info: WallpaperInfo, mediaURL: URL) { self.info = info; self.mediaURL = mediaURL }

    var latest: Float? { latestBox.get() }

    func start() {
        guard task == nil else { return }
        let info = info, url = mediaURL, box = latestBox
        task = Task.detached(priority: .utility) {
            switch info.kind {
            case .image:
                if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64,
                    kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) { box.set(FrameLuma.luma(of: img)) }
            case .animatedImage:
                await Self.runAnimated(url: url, box: box)
            case .video:
                await Self.runVideo(url: url, box: box)
            }
        }
    }

    func stop() { task?.cancel(); task = nil; latestBox.set(nil) }

    private static func pace() -> Duration { .seconds(VideoLuma.interval(saver: PowerState.shared.saver)) }

    private static func runAnimated(url: URL, box: Locked<Float?>) async {
        guard let seq = FrameSequence.shared(url: url, screenMaxPixel: 64), seq.count > 0 else { return }
        seq.acquire(); defer { seq.release() }
        let t0 = ContinuousClock.now
        while !Task.isCancelled {
            let t = (ContinuousClock.now - t0).seconds
            if let img = seq.frame(AnimationTiming.frameIndex(at: t, delays: seq.delays)) { box.set(FrameLuma.luma(of: img)) }
            try? await Task.sleep(for: pace())
        }
    }

    private static func runVideo(url: URL, box: Locked<Float?>) async {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let dur = try? await asset.load(.duration).seconds, dur > 0.1 else { return }
        func makeReader() -> (AVAssetReader, AVAssetReaderTrackOutput)? {
            guard let r = try? AVAssetReader(asset: asset) else { return nil }
            let o = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 36])
            o.alwaysCopiesSampleData = false
            guard r.canAdd(o) else { return nil }
            r.add(o)
            return r.startReading() ? (r, o) : nil
        }
        var reader = makeReader()
        var t0 = ContinuousClock.now
        var lastPos = 0.0
        while !Task.isCancelled, reader != nil {
            let elapsed = (ContinuousClock.now - t0).seconds
            let pos = elapsed.truncatingRemainder(dividingBy: dur)
            if pos < lastPos { reader?.0.cancelReading(); reader = makeReader(); t0 = ContinuousClock.now - .seconds(pos) }
            lastPos = pos
            if let out = reader?.1 {
                var pb: CVPixelBuffer?
                while let sb = out.copyNextSampleBuffer() {
                    if let b = CMSampleBufferGetImageBuffer(sb) { pb = b }
                    if CMSampleBufferGetPresentationTimeStamp(sb).seconds >= pos { break }
                }
                if let pb { box.set(FrameLuma.luma(of: pb)) }
            }
            try? await Task.sleep(for: pace())
        }
        reader?.0.cancelReading()
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

@MainActor
final class BacklightFollower {
    static let shared = BacklightFollower()

    enum Source: Equatable { case off, live, proxy(itemID: String) }

    private var source: Source = .off
    private var liveSample: (@MainActor () -> Float?)?
    private var proxy: LockProxy?
    private var timer: DispatchSourceTimer?
    private var timerSaver = false
    private var level: Float = 0
    private var lastTick = 0.0
    private var seeded = false

    private init() {}

    /// Chooses what drives the backlight. `.off` hands it back to the normal modes at once.
    func set(_ new: Source, item: WallpaperInfo? = nil, mediaURL: URL? = nil, liveSample: (@MainActor () -> Float?)? = nil) {
        self.liveSample = liveSample
        guard new != source else { return }
        proxy?.stop(); proxy = nil
        source = new
        seeded = false
        switch new {
        case .off:
            timer?.cancel(); timer = nil
            GlowEngine.shared.setVideoLevel(nil)
            Log.write("[wallpaper] backlight follow: off")
        case .live:
            startTimer()
            Log.write("[wallpaper] backlight follow: live frames")
        case .proxy:
            if let item, let mediaURL { let p = LockProxy(info: item, mediaURL: mediaURL); p.start(); proxy = p }
            startTimer()
            Log.write("[wallpaper] backlight follow: lock-screen proxy")
        }
    }

    /// Quit path: stop sampling and clear the override without touching the engine's lifecycle (QuitCoordinator hands the keyboard back).
    func shutdown() {
        proxy?.stop(); proxy = nil
        timer?.cancel(); timer = nil
        source = .off
        GlowEngine.shared.setVideoLevel(nil, stopIfIdle: false)
    }

    private func startTimer() {
        timer?.cancel()
        let saver = PowerState.shared.saver
        timerSaver = saver
        let t = DispatchSource.makeTimerSource(queue: .main)
        let iv = VideoLuma.interval(saver: saver)
        t.schedule(deadline: .now(), repeating: iv, leeway: .milliseconds(10))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        timer = t
        lastTick = ProcessInfo.processInfo.systemUptime
        t.resume()
    }

    private func tick() {
        guard AppModel.shared.isRunning else { return }
        if PowerState.shared.saver != timerSaver { startTimer(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - lastTick
        lastTick = now
        let luma: Float?
        switch source {
        case .off: return
        case .live: luma = liveSample?()
        case .proxy: luma = proxy?.latest
        }
        guard let luma else { return }
        let target = VideoLuma.level(forLuma: luma)
        if !seeded { level = target; seeded = true } else { level = VideoLuma.smooth(level, toward: target, dt: dt) }
        GlowEngine.shared.setVideoLevel(level)
    }
}
