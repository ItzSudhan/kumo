import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI

/// Shared play/pause signal for whatever is drawing on one desktop window.
@MainActor
final class PlaybackState: ObservableObject {
    @Published var paused = false
}

enum Settings {
    // Wallpaper
    static let speed = "speed"
    static let frameRate = "videoFrameRate" // 0 = the video's own rate
    static let scaling = "scaling"
    static let dim = "dimAmount"
    static let sound = "soundEnabled"
    static let volume = "volume"
    static let displays = "displayMode"
    // Performance
    static let pauseOnBattery = "pauseOnBattery"
    static let pauseWhenCovered = "pauseWhenCovered"
    static let playOnShowDesktop = "playOnShowDesktop"
    static let pauseOnLowPower = "pauseOnLowPower"
    static let pauseWhenAway = "pauseWhenAway"
    static let awayMinutes = "awayMinutes"
    static let hoverPreviews = "hoverPreviews"
    // Lock screen
    static let syncSystemWallpaper = "syncSystemWallpaper"
    static let nativeLockScreen = "nativeLockScreen"
    // Rotation
    static let rotateMinutes = "rotateMinutes"
    static let rotateSource = "rotateSource"
    // Downloads
    static let autoSetAfterDownload = "autoSetAfterDownload"
    // General
    static let showDockIcon = "showDockIcon"
    static let openWindowAtLaunch = "openWindowAtLaunch"
    // State
    static let currentID = "currentWallpaperID"

    static func registerDefaults() {
        let d = UserDefaults.standard
        // Kumo 1.0 had a single "fill the screen" switch.
        if d.object(forKey: scaling) == nil, let fill = d.object(forKey: "videoFill") as? Bool {
            d.set(fill ? Scaling.fill.rawValue : Scaling.fit.rawValue, forKey: scaling)
        }
        d.register(defaults: [
            speed: 1.0,
            frameRate: 0,
            scaling: Scaling.fill.rawValue,
            dim: 0.0,
            sound: false,
            volume: 0.5,
            displays: DisplayMode.all.rawValue,
            pauseOnBattery: false,
            pauseWhenCovered: true,
            playOnShowDesktop: true,
            pauseOnLowPower: true,
            pauseWhenAway: true,
            awayMinutes: 5,
            hoverPreviews: true,
            syncSystemWallpaper: true,
            nativeLockScreen: true,
            rotateMinutes: 0,
            rotateSource: RotateSource.all.rawValue,
            autoSetAfterDownload: true,
            showDockIcon: false,
            openWindowAtLaunch: true,
        ])
        registerWidgetDefaults()
        // Kumo 1.2 had a single "pause on battery" switch.
        if d.object(forKey: batteryMode) == nil, d.bool(forKey: pauseOnBattery) {
            d.set(BatteryMode.pause.rawValue, forKey: batteryMode)
        }
        // Before 1.4.1, "1080p at 24 fps on battery" was the default and it's why laptops showed
        // soft wallpapers. Move everyone back to full quality once; they can still pick it again.
        if !d.bool(forKey: "migratedBatteryQuality142") {
            if d.string(forKey: batteryMode) == BatteryMode.light.rawValue { d.removeObject(forKey: batteryMode) }
            d.set(true, forKey: "migratedBatteryQuality142")
        }
        d.register(defaults: [
            videoQuality: VideoQuality.display.rawValue,
            batteryMode: BatteryMode.keep.rawValue,
        ])
    }

    static var currentScaling: Scaling {
        Scaling(rawValue: UserDefaults.standard.string(forKey: scaling) ?? "") ?? .fill
    }
}

enum Scaling: String, CaseIterable, Identifiable {
    case fill, fit, stretch
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fill: "Fill screen"
        case .fit: "Fit (letterbox)"
        case .stretch: "Stretch"
        }
    }
    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fill: .resizeAspectFill
        case .fit: .resizeAspect
        case .stretch: .resize
        }
    }
    var contentsGravity: CALayerContentsGravity {
        switch self {
        case .fill: .resizeAspectFill
        case .fit: .resizeAspect
        case .stretch: .resize
        }
    }
}

enum DisplayMode: String, CaseIterable, Identifiable {
    case all, main
    var id: String { rawValue }
    var title: String { self == .all ? "All displays" : "Main display only" }
}

enum RotateSource: String, CaseIterable, Identifiable {
    case all, favorites
    var id: String { rawValue }
    var title: String { self == .all ? "All wallpapers" : "Favorites only" }
}

/// Views that can pick up appearance changes (scaling, sound) without restarting playback.
@MainActor
protocol LiveAdjustable: AnyObject {
    func applyLiveSettings()
}

@MainActor
enum WallpaperViewFactory {
    static func make(_ wp: Wallpaper, state: PlaybackState, video: WallpaperVideo?) -> NSView {
        switch wp.source {
        case .video:
            guard let video else { return NSView() }
            return VideoWallpaperView(video: video)
        case .gif:
            return GIFWallpaperView(url: wp.fileURL!, state: state)
        case .image:
            return ImageWallpaperView(url: wp.fileURL!)
        }
    }
}

// MARK: - Video

/// Shows the shared video on one display. Playback itself lives in the `WallpaperVideo`.
final class VideoWallpaperView: NSView, LiveAdjustable {
    private let playerLayer: CALayer

    init(video: WallpaperVideo) {
        playerLayer = video.makeLayer()
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.frame = bounds
        playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(playerLayer)
        applyLiveSettings()
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyLiveSettings() {
        let gravity = Settings.currentScaling.videoGravity
        if let player = playerLayer as? AVPlayerLayer {
            player.videoGravity = gravity
        } else if let frames = playerLayer as? AVSampleBufferDisplayLayer {
            frames.videoGravity = gravity
        }
    }
}

// MARK: - Animated GIF (Core Animation keyframes, no per-frame CPU work)

final class GIFWallpaperView: NSView, LiveAdjustable {
    private let gifLayer = CALayer()
    private var bag: Set<AnyCancellable> = []

    init(url: URL, state: PlaybackState) {
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        gifLayer.frame = bounds
        gifLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        gifLayer.contentsGravity = Settings.currentScaling.contentsGravity
        gifLayer.magnificationFilter = .nearest // keep pixel-art GIFs crisp
        layer?.addSublayer(gifLayer)

        if let (frames, delays) = Self.decode(url), !frames.isEmpty {
            gifLayer.contents = frames[0]
            if frames.count > 1 {
                let total = delays.reduce(0, +)
                var keyTimes: [NSNumber] = []
                var acc = 0.0
                for d in delays { keyTimes.append(NSNumber(value: acc / total)); acc += d }
                keyTimes.append(1)
                let anim = CAKeyframeAnimation(keyPath: "contents")
                anim.values = frames + [frames[frames.count - 1]]
                anim.keyTimes = keyTimes
                anim.calculationMode = .discrete
                anim.duration = total / max(0.1, UserDefaults.standard.double(forKey: Settings.speed))
                anim.repeatCount = .infinity
                anim.isRemovedOnCompletion = false
                gifLayer.add(anim, forKey: "gif")
            }
        }

        state.$paused
            .removeDuplicates()
            .sink { [weak self] paused in self?.setPaused(paused) }
            .store(in: &bag)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyLiveSettings() { gifLayer.contentsGravity = Settings.currentScaling.contentsGravity }

    private func setPaused(_ paused: Bool) {
        if paused {
            guard gifLayer.speed != 0 else { return }
            let t = gifLayer.convertTime(CACurrentMediaTime(), from: nil)
            gifLayer.speed = 0
            gifLayer.timeOffset = t
        } else {
            guard gifLayer.speed == 0 else { return }
            let pausedAt = gifLayer.timeOffset
            gifLayer.speed = 1
            gifLayer.timeOffset = 0
            gifLayer.beginTime = 0
            gifLayer.beginTime = gifLayer.convertTime(CACurrentMediaTime(), from: nil) - pausedAt
        }
    }

    static func decode(_ url: URL) -> ([CGImage], [Double])? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var frames: [CGImage] = []
        var delays: [Double] = []
        for i in 0..<CGImageSourceGetCount(src) {
            guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            frames.append(img)
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            delays.append(delay < 0.02 ? 0.1 : delay)
        }
        return (frames, delays)
    }
}

// MARK: - Still image

final class ImageWallpaperView: NSView, LiveAdjustable {
    init(url: URL) {
        super.init(frame: .zero)
        layer = CALayer()
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contents = NSImage(contentsOf: url)
        applyLiveSettings()
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyLiveSettings() { layer?.contentsGravity = Settings.currentScaling.contentsGravity }
}
