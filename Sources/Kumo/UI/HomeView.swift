import AppKit
import SwiftUI

@MainActor
final class HomeStore: ObservableObject {
    static let shared = HomeStore()

    struct Section: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let topic: MBTopic
        var items: [MBItem]
        var newBadges = false
    }

    @Published private(set) var featured: [MBItem] = []
    @Published private(set) var sections: [Section] = []
    @Published private(set) var loading = false
    @Published private(set) var failed = false

    private static func topic(_ path: String) -> MBTopic { MBTopic.all.first { $0.path == path }! }

    private let plan: [Section] = [
        Section(id: "fresh", title: "Fresh Drops", subtitle: "The newest live wallpapers, just landed", topic: topic("/"), items: [], newBadges: true),
        Section(id: "anime", title: "Anime", subtitle: "Characters, scenes and late-night vibes", topic: topic("/tag:anime/"), items: []),
        Section(id: "games", title: "Games", subtitle: "Worlds and heroes from your favourite games", topic: topic("/tag:games/"), items: []),
        Section(id: "japan", title: "Japan", subtitle: "Neon streets, temples and sakura", topic: topic("/tag:japan/"), items: []),
        Section(id: "space", title: "Deep Space", subtitle: "Galaxies, planets and black holes", topic: topic("/tag:space/"), items: []),
    ]

    func load(force: Bool = false) async {
        guard !loading, force || sections.isEmpty else { return }
        loading = true
        failed = false
        var results: [String: [MBItem]] = [:]
        await withTaskGroup(of: (String, [MBItem]).self) { group in
            for section in plan {
                group.addTask {
                    let items = (try? await MotionBGs.fetch(path: section.topic.path).items) ?? []
                    return (section.id, items)
                }
            }
            for await (id, items) in group { results[id] = items }
        }
        let latest = results["fresh"] ?? []
        featured = Array(latest.prefix(8))
        sections = plan.compactMap { s in
            var s = s
            s.items = s.id == "fresh" ? Array(latest.dropFirst(8)) : (results[s.id] ?? [])
            return s.items.isEmpty ? nil : s
        }
        failed = sections.isEmpty && featured.isEmpty
        loading = false
    }
}

struct HomeView: View {
    let seeAll: (MBTopic) -> Void
    @ObservedObject private var home = HomeStore.shared
    @EnvironmentObject private var library: Library
    @Environment(\.isTabActive) private var isActive
    @State private var featuredIndex = 0
    @State private var heroHovered = false

    private var heroItems: [ShowcaseItem] {
        home.featured.map(ShowcaseItem.online)
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 48) {
                    if heroItems.isEmpty {
                        Color.clear.frame(height: 110) // room for the top bar while loading or offline
                    } else {
                        hero(width: geo.size.width, height: max(600, geo.size.height * 0.9))
                    }

                    if home.loading && home.sections.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if home.failed {
                        VStack(spacing: 12) {
                            Label("Couldn't load wallpapers", systemImage: "wifi.exclamationmark")
                                .font(.headline)
                            Button("Try Again") { Task { await home.load(force: true) } }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    ForEach(home.sections) { section in
                        Carousel(title: section.title, subtitle: section.subtitle,
                                 items: section.items.map(ShowcaseItem.online),
                                 newBadges: section.newBadges,
                                 category: section.topic.category,
                                 seeAll: { seeAll(section.topic) })
                    }

                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
        }
        .task { await home.load() }
        .task(id: "\(featuredIndex)-\(heroHovered)-\(heroItems.count)-\(isActive)") {
            // Auto-advance the hero every 10 seconds unless the pointer is resting on it.
            guard isActive, !heroHovered, heroItems.count > 1 else { return }
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.8)) { featuredIndex = (featuredIndex + 1) % heroItems.count }
        }
    }

    @ViewBuilder
    private func hero(width: CGFloat, height: CGFloat) -> some View {
        let items = heroItems
        let current = items.isEmpty ? nil : items[min(featuredIndex, items.count - 1)]

        ZStack(alignment: .bottomLeading) {
            if let current {
                ShowcaseMedia(item: current, playing: isActive, hiRes: true)
                    .id(current.id)
                    .transition(.opacity)
                    .frame(width: width, height: height)
            }
            LinearGradient(stops: [
                .init(color: .black.opacity(0.85), location: 0),
                .init(color: .black.opacity(0.35), location: 0.45),
                .init(color: .clear, location: 0.75),
            ], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.45),
                .init(color: Theme.bg.opacity(0.85), location: 0.85),
                .init(color: Theme.bg, location: 1),
            ], startPoint: .top, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 0) {
                if let current {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("FEATURED")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(3.5)
                            .foregroundStyle(Theme.secondary)
                        Text(current.title)
                            .font(.system(size: 48, weight: .bold))
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.4), radius: 12)
                            .padding(.top, 10)
                            .frame(maxWidth: width * 0.55, alignment: .leading)
                        HStack(spacing: 18) {
                            ForEach(current.meta, id: \.self) { Text($0) }
                        }
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 10)
                        HStack(spacing: 18) {
                            PrimaryActionButton(item: current, category: .custom, large: true)
                            HeartButton(item: current, size: 44)
                            if let local = current.localWallpaper(in: library), local.isCustom {
                                DeleteButton(wallpaper: local, size: 44)
                            }
                            if let url = current.webURL {
                                GlassCircleButton(icon: "arrow.up.right", size: 44, help: "Open in browser") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                        .padding(.top, 26)
                    }
                    .id("text-\(current.id)")
                    .transition(.opacity.combined(with: .offset(y: 8)))
                    .padding(.horizontal, Theme.gutter)
                }

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                HeroThumb(item: item, selected: i == featuredIndex)
                                    .frame(width: 250)
                                    .id(item.id)
                                    .onTapGesture {
                                        withAnimation(.easeInOut(duration: 0.6)) { featuredIndex = i }
                                    }
                            }
                        }
                        .padding(.horizontal, Theme.gutter)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: featuredIndex) { _, i in
                        guard i < items.count else { return }
                        withAnimation { proxy.scrollTo(items[i].id, anchor: .center) }
                    }
                }
                .padding(.top, 44)
            }
            .padding(.bottom, 8)
        }
        .frame(width: width, height: height)
        .clipped()
        .onHover { heroHovered = $0 }
    }
}

private struct HeroThumb: View {
    let item: ShowcaseItem
    let selected: Bool
    @State private var hover = false

    var body: some View {
        ShowcaseMedia(item: item, playing: false)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Color.white : Theme.stroke, lineWidth: selected ? 3 : 1)
            }
            .opacity(selected || hover ? 1 : 0.72)
            .scaleEffect(hover && !selected ? 1.03 : 1)
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
            .contentShape(Rectangle())
    }
}

struct Carousel: View {
    let title: String
    let subtitle: String
    let items: [ShowcaseItem]
    var newBadges = false
    var category: Category = .custom
    var seeAll: (() -> Void)? = nil
    @State private var position: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 30, weight: .bold))
                    Text(subtitle).font(.system(size: 17)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                if let seeAll {
                    Button(action: seeAll) {
                        Text("See All").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 10)
                }
                arrow("chevron.left", by: -3)
                arrow("chevron.right", by: 3)
            }
            .padding(.horizontal, Theme.gutter)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 22) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        ShowcaseCard(item: item, badge: newBadges && i < 6 ? "NEW" : nil, category: category)
                            .frame(width: 400)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, Theme.gutter)
                .padding(.vertical, 14)
            }
            .scrollPosition(id: $position, anchor: .leading)
            .scrollTargetBehavior(.viewAligned)
            .padding(.top, -14)
        }
    }

    private func arrow(_ icon: String, by delta: Int) -> some View {
        let ids = items.map(\.id)
        let cur = position.flatMap { ids.firstIndex(of: $0) } ?? 0
        let enabled = delta < 0 ? cur > 0 : cur < ids.count - 1
        return Button {
            let next = max(0, min(ids.count - 1, cur + delta))
            withAnimation(.easeInOut(duration: 0.45)) { position = ids[next] }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.25))
        .disabled(!enabled)
    }
}
