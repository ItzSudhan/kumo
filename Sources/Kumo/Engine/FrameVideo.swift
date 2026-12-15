import AppKit
@preconcurrency import AVFoundation

/// A video wallpaper source: something that plays one file and feeds a layer on every display.
@MainActor
protocol WallpaperVideo: AnyObject {
    var currentTime: CMTime { get }
    func setPlaying(_ playing: Bool)
    func applyLiveSettings()
    func stop()
    /// A new layer showing this video (one per display).
    func makeLayer() -> CALayer
}

extension SharedVideo: WallpaperVideo {
    func makeLayer() -> CALayer { AVPlayerLayer(player: player) }
}

/// Silent playback without AVPlayer. Compressed frames go straight from the file to an
/// AVSampleBufferDisplayLayer, which decodes each one in hardware just before it's shown.
/// A shared clock paces every display. There's no player, no look-ahead buffering of decoded
/// frames, and nothing that waits on the audio system.
@MainActor
final class FrameVideo: WallpaperVideo {
    private let url: URL
    private let capFPS: Int
    private let timebase: CMTimebase
    private var feeders: [FrameFeeder] = []
    private var playing = false
    private var speed = 1.0

    init(url: URL, capFPS: Int, startAt: CMTime?) {
        self.url = url
        self.capFPS = capFPS
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb)
        timebase = tb!
        CMTimebaseSetTime(timebase, time: startAt ?? .zero)
        CMTimebaseSetRate(timebase, rate: 0)
        applyLiveSettings()
    }

    func makeLayer() -> CALayer {
        let layer = AVSampleBufferDisplayLayer()
        layer.controlTimebase = timebase
        layer.preventsCapture = false
        let feeder = FrameFeeder(url: url, renderer: layer.sampleBufferRenderer, timebase: timebase, capFPS: capFPS,
                                 start: CMTimebaseGetTime(timebase).seconds)
        feeders.append(feeder)
        return layer
    }

    var currentTime: CMTime { CMTimebaseGetTime(timebase) }

    func setPlaying(_ on: Bool) {
        playing = on
        updateRate()
    }

    func applyLiveSettings() {
        speed = max(0.25, UserDefaults.standard.double(forKey: Settings.speed))
        updateRate()
    }

    private func updateRate() {
        CMTimebaseSetRate(timebase, rate: playing ? speed : 0)
        if playing { feeders.forEach { $0.resume() } }
    }

    func stop() {
        CMTimebaseSetRate(timebase, rate: 0)
        feeders.forEach { $0.stop() }
        feeders.removeAll()
    }
}

/// Reads one display's compressed frames and hands them to its renderer just ahead of the clock,
/// looping forever by shifting each pass's timestamps one video length later.
///
/// The renderer decodes everything it's given right away and holds the decoded frames until
/// they're due. A 4K frame is ~14 MB, so feeding as fast as the renderer accepts (its
/// `isReadyForMoreMediaData`) parks 150+ MB of decoded video in memory. Instead frames are fed
/// only `lookahead` seconds ahead of the clock, which keeps a handful decoded at a time.
final class FrameFeeder: @unchecked Sendable {
    private static let lookahead = 0.25
    private let queue = DispatchQueue(label: "app.kumo.feeder", qos: .userInitiated)
    private let renderer: AVSampleBufferVideoRenderer
    private let timebase: CMTimebase
    private let capFPS: Int
    /// A frame read from the file but not due for the renderer yet.
    private var pending: CMSampleBuffer?
    private var waiting = false

    // Only touched on `queue`.
    private var asset: AVURLAsset?
    private var track: AVAssetTrack?
    private var duration = 0.0
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var passStart = 0.0
    private var hideBefore = 0.0
    private var dropEvery = 0.0 // seconds between shown frames when capping, else 0
    private var lastShown = -Double.infinity
    private var stopped = false

    init(url: URL, renderer: AVSampleBufferVideoRenderer, timebase: CMTimebase, capFPS: Int, start: Double) {
        self.renderer = renderer
        self.timebase = timebase
        self.capFPS = capFPS
        Task.detached(priority: .userInitiated) { [self] in
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let fps = try? await track.load(.nominalFrameRate),
                  let length = try? await asset.load(.duration) else { return }
            queue.async { [self] in
                guard !stopped else { return }
                self.asset = asset
                self.track = track
                duration = max(0.1, length.seconds)
                if capFPS > 0, fps > Float(capFPS) + 0.5 { dropEvery = 1 / Double(capFPS) - 0.002 }
                begin(at: start)
            }
        }
    }

    /// Starts reading at `start` on the running clock.
    private func begin(at start: Double) {
        let start = max(0, start)
        let offset = start.truncatingRemainder(dividingBy: duration)
        passStart = start - offset
        hideBefore = start
        lastShown = -Double.infinity
        pending = nil
        open(at: offset)
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            renderer.stopRequestingMediaData()
            renderer.flush(removingDisplayedImage: false, completionHandler: nil)
            pending = nil
            reader?.cancelReading()
            reader = nil
            output = nil
        }
    }

    private func feed() {
        while !stopped && renderer.isReadyForMoreMediaData {
            guard let sample = pending ?? next() else {
                renderer.stopRequestingMediaData()
                return
            }
            // Decode order: a frame must reach the decoder before its decode time comes up.
            var due = CMSampleBufferGetDecodeTimeStamp(sample)
            if !due.isValid { due = CMSampleBufferGetPresentationTimeStamp(sample) }
            let ahead = due.seconds - CMTimebaseGetTime(timebase).seconds
            if ahead > Self.lookahead {
                // Not due yet: park it and stop the renderer's callbacks until it is.
                pending = sample
                renderer.stopRequestingMediaData()
                // A paused clock waits for `resume()` instead of polling.
                if CMTimebaseGetRate(timebase) != 0 { scheduleRetry(in: min(0.1, ahead - Self.lookahead)) }
                return
            }
            pending = nil
            renderer.enqueue(sample)
        }
    }

    /// The clock started moving again: feed whatever is now due.
    func resume() {
        queue.async { [self] in
            guard !stopped, reader != nil || pending != nil else { return }
            renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
        }
    }

    private func scheduleRetry(in seconds: Double) {
        guard !waiting else { return }
        waiting = true
        queue.asyncAfter(deadline: .now() + max(0.02, seconds)) { [weak self] in
            guard let self else { return }
            waiting = false
            guard !stopped else { return }
            renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
        }
    }

    /// The next frame with its time moved onto the running clock, restarting at the end.
    private func next() -> CMSampleBuffer? {
        for _ in 0..<2 {
            if let sample = output?.copyNextSampleBuffer() {
                return retimed(sample)
            }
            guard reader?.status == .completed else { return nil }
            passStart += duration
            open(at: 0)
        }
        return nil
    }

    private func retimed(_ sample: CMSampleBuffer) -> CMSampleBuffer? {
        let shift = CMTime(seconds: passStart, preferredTimescale: 600)
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: max(1, count))
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: timing.count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in timing.indices {
            if timing[i].presentationTimeStamp.isValid { timing[i].presentationTimeStamp = timing[i].presentationTimeStamp + shift }
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp + shift }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                              sampleTimingEntryCount: timing.count, sampleTimingArray: &timing,
                                              sampleBufferOut: &out)
        guard let out else { return nil }

        // Decode but don't show frames before the start point (after a seek) or between
        // the frames we keep when capping the frame rate.
        let pts = CMSampleBufferGetPresentationTimeStamp(out).seconds
        var hide = pts < hideBefore - 0.001
        if !hide && dropEvery > 0 {
            if pts - lastShown < dropEvery { hide = true } else { lastShown = pts }
        }
        if hide, let attachments = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DoNotDisplay).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return out
    }

    private func open(at start: Double) {
        reader?.cancelReading()
        reader = nil
        output = nil
        guard let asset, let track, let r = try? AVAssetReader(asset: asset) else { return }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: nil) // compressed: the layer decodes
        o.alwaysCopiesSampleData = false
        guard r.canAdd(o) else { return }
        r.add(o)
        if start > 0 {
            r.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: .positiveInfinity)
        }
        guard r.startReading() else { return }
        reader = r
        output = o
    }
}
