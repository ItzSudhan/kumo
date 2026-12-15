import Foundation

/// Minimal client for https://motionbgs.com, a free live-wallpaper site with no public API.
/// We read the same public HTML listing pages a browser does (robots.txt allows them) and
/// use the site's own download endpoints (`/dl/4k/<id>/`, `/dl/hd/<id>/`).
enum MotionBGs {
    static let base = URL(string: "https://motionbgs.com")!
    static let userAgent = "Kumo/1.0 (Macintosh; macOS) live-wallpaper-app"

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        config.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 256 << 20)
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 30
        return config.urlSession
    }()

    struct Page {
        let items: [MBItem]
        /// Path to keep paginating from (`/tag:anime/`), nil when the result can't be paged.
        let pagingBase: String?
    }

    static func url(_ path: String) -> URL {
        URL(string: path, relativeTo: base)!.absoluteURL
    }

    /// `/tag:anime/` page 3 → `/tag:anime/3/`
    static func pagedPath(_ base: String, page: Int) -> String {
        page <= 1 ? base : base + "\(page)/"
    }

    static func fetch(path: String) async throws -> Page {
        let (data, response) = try await session.data(from: url(path))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let html = String(decoding: data, as: UTF8.self)
        // Searches sometimes redirect to a tag page, which *can* be paged.
        let finalPath = http.url?.path ?? path
        var pagingBase: String? = finalPath.hasPrefix("/search") ? nil : finalPath
        if let p = pagingBase {
            // Strip a trailing page number: /tag:anime/3/ → /tag:anime/
            pagingBase = p.replacingOccurrences(of: #"\d+/$"#, with: "", options: .regularExpression)
            if !(pagingBase!.hasSuffix("/")) { pagingBase! += "/" }
        }
        return Page(items: parse(html), pagingBase: pagingBase)
    }

    static func search(_ query: String) async throws -> Page {
        var comps = URLComponents()
        comps.path = "/search"
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        return try await fetch(path: comps.string ?? "/search")
    }

    // MARK: Parsing

    private static let hrefRe = try! NSRegularExpression(pattern: #"href="?/([a-z0-9][a-z0-9-]*)"?[ >]"#)
    private static let imgRe = try! NSRegularExpression(pattern: #"/i/c/\d+x\d+/media/(\d+)/([^ >"]+?\.jpg)[ >"]"#)
    private static let ttlRe = try! NSRegularExpression(pattern: #"<span class="?ttl"?>([^<]*)</span>"#)
    private static let frmRe = try! NSRegularExpression(pattern: #"<span class="?frm"?>\s*([^<]*?)\s*</span>"#)

    static func parse(_ html: String) -> [MBItem] {
        var items: [MBItem] = []
        var seen = Set<Int>()
        // Each wallpaper card is an <a title="…"> … </a> block.
        for chunk in html.components(separatedBy: "<a title=").dropFirst() {
            guard let end = chunk.range(of: "</a>") else { continue }
            let card = String(chunk[..<end.lowerBound])
            guard let slug = first(hrefRe, in: card, group: 1),
                  let idStr = first(imgRe, in: card, group: 1), let id = Int(idStr),
                  let image = first(imgRe, in: card, group: 2),
                  !seen.contains(id) else { continue }
            let title = first(ttlRe, in: card, group: 1).map(decodeEntities) ?? slug
            let quality = first(frmRe, in: card, group: 1) ?? ""
            seen.insert(id)
            items.append(MBItem(id: id, slug: slug, title: title, quality: quality, imageFile: image))
        }
        return items
    }

    private static func first(_ re: NSRegularExpression, in s: String, group: Int) -> String? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              m.range(at: group).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: group))
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension URLSessionConfiguration {
    var urlSession: URLSession { URLSession(configuration: self) }
}

struct MBItem: Identifiable, Hashable, Codable {
    let id: Int
    let slug: String
    let title: String
    let quality: String
    /// e.g. `cherry-blossom-branch.3840x2160.jpg`
    let imageFile: String

    private var baseName: String { String(imageFile.split(separator: ".").first ?? Substring(slug)) }

    var pageURL: URL { MotionBGs.url("/\(slug)") }
    var heroImageURL: URL { MotionBGs.url("/i/c/2560x1440/media/\(id)/\(imageFile)") }
    var thumbnailURL: URL { MotionBGs.url("/i/c/546x308/media/\(id)/\(imageFile)") }
    var previewURL: URL { MotionBGs.url("/media/\(id)/\(baseName).960x540.mp4") }
    /// Full HD clip for the big hero (the 960x540 preview is blurry stretched across the window).
    var heroVideoURL: URL { MotionBGs.url("/media/\(id)/\(baseName).1920x1080.mp4") }
    var has4K: Bool { quality.uppercased().contains("4K") || imageFile.contains("3840x2160") }
    func downloadURL(_ q: MBQuality) -> URL { MotionBGs.url("/dl/\(q.rawValue)/\(id)/") }
}

enum MBQuality: String, CaseIterable, Identifiable {
    case uhd = "4k", hd = "hd"
    var id: String { rawValue }
    var label: String { self == .uhd ? "4K" : "HD (1080p)" }
}

struct MBTopic: Identifiable, Hashable {
    let title: String
    let path: String
    let category: Category
    var id: String { path }

    static let all: [MBTopic] = [
        .init(title: "Latest", path: "/", category: .custom),
        .init(title: "4K", path: "/4k/", category: .custom),
        .init(title: "Anime", path: "/tag:anime/", category: .anime),
        .init(title: "Games", path: "/tag:games/", category: .games),
        .init(title: "Japan", path: "/tag:japan/", category: .aesthetic),
        .init(title: "Rain", path: "/tag:rain/", category: .aesthetic),
        .init(title: "Nature", path: "/tag:nature/", category: .aesthetic),
        .init(title: "Space", path: "/tag:space/", category: .aesthetic),
        .init(title: "Fantasy", path: "/tag:fantasy/", category: .aesthetic),
        .init(title: "Cars", path: "/tag:car/", category: .custom),
        .init(title: "Demon Slayer", path: "/tag:demon-slayer/", category: .anime),
        .init(title: "One Piece", path: "/tag:one-piece/", category: .anime),
        .init(title: "Solo Leveling", path: "/tag:solo-leveling/", category: .anime),
        .init(title: "Bleach", path: "/tag:bleach/", category: .anime),
        .init(title: "Minecraft", path: "/tag:minecraft/", category: .games),
        .init(title: "Valorant", path: "/tag:valorant/", category: .games),
        .init(title: "Pokémon", path: "/tag:pokemon/", category: .games),
        .init(title: "Wuthering Waves", path: "/tag:wuthering-waves/", category: .games),
        .init(title: "Zenless Zone Zero", path: "/tag:zenless-zone-zero/", category: .games),
    ]
}
