import Foundation
import SwiftUI

@MainActor
final class MotionBGsStore: ObservableObject {
    static let shared = MotionBGsStore()

    // Browsing
    @Published private(set) var items: [MBItem] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var topic: MBTopic? = MBTopic.all[0]
    @Published private(set) var activeQuery: String?
    @Published private(set) var hasMore = true

    // Downloads
    @Published private(set) var progress: [Int: Double] = [:]
    @Published var downloadError: String?
    @AppStorage("motionbgsQuality") var quality: MBQuality = .uhd

    private var pagingBase: String?
    private var page = 1
    private var generation = 0
    private var tasks: [Int: URLSessionDownloadTask] = [:]
    private var observations: [Int: NSKeyValueObservation] = [:]

    private init() {}

    // MARK: Browsing

    func select(_ topic: MBTopic) {
        self.topic = topic
        activeQuery = nil
        reset()
        load(path: topic.path)
    }

    func search(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { if let topic { select(topic) } else { select(MBTopic.all[0]) }; return }
        topic = nil
        activeQuery = q
        reset()
        loading = true
        let gen = generation
        Task {
            do {
                let result = try await MotionBGs.search(q)
                guard gen == generation else { return }
                apply(result, gen: gen)
            } catch {
                fail(error, gen: gen)
            }
        }
    }

    func reload() {
        if let activeQuery { search(activeQuery) } else { select(topic ?? MBTopic.all[0]) }
    }

    func loadMoreIfNeeded(after item: MBItem) {
        guard item.id == items.last?.id, hasMore, !loading, let pagingBase else { return }
        load(path: MotionBGs.pagedPath(pagingBase, page: page + 1), nextPage: page + 1)
    }

    private func reset() {
        generation += 1
        items = []
        page = 1
        pagingBase = nil
        hasMore = true
        error = nil
    }

    private func load(path: String, nextPage: Int = 1) {
        loading = true
        error = nil
        let gen = generation
        Task {
            do {
                let result = try await MotionBGs.fetch(path: path)
                guard gen == generation else { return }
                page = nextPage
                apply(result, gen: gen)
            } catch {
                fail(error, gen: gen)
            }
        }
    }

    private func apply(_ result: MotionBGs.Page, gen: Int) {
        let known = Set(items.map(\.id))
        let fresh = result.items.filter { !known.contains($0.id) }
        items += fresh
        if pagingBase == nil { pagingBase = result.pagingBase }
        hasMore = !fresh.isEmpty && pagingBase != nil
        loading = false
    }

    private func fail(_ err: Error, gen: Int) {
        guard gen == generation else { return }
        loading = false
        hasMore = false
        error = (err as? URLError)?.code == .notConnectedToInternet
            ? "You're offline." : "Couldn't load wallpapers (\(err.localizedDescription))."
    }

    // MARK: Downloads

    var currentCategory: Category { topic?.category ?? .custom }

    func isDownloading(_ item: MBItem) -> Bool { progress[item.id] != nil }

    func download(_ item: MBItem, quality q: MBQuality? = nil, applyWhenDone: Bool = true, category: Category? = nil) {
        guard tasks[item.id] == nil else { return }
        let quality = q ?? self.quality
        let category = category ?? currentCategory
        var request = URLRequest(url: item.downloadURL(quality))
        request.setValue(item.pageURL.absoluteString, forHTTPHeaderField: "Referer")

        let task = MotionBGs.session.downloadTask(with: request) { tmp, response, error in
            // Must move the temp file before this handler returns.
            var moved: URL?
            if let tmp, let http = response as? HTTPURLResponse, http.statusCode == 200 {
                let ext = (response?.suggestedFilename as NSString?)?.pathExtension ?? "mp4"
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kumo-\(UUID().uuidString).\(ext.isEmpty ? "mp4" : ext)")
                if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil { moved = dest }
            }
            let cancelled = (error as? URLError)?.code == .cancelled
            Task { @MainActor in
                MotionBGsStore.shared.finish(item, file: moved, cancelled: cancelled, category: category,
                                             apply: applyWhenDone)
            }
        }
        progress[item.id] = 0
        tasks[item.id] = task
        // fractionCompleted fires for every network chunk. Publish whole percents only, or every
        // card on screen re-renders hundreds of times a second during a download.
        let lastPercent = Locked(-1)
        observations[item.id] = task.progress.observe(\.fractionCompleted) { p, _ in
            let value = p.fractionCompleted
            let percent = Int(value * 100)
            guard lastPercent.swap(percent) != percent else { return }
            Task { @MainActor in
                if MotionBGsStore.shared.progress[item.id] != nil { MotionBGsStore.shared.progress[item.id] = value }
            }
        }
        task.resume()
    }

    func cancel(_ item: MBItem) {
        tasks[item.id]?.cancel()
    }

    private func finish(_ item: MBItem, file: URL?, cancelled: Bool, category: Category, apply: Bool) {
        progress[item.id] = nil
        tasks[item.id] = nil
        observations[item.id] = nil
        guard !cancelled else { return }
        guard let file else {
            downloadError = "Download of “\(item.title)” failed."
            return
        }
        do {
            let wp = try Library.shared.addDownloaded(file, name: item.title, category: category,
                                                      sourceURL: item.pageURL.absoluteString)
            if apply && UserDefaults.standard.bool(forKey: Settings.autoSetAfterDownload) {
                WallpaperEngine.shared.apply(wp)
            }
        } catch {
            downloadError = "Couldn't save “\(item.title)”: \(error.localizedDescription)"
        }
    }
}

/// A tiny lock-protected box for values shared with callbacks on other threads.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    /// Stores `new` and returns what was there before.
    func swap(_ new: Value) -> Value {
        lock.lock(); defer { lock.unlock() }
        let old = value
        value = new
        return old
    }
}
