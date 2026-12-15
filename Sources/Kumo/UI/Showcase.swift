import AppKit
import AVFoundation
import SwiftUI

/// Anything the UI can show: a wallpaper in the local library or one on motionbgs.com.
enum ShowcaseItem: Identifiable, Hashable {
    case local(Wallpaper)
    case online(MBItem)

    var id: String {
        switch self {
        case .local(let wp): wp.id
        case .online(let mb): "mb.\(mb.id)"
        }
    }

    var title: String {
        switch self {
        case .local(let wp): wp.name
        case .online(let mb): mb.title
        }
    }

    var meta: [String] {
        switch self {
        case .local(let wp):
            return [wp.category.title, wp.kindLabel] + (wp.sourceURL != nil ? ["Downloaded"] : ["Imported"])
        case .online(let mb):
            return [mb.quality.isEmpty ? "HD" : mb.quality, "Live wallpaper"]
        }
    }

    var webURL: URL? {
        switch self {
        case .local(let wp): wp.sourceURL.flatMap(URL.init(string:))
        case .online(let mb): mb.pageURL
        }
    }

    @MainActor func localWallpaper(in library: Library) -> Wallpaper? {
        switch self {
        case .local(let wp): wp
        case .online(let mb): library.wallpaper(fromSource: mb.pageURL.absoluteString)
        }
    }
}

// MARK: - Media

struct ShowcaseMedia: View {
    let item: ShowcaseItem
    var playing: Bool
    var hiRes = false
    @EnvironmentObject private var library: Library

    var body: some View {
        ZStack {
            Color.black
            switch item {
            case .local(let wp):
                LocalMedia(wallpaper: wp, playing: playing, maxPixels: hiRes ? 1920 : 720)
            case .online(let mb):
                FillImage(url: hiRes ? mb.heroImageURL : mb.thumbnailURL, maxPixels: hiRes ? 1920 : 720)
                if playing {
                    let local = library.wallpaper(fromSource: mb.pageURL.absoluteString)?.fileURL
                    LoopingVideoView(url: local ?? (hiRes ? mb.heroVideoURL : mb.previewURL)).id(mb.id)
                }
            }
        }
        .clipped()
    }
}

private struct LocalMedia: View {
    let wallpaper: Wallpaper
    let playing: Bool
    var maxPixels: CGFloat = 720
    @State private var thumb: NSImage?

    var body: some View {
        switch wallpaper.source {
        default:
            ZStack {
                Color.clear.overlay {
                    if let thumb { Image(nsImage: thumb).resizable().scaledToFill() }
                }
                .clipped()
                if playing, case .video = wallpaper.source, let url = wallpaper.fileURL {
                    LoopingVideoView(url: url)
                }
            }
            .task(id: wallpaper.id) { thumb = await Thumbnailer.thumbnail(for: wallpaper, maxPixels: maxPixels) }
        }
    }
}

/// Muted, looping, aspect-filled video. Transparent until the first frame, so the still shows through.
struct LoopingVideoView: NSViewRepresentable {
    let url: URL

    /// One player and one item, rewound at the end. (AVPlayerLooper keeps several copies of
    /// the item decoding at once, which costs a lot of memory for a preview.)
    final class PlayerView: NSView {
        let player = AVPlayer()
        let playerLayer = AVPlayerLayer()
        private var endObserver: NSObjectProtocol?

        init(url: URL) {
            super.init(frame: .zero)
            wantsLayer = true
            layer = CALayer()
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(playerLayer)
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.actionAtItemEnd = .none
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 4
            player.replaceCurrentItem(with: item)
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                                 queue: .main) { [weak player] _ in
                player?.seek(to: .zero)
                player?.play()
            }
            player.play()
        }

        func teardown() {
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> PlayerView { PlayerView(url: url) }
    func updateNSView(_ view: PlayerView, context: Context) {}
    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.teardown()
    }
}

@MainActor
enum Thumbnailer {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = 48 << 20 // decoded bytes
        return c
    }()

    static func purge() { cache.removeAllObjects() }

    static func thumbnail(for wp: Wallpaper, maxPixels: CGFloat = 720) async -> NSImage? {
        let key = "\(Int(maxPixels))|\(wp.id)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let url = wp.fileURL else { return nil }
        var image: NSImage?
        switch wp.source {
        case .video:
            if let cg = await SystemWallpaper.videoFrame(url, maxSize: CGSize(width: maxPixels, height: maxPixels)) {
                image = NSImage(cgImage: cg, size: .zero)
            }
        case .gif, .image:
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                   kCGImageSourceCreateThumbnailWithTransform: true,
               ] as CFDictionary) {
                image = NSImage(cgImage: cg, size: .zero)
            }
        }
        if let image { cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }
}

// MARK: - Favorites

@MainActor
final class Favorites: ObservableObject {
    static let shared = Favorites()

    @Published private(set) var ids: Set<String>
    @Published private(set) var online: [MBItem]

    private init() {
        ids = Set(UserDefaults.standard.stringArray(forKey: "favorites") ?? [])
        online = (UserDefaults.standard.data(forKey: "favoriteOnline"))
            .flatMap { try? JSONDecoder().decode([MBItem].self, from: $0) } ?? []
    }

    func contains(_ item: ShowcaseItem) -> Bool { ids.contains(item.id) }

    func toggle(_ item: ShowcaseItem) {
        if ids.contains(item.id) {
            ids.remove(item.id)
            if case .online(let mb) = item { online.removeAll { $0.id == mb.id } }
        } else {
            ids.insert(item.id)
            if case .online(let mb) = item { online.insert(mb, at: 0) }
        }
        UserDefaults.standard.set(Array(ids), forKey: "favorites")
        UserDefaults.standard.set(try? JSONEncoder().encode(online), forKey: "favoriteOnline")
    }
}

struct HeartButton: View {
    let item: ShowcaseItem
    var size: CGFloat = 34
    @ObservedObject private var favorites = Favorites.shared

    var body: some View {
        let on = favorites.contains(item)
        Button { withAnimation(.spring(duration: 0.3)) { favorites.toggle(item) } } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(on ? Color(hex: 0xff4d6d) : .white)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .scaleEffect(on ? 1.08 : 1)
        }
        .buttonStyle(.plain)
        .help(on ? "Remove from favorites" : "Add to favorites")
    }
}

// MARK: - Primary action (Set / Download & Set / progress)

struct PrimaryActionButton: View {
    let item: ShowcaseItem
    @AppStorage(Settings.autoSetAfterDownload) private var autoSet = true
    var category: Category = .custom
    var large = false
    @EnvironmentObject private var engine: WallpaperEngine
    @EnvironmentObject private var library: Library
    @ObservedObject private var store = MotionBGsStore.shared

    /// Says which quality the download will be, so an HD setting is never a surprise.
    private var downloadLabel: String {
        guard case .online(let mb) = item else { return "Download" }
        let q = store.quality == .uhd && mb.has4K ? "4K" : "HD"
        return autoSet ? "Download \(q) & Set" : "Download \(q)"
    }

    var body: some View {
        if case .online(let mb) = item, let p = store.progress[mb.id] {
            HStack(spacing: 12) {
                ProgressView(value: p)
                    .progressViewStyle(.linear)
                    .tint(.white)
                    .frame(width: large ? 150 : 110)
                Text("\(Int(p * 100))%").font(.system(size: large ? 15 : 13, weight: .semibold).monospacedDigit())
                Button { store.cancel(mb) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .help("Cancel download")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 24 : 14).padding(.vertical, large ? 15 : 9)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().strokeBorder(Theme.stroke))
        } else {
            let local = item.localWallpaper(in: library)
            let isCurrent = local != nil && engine.current?.id == local?.id
            Button {
                if let local { engine.apply(local) } else if case .online(let mb) = item {
                    store.download(mb, applyWhenDone: true, category: category)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isCurrent ? "checkmark" : (local == nil ? "arrow.down" : "sparkles"))
                    Text(isCurrent ? "Current Wallpaper" : (local == nil ? downloadLabel : "Set as Wallpaper"))
                }
                .font(.system(size: large ? 16 : 13, weight: .semibold))
                .foregroundStyle(isCurrent ? Color.white : Color.black)
                .padding(.horizontal, large ? 26 : 14).padding(.vertical, large ? 15 : 9)
                .background(Capsule().fill(isCurrent ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.white)))
                .overlay(Capsule().strokeBorder(isCurrent ? Theme.stroke : .clear))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Card

struct ShowcaseCard: View {
    let item: ShowcaseItem
    var badge: String? = nil
    var category: Category = .custom
    var showsTitle = false
    @EnvironmentObject private var engine: WallpaperEngine
    @EnvironmentObject private var library: Library
    @ObservedObject private var favorites = Favorites.shared
    @ObservedObject private var store = MotionBGsStore.shared
    @Environment(\.isTabActive) private var isTabActive
    @AppStorage(Settings.hoverPreviews) private var hoverPreviews = true
    @State private var hovering = false

    var body: some View {
        let local = item.localWallpaper(in: library)
        let isCurrent = local != nil && engine.current?.id == local?.id
        let downloading: Bool = { if case .online(let mb) = item { return store.progress[mb.id] != nil }; return false }()

        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomLeading) {
                ShowcaseMedia(item: item, playing: hovering && isTabActive && hoverPreviews)
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                    .opacity(hovering || downloading ? 1 : 0)
                if hovering || downloading {
                    VStack(alignment: .leading, spacing: 10) {
                        if !showsTitle {
                            Text(item.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        }
                        PrimaryActionButton(item: item, category: category)
                    }
                    .padding(14)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(isCurrent ? Color.white : Theme.stroke, lineWidth: isCurrent ? 3 : 1)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    if let badge { Badge(text: badge) }
                    if isCurrent { Badge(text: "LIVE", color: Color(hex: 0x16a34a)) }
                    else if local != nil, case .online = item { Badge(text: "SAVED", color: .white.opacity(0.25)) }
                }
                .padding(12)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 8) {
                    if hovering, let local, local.isCustom {
                        DeleteButton(wallpaper: local)
                            .background(Circle().fill(.black.opacity(0.35)))
                    }
                    if hovering || favorites.contains(item) {
                        HeartButton(item: item)
                            .background(Circle().fill(.black.opacity(0.35)))
                    }
                }
                .padding(10)
            }
            // A resting shadow on every card costs an offscreen pass each frame while scrolling.
            .shadow(color: .black.opacity(hovering ? 0.5 : 0), radius: hovering ? 20 : 0, y: hovering ? 10 : 0)
            .scaleEffect(hovering ? 1.025 : 1)

            if showsTitle {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(item.meta.prefix(2).joined(separator: " · "))
                        .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                .padding(.horizontal, 4)
            }
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.2)) { hovering = h } }
        .onChange(of: isTabActive) { _, active in if !active { hovering = false } }
        .onTapGesture(count: 2) {
            if let local { engine.apply(local) } else if case .online(let mb) = item {
                store.download(mb, applyWhenDone: true, category: category)
            }
        }
        .contextMenu { ShowcaseContextMenu(item: item, category: category) }
    }
}

struct ShowcaseContextMenu: View {
    let item: ShowcaseItem
    var category: Category
    @EnvironmentObject private var engine: WallpaperEngine
    @EnvironmentObject private var library: Library
    @ObservedObject private var favorites = Favorites.shared

    var body: some View {
        let local = item.localWallpaper(in: library)
        if let local {
            Button("Set as Wallpaper") { engine.apply(local) }
        }
        if case .online(let mb) = item, local == nil {
            Button("Download 4K & Set") { MotionBGsStore.shared.download(mb, quality: .uhd, category: category) }
            Button("Download HD & Set") { MotionBGsStore.shared.download(mb, quality: .hd, category: category) }
            Button("Download 4K Only") { MotionBGsStore.shared.download(mb, quality: .uhd, applyWhenDone: false, category: category) }
        }
        Button(favorites.contains(item) ? "Remove from Favorites" : "Add to Favorites") { favorites.toggle(item) }
        if let url = item.webURL {
            Button("Open in Browser") { NSWorkspace.shared.open(url) }
        }
        if let local, local.isCustom {
            Divider()
            Menu("Category") {
                ForEach(Category.allCases) { c in
                    Button(c.title) { library.setCategory(c, for: local) }
                }
            }
            if let url = local.fileURL {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("Delete from Library", role: .destructive) {
                deleteWallpaper(local, library: library, engine: engine)
            }
        }
    }
}

// MARK: - Delete

/// Removes a downloaded or imported wallpaper (its file and display-sized copy) and, if it's
/// the one playing, gives the desktop back to macOS.
@MainActor
func deleteWallpaper(_ wp: Wallpaper, library: Library, engine: WallpaperEngine) {
    library.remove(wp)
    engine.handleRemoved(wp)
}

/// Trash button with a confirmation, so one stray click can't delete a 4K download.
struct DeleteButton: View {
    let wallpaper: Wallpaper
    var size: CGFloat = 34
    @EnvironmentObject private var engine: WallpaperEngine
    @EnvironmentObject private var library: Library
    @State private var confirming = false
    @State private var hover = false

    var body: some View {
        Button { confirming = true } label: {
            Image(systemName: "trash")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(hover ? Color(hex: 0xff4d6d) : .white)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Delete from Library")
        .onHover { hover = $0 }
        .alert("Delete “\(wallpaper.name)”?", isPresented: $confirming) {
            Button("Delete", role: .destructive) {
                withAnimation(.easeOut(duration: 0.2)) { deleteWallpaper(wallpaper, library: library, engine: engine) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(engine.current?.id == wallpaper.id
                 ? "This is your current wallpaper. The file is removed from your Mac and the desktop goes back to your original wallpaper."
                 : "The file is removed from your Mac. You can download it again any time.")
        }
    }
}
