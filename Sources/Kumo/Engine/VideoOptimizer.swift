import AppKit
import AVFoundation
import VideoToolbox

/// How large and how smooth the desktop video is. Decoding fewer pixels and frames is the
/// biggest energy saving for a live wallpaper, so Kumo makes a one-time copy that matches
/// the display instead of decoding a 4K file for a smaller screen.
enum VideoQuality: String, CaseIterable, Identifiable {
    case original, display, light
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: "Original file"
        case .display: "Match display (recommended)"
        case .light: "1080p (lightest)"
        }
    }
}

/// What to do on battery power.
enum BatteryMode: String, CaseIterable, Identifiable {
    case keep, light, pause
    var id: String { rawValue }
    var title: String {
        switch self {
        case .keep: "Keep the same quality"
        case .light: "Switch to 1080p at 24 fps"
        case .pause: "Pause the wallpaper"
        }
    }
}

extension Settings {
    static let videoQuality = "videoQuality"
    static let batteryMode = "batteryMode"
}

struct VideoSpec: Equatable {
    /// The pixel size the video has to cover (the screen it fills), or nil to keep the source size.
    var target: PixelSize?
    /// Frame rate, or 0 to keep the source rate.
    var fps: Int

    struct PixelSize: Equatable { var width: Int; var height: Int }

    var isOriginal: Bool { target == nil && fps == 0 }

    func key(for id: String) -> String { "\(id)-\(target.map { "\($0.width)x\($0.height)" } ?? "0x0")-\(fps)fps" }

    @MainActor
    static func current(onBattery: Bool) -> VideoSpec {
        let d = UserDefaults.standard
        let cap = d.integer(forKey: Settings.frameRate)
        let battery = BatteryMode(rawValue: d.string(forKey: Settings.batteryMode) ?? "") ?? .keep
        var quality = VideoQuality(rawValue: d.string(forKey: Settings.videoQuality) ?? "") ?? .display
        if onBattery && battery == .light { quality = .light }
        switch quality {
        case .original:
            return VideoSpec(target: nil, fps: cap)
        case .display:
            return VideoSpec(target: displayPixels, fps: cap)
        case .light:
            return VideoSpec(target: PixelSize(width: 1920, height: 1200), fps: cap == 0 ? 24 : min(cap, 24))
        }
    }

    /// The largest connected display, in pixels (width and height separately, so a 16:9 video
    /// still covers a taller 16:10 screen without being upscaled).
    @MainActor
    static var displayPixels: PixelSize {
        let screens = NSScreen.screens
        let w = screens.map { $0.frame.width * $0.backingScaleFactor }.max() ?? 2560
        let h = screens.map { $0.frame.height * $0.backingScaleFactor }.max() ?? 1600
        return PixelSize(width: Int(w / 2) * 2, height: Int(h / 2) * 2)
    }
}

/// Runs heavy video exports one at a time. Applying a wallpaper can start two (the desktop copy
/// and the lock screen Aerial); running them together saturates the media engine and makes the
/// whole Mac stutter.
actor ExportGate {
    static let shared = ExportGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

extension AVAssetExportSession {
    func exportOneAtATime(to url: URL, as type: AVFileType) async throws {
        await ExportGate.shared.acquire()
        do {
            try await export(to: url, as: type)
        } catch {
            await ExportGate.shared.release()
            throw error
        }
        await ExportGate.shared.release()
    }
}

@MainActor
enum VideoOptimizer {
    nonisolated static let dir: URL = {
        let d = Library.baseDir.appendingPathComponent("Optimized", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// Sources that already match a spec, so no copy is needed.
    private static var unchanged: Set<String> = []
    private static var running: Set<String> = []

    static func cachedURL(_ wp: Wallpaper, _ spec: VideoSpec) -> URL {
        dir.appendingPathComponent(spec.key(for: wp.id) + ".mov")
    }

    /// The file to play right now: the optimized copy if it's ready, otherwise the original.
    static func playableURL(_ wp: Wallpaper, _ spec: VideoSpec) -> (url: URL, optimized: Bool)? {
        guard let original = wp.fileURL else { return nil }
        guard !spec.isOriginal else { return (original, false) }
        let cached = cachedURL(wp, spec)
        if FileManager.default.fileExists(atPath: cached.path) { return (cached, true) }
        return (original, false)
    }

    /// True when `spec` calls for a copy that hasn't been made (or ruled out) yet.
    static func needsCopy(_ wp: Wallpaper, _ spec: VideoSpec) -> Bool {
        guard case .video = wp.source, !spec.isOriginal else { return false }
        let key = spec.key(for: wp.id)
        return !unchanged.contains(key) && !FileManager.default.fileExists(atPath: cachedURL(wp, spec).path)
    }

    /// Makes the optimized copy in the background and calls `done(true)` once it can be played.
    static func prepare(_ wp: Wallpaper, _ spec: VideoSpec, done: @escaping @MainActor (Bool) -> Void) {
        let key = spec.key(for: wp.id)
        guard needsCopy(wp, spec), !running.contains(key), let source = wp.fileURL else { return }
        running.insert(key)
        let out = cachedURL(wp, spec)
        Task {
            let result = await transcode(source, to: out, spec: spec)
            running.remove(key)
            switch result {
            case .made: done(true)
            case .unchanged: unchanged.insert(key); done(false)
            case .failed: unchanged.insert(key); done(false) // keep playing the original
            }
        }
    }

    private enum Result { case made, unchanged, failed }

    private nonisolated static func transcode(_ source: URL, to out: URL, spec: VideoSpec) async -> Result {
        let asset = AVURLAsset(url: source)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return .failed }
            let natural = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let rate = try await track.load(.nominalFrameRate)
            let duration = try await asset.load(.duration)
            let size = natural.applying(transform)
            let srcW = abs(size.width), srcH = abs(size.height)

            // Big enough to fill the screen (cover, not fit), never larger than the source.
            let scale = spec.target.map { min(1, max(CGFloat($0.width) / srcW, CGFloat($0.height) / srcH)) } ?? 1
            let fps = spec.fps > 0 && Float(spec.fps) < rate - 0.5 ? spec.fps : 0
            // A small shrink isn't worth a second round of compression.
            if scale > 0.9 && fps == 0 { return .unchanged }

            let render = CGSize(width: (srcW * scale / 2).rounded() * 2, height: (srcH * scale / 2).rounded() * 2)
            let composition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
            composition.renderSize = render
            if fps > 0 {
                composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
                composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            }
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            layer.setTransform(transform.concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
            instruction.layerInstructions = [layer]
            composition.instructions = [instruction]

            // HEVC is smaller and lighter to decode, but only with a hardware decoder. Older Intel
            // Macs decode it on the CPU, which stutters at 4K, so they get H.264 instead.
            let preset = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
                ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
            guard let export = AVAssetExportSession(asset: asset, presetName: preset) else {
                return .failed
            }
            export.videoComposition = composition
            let temp = out.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mov")
            try await export.exportOneAtATime(to: temp, as: .mov)
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.moveItem(at: temp, to: out)
            return .made
        } catch {
            return .failed
        }
    }

    /// Deletes copies of wallpapers that are no longer in the library.
    static func prune() {
        let ids = Set(Library.shared.all.map(\.id))
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            // Files are named "<wallpaper id>-<width>x<height>-<fps>fps.mov". Older builds
            // used "<id>-<width>w-<fps>fps.mov", sized by width alone: drop those too.
            let name = file.deletingPathExtension().lastPathComponent
            let parts = name.components(separatedBy: "-")
            let id = parts.count > 2 ? parts.dropLast(2).joined(separator: "-") : name
            let current = parts.count > 2 && parts[parts.count - 2].contains("x")
            if !ids.contains(id) || !current { try? FileManager.default.removeItem(at: file) }
        }
    }

    static func clearAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        files.forEach { try? FileManager.default.removeItem(at: $0) }
        unchanged.removeAll()
    }

    static var size: Int64 { Library.folderSize(dir) }
}

/// One player for every display: the video is decoded once however many screens show it.
@MainActor
final class SharedVideo {
    let player = AVQueuePlayer()
    let url: URL
    private var looper: AVPlayerLooper?
    private var wantsPlaying = false

    /// `capFPS` is only used when playing an original file with a frame rate set
    /// (optimized copies already have the rate baked in).
    init(url: URL, capFPS: Int, startAt: CMTime? = nil) {
        self.url = url
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        applyLiveSettings()
        Task { await start(capFPS: capFPS, startAt: startAt) }
    }

    private func start(capFPS: Int, startAt: CMTime?) async {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        if capFPS > 0, let composition = try? await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset) {
            composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(capFPS))
            composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            item.videoComposition = composition
        }
        looper = AVPlayerLooper(player: player, templateItem: item)
        if let startAt, startAt.seconds > 0 {
            await player.seek(to: startAt, toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 10))
        }
        if wantsPlaying { player.play() }
    }

    var currentTime: CMTime { player.currentTime() }

    func setPlaying(_ playing: Bool) {
        guard playing != wantsPlaying else { return }
        wantsPlaying = playing
        guard looper != nil else { return }
        if playing { player.play() } else { player.pause() }
    }

    func applyLiveSettings() {
        let d = UserDefaults.standard
        player.isMuted = !d.bool(forKey: Settings.sound)
        player.volume = Float(d.double(forKey: Settings.volume))
        player.defaultRate = Float(max(0.25, d.double(forKey: Settings.speed)))
        if wantsPlaying && looper != nil { player.rate = player.defaultRate }
    }

    func stop() {
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }
}
