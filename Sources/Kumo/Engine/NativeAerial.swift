import AppKit
import AVFoundation

/// Live lock screen on macOS 26+.
///
/// From Tahoe on, the lock screen always shows the desktop wallpaper, and Apple's "Aerial"
/// wallpapers are videos that the system plays live on both. The Aerial catalog is a per-user
/// file, so we register our video as a custom Aerial (the same technique used by Wallspace,
/// Backdrop and others):
///
/// 1. Transcode to HEVC .mov (video only) into `aerials/videos/<assetID>.mov` + a thumbnail.
/// 2. Register a "Kumo" category and the asset in an Aerial catalog:
///    - macOS 27+: the Aerials extension reads its catalog from its own bundle or its protected
///      container, so we write our own catalog (Apple's bundled one + our asset) and point the
///      extension at it with the `com.apple.wallpaper.aerial` preferences
///      `AerialManifestLocalPathOverride` + `AerialManifestForceLocal`.
///    - macOS 26: the extension reads `aerials/manifest/entries.json`, so we add the asset there.
/// 3. Point every Desktop/Idle choice in `Store/Index.plist` at
///    `com.apple.wallpaper.choice.aerials` with `{assetID}`.
/// 4. Restart WallpaperAgent and the Aerials extension so they reload.
///
/// macOS occasionally refreshes the manifest or reconciles the store, so `verify()` re-applies.
/// The user's original store and manifest are backed up once and restored by `deactivate()`.
@MainActor
enum NativeAerial {
    static let categoryID = "6B554D4F-0000-4000-8000-4B554D4F0001"
    static let subcategoryID = "6B554D4F-0000-4000-8000-4B554D4F0002"
    private static let provider = "com.apple.wallpaper.choice.aerials"
    private static let activeAssetKey = "nativeAerialAssetID"
    private static let activeSourceKey = "nativeAerialWallpaperID"

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static let wallpaperDir = home.appendingPathComponent("Library/Application Support/com.apple.wallpaper")
    static let storeURL = wallpaperDir.appendingPathComponent("Store/Index.plist")
    static let aerialsDir = wallpaperDir.appendingPathComponent("aerials")
    static let manifestURL = aerialsDir.appendingPathComponent("manifest/entries.json")
    static let videosDir = aerialsDir.appendingPathComponent("videos")
    static let thumbsDir = aerialsDir.appendingPathComponent("thumbnails")
    static let backupDir = Library.baseDir.appendingPathComponent("Backups")
    /// Kumo's own catalog file used through the override on macOS 27+.
    static let catalogURL = aerialsDir.appendingPathComponent("kumo/entries.json")
    static let bundledCatalogURL = URL(fileURLWithPath:
        "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources/entries.json")
    private static let aerialDomain = "com.apple.wallpaper.aerial" as CFString
    private static let overrideKey = "AerialManifestLocalPathOverride"
    private static let forceLocalKey = "AerialManifestForceLocal"
    private static let savedOverrideKey = "nativeAerialPreviousOverride"
    private static let savedForceKey = "nativeAerialPreviousForceLocal"

    /// macOS 27 moved the catalog out of reach; the override is the supported way in.
    static var usesCatalogOverride: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    enum Failure: LocalizedError {
        case unsupported, noVideo, transcode(String), manifest, store
        var errorDescription: String? {
            switch self {
            case .unsupported: "Live lock screen needs macOS 26 or later."
            case .noVideo: "This wallpaper has no video file."
            case .transcode(let m): "Couldn't prepare the video: \(m)"
            case .manifest: "Couldn't update the Aerial catalog."
            case .store: "Couldn't update the wallpaper settings."
            }
        }
    }

    static var isSupported: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
            && FileManager.default.fileExists(atPath: storeURL.path)
    }

    static var isActive: Bool { UserDefaults.standard.string(forKey: activeAssetKey) != nil }
    static var activeWallpaperID: String? { UserDefaults.standard.string(forKey: activeSourceKey) }

    /// True if `wp` is the active Aerial and was prepared by the current pipeline.
    static func isActive(for wp: Wallpaper) -> Bool {
        guard let active = UserDefaults.standard.string(forKey: activeAssetKey),
              activeWallpaperID == wp.id else { return false }
        return UserDefaults.standard.string(forKey: "nativeAerialAsset.v2.\(wp.id)") == active
    }

    /// Whether this wallpaper can be shown natively (needs a real video).
    static func canInstall(_ wp: Wallpaper) -> Bool {
        if case .video = wp.source { return true }
        return false
    }

    // MARK: Install

    static func install(_ wp: Wallpaper) async throws {
        guard isSupported else { throw Failure.unsupported }
        guard canInstall(wp), let source = wp.fileURL else { throw Failure.noVideo }
        backupOnce()

        let fm = FileManager.default
        removeLegacyAssets()
        try? fm.createDirectory(at: videosDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDir, withIntermediateDirectories: true)

        // Reuse an already-prepared asset for this wallpaper if it's still on disk.
        // v2: clips are rotated to start on a sharp frame (see `transcode`).
        let cacheKey = "nativeAerialAsset.v2.\(wp.id)"
        var assetID = UserDefaults.standard.string(forKey: cacheKey)
        if let id = assetID, !fm.fileExists(atPath: videoURL(id).path) { assetID = nil }
        if assetID == nil {
            let id = UUID().uuidString
            try await transcode(source, to: videoURL(id))
            await writeThumbnail(of: videoURL(id), to: thumbURL(id))
            assetID = id
            UserDefaults.standard.set(id, forKey: cacheKey)
        }
        let id = assetID!

        guard registerAsset(id, title: wp.name) else { throw Failure.manifest }
        guard writeStore(assetID: id) else { throw Failure.store }
        let previous = UserDefaults.standard.string(forKey: activeAssetKey)
        UserDefaults.standard.set(id, forKey: activeAssetKey)
        if let previous, previous != id, !isCached(previous) {
            try? FileManager.default.removeItem(at: videoURL(previous))
            try? FileManager.default.removeItem(at: thumbURL(previous))
        }
        UserDefaults.standard.set(wp.id, forKey: activeSourceKey)
        pruneUnusedAssets(keeping: id)
        restartAgent()
    }

    enum Health { case ok, repaired, lost }

    /// Puts our catalog entry back if macOS refreshed it away. If the wallpaper *choice* no longer
    /// points at our Aerial, someone (usually the user, in System Settings) picked something else:
    /// we report `.lost` instead of fighting that choice.
    @discardableResult
    static func verify() -> Health {
        guard isSupported, let id = UserDefaults.standard.string(forKey: activeAssetKey),
              FileManager.default.fileExists(atPath: videoURL(id).path) else { return .ok }
        guard storePoints(to: id) else {
            forget()
            return .lost
        }
        var repaired = false
        let registered = usesCatalogOverride
            ? (overrideIsOurs() && catalogContains(id))
            : manifestContains(id)
        if !registered {
            let title = Library.shared.all.first { $0.id == activeWallpaperID }?.name ?? "Kumo"
            _ = registerAsset(id, title: title)
            repaired = true
        }
        if repaired { restartAgent() }
        return repaired ? .repaired : .ok
    }

    /// Stops managing the system wallpaper without touching the user's current choice.
    static func forget() {
        if usesCatalogOverride { removeCatalogOverride() } else { removeFromManifest() }
        UserDefaults.standard.removeObject(forKey: activeAssetKey)
        UserDefaults.standard.removeObject(forKey: activeSourceKey)
    }

    // MARK: Deactivate / restore

    /// Removes Kumo's Aerial and puts the user's original wallpaper settings back.
    static func deactivate() {
        guard isActive else { return }
        let fm = FileManager.default
        let storeBackup = backupDir.appendingPathComponent("Index.plist")
        if fm.fileExists(atPath: storeBackup.path) {
            try? fm.removeItem(at: storeURL)
            try? fm.copyItem(at: storeBackup, to: storeURL)
        }
        removeFromManifest()
        if usesCatalogOverride { removeCatalogOverride() }
        UserDefaults.standard.removeObject(forKey: activeAssetKey)
        UserDefaults.standard.removeObject(forKey: activeSourceKey)
        restartAgent()
    }

    // MARK: Storage

    private static var preparedIDs: [String] {
        UserDefaults.standard.dictionaryRepresentation()
            .filter { $0.key.hasPrefix("nativeAerialAsset.") }.compactMap { $0.value as? String }
    }

    /// Bytes used by lock screen copies Kumo prepared.
    static var preparedSize: Int64 {
        preparedIDs.reduce(0) { total, id in
            total + Int64((try? videoURL(id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// Deletes prepared lock screen copies except the one in use. They're rebuilt when needed.
    static func clearPreparedCopies() {
        let active = UserDefaults.standard.string(forKey: activeAssetKey)
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix("nativeAerialAsset.") {
            guard let id = value as? String, id != active else { continue }
            try? FileManager.default.removeItem(at: videoURL(id))
            try? FileManager.default.removeItem(at: thumbURL(id))
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: Files

    static func videoURL(_ id: String) -> URL { videosDir.appendingPathComponent("\(id).mov") }
    static func thumbURL(_ id: String) -> URL { thumbsDir.appendingPathComponent("\(id).png") }

    private static func backupOnce() {
        let fm = FileManager.default
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let storeBackup = backupDir.appendingPathComponent("Index.plist")
        // Only back up a store that isn't already ours, so restore returns to the user's own setup.
        if !fm.fileExists(atPath: storeBackup.path), !storeUsesKumo() {
            try? fm.copyItem(at: storeURL, to: storeBackup)
        }
        let manifestBackup = backupDir.appendingPathComponent("entries.json")
        if !fm.fileExists(atPath: manifestBackup.path) {
            try? fm.copyItem(at: manifestURL, to: manifestBackup)
        }
    }

    /// Video only (aerials have no sound), HEVC in a .mov, which is what the Aerial player expects.
    private static func transcode(_ source: URL, to dest: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure.transcode("no video track")
        }
        let duration = try await asset.load(.duration)
        let transform = try await track.load(.preferredTransform)
        let composition = AVMutableComposition()
        guard let out = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.transcode("composition failed")
        }
        // macOS shows the clip's *first frame* as the still on the desktop and after unlocking,
        // and first frames are often fade-ins or the most compressed frame. Rotate the loop to
        // start a moment in: [lead, end] then [0, lead]. The loop point stays the same, so it's
        // still seamless.
        let lead = CMTimeMinimum(CMTime(seconds: 1, preferredTimescale: 600),
                                 CMTimeMultiplyByRatio(duration, multiplier: 1, divisor: 4))
        if lead > .zero && duration > lead {
            try out.insertTimeRange(CMTimeRange(start: lead, end: duration), of: track, at: .zero)
            try out.insertTimeRange(CMTimeRange(start: .zero, duration: lead), of: track, at: duration - lead)
        } else {
            try out.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        }
        out.preferredTransform = transform

        // Always re-encode: passthrough can only cut on keyframes, which would break the rotation.
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            throw Failure.transcode("export session unavailable")
        }
        try? FileManager.default.removeItem(at: dest)
        do {
            try await session.exportOneAtATime(to: dest, as: .mov)
        } catch {
            throw Failure.transcode(error.localizedDescription)
        }
    }

    private static func writeThumbnail(of video: URL, to png: URL) async {
        guard let cg = await SystemWallpaper.videoFrame(video, maxSize: CGSize(width: 640, height: 640)),
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: png, options: .atomic)
    }

    // MARK: Manifest (entries.json)

    private static func loadManifest() -> [String: Any] {
        guard let data = try? Data(contentsOf: manifestURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["version": 1, "categories": [Any](), "assets": [Any]()]
        }
        return root
    }

    private static func saveManifest(_ root: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) else { return false }
        try? FileManager.default.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: manifestURL, options: .atomic)) != nil
    }

    private static func manifestContains(_ id: String) -> Bool {
        let assets = loadManifest()["assets"] as? [[String: Any]] ?? []
        return assets.contains { $0["id"] as? String == id }
    }

    private static func registerAsset(_ id: String, title: String) -> Bool {
        guard usesCatalogOverride else { return writeManifest(assetID: id, title: title) }
        // Keep Apple's own manifest untouched on 27+ (and clean up anything older Kumo builds added).
        if manifestContains(id) || (loadManifest()["categories"] as? [[String: Any]] ?? []).contains(where: { $0["id"] as? String == categoryID }) {
            removeFromManifest()
        }
        var root = baseCatalog()
        addKumoEntries(to: &root, assetID: id, title: title)
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]) else { return false }
        try? FileManager.default.createDirectory(at: catalogURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: catalogURL, options: .atomic)) != nil else { return false }
        installCatalogOverride()
        return true
    }

    private static func writeManifest(assetID id: String, title: String) -> Bool {
        var root = loadManifest()
        addKumoEntries(to: &root, assetID: id, title: title)
        return saveManifest(root)
    }

    private static func addKumoEntries(to root: inout [String: Any], assetID id: String, title: String) {
        let thumb = thumbURL(id).absoluteString
        let sub: [String: Any] = [
            "id": subcategoryID,
            "localizedNameKey": "Kumo",
            "localizedDescriptionKey": "Live wallpapers from Kumo",
            "preferredOrder": 0,
            "previewImage": thumb,
            "representativeAssetID": id,
        ]
        let category: [String: Any] = [
            "id": categoryID,
            "localizedNameKey": "Kumo",
            "localizedDescriptionKey": "Live wallpapers from Kumo",
            "preferredOrder": -1,
            "previewImage": thumb,
            "representativeAssetID": id,
            "subcategories": [sub],
        ]
        let asset: [String: Any] = [
            "id": id,
            "accessibilityLabel": title,
            "localizedNameKey": title,
            "shotID": "KUMO_\(id.prefix(8))",
            "categories": [categoryID],
            "subcategories": [subcategoryID],
            "url-4K-SDR-240FPS": videoURL(id).absoluteString,
            "previewImage": thumb,
            "preferredOrder": 0,
            "includeInShuffle": false,
            "showInTopLevel": true,
            "pointsOfInterest": [String: Any](),
        ]
        var categories = (root["categories"] as? [[String: Any]] ?? []).filter { $0["id"] as? String != categoryID }
        categories.insert(category, at: 0)
        var assets = (root["assets"] as? [[String: Any]] ?? []).filter {
            !(($0["categories"] as? [String])?.contains(categoryID) ?? false)
        }
        assets.insert(asset, at: 0)
        root["categories"] = categories
        root["assets"] = assets
    }

    // MARK: Catalog override (macOS 27+)

    /// Apple's current catalog to build on: whatever another tool already overrides with,
    /// otherwise the catalog bundled in the Aerials extension, otherwise the downloaded manifest.
    private static func baseCatalog() -> [String: Any] {
        var candidates: [URL] = []
        if let previous = UserDefaults.standard.string(forKey: savedOverrideKey), !previous.isEmpty {
            candidates.append(URL(fileURLWithPath: previous))
        }
        candidates += [bundledCatalogURL, manifestURL]
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               root["assets"] is [Any] {
                return root
            }
        }
        return ["version": 1, "categories": [Any](), "assets": [Any]()]
    }

    private static func catalogContains(_ id: String) -> Bool {
        guard let data = try? Data(contentsOf: catalogURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (root["assets"] as? [[String: Any]] ?? []).contains { $0["id"] as? String == id }
    }

    private static func pref(_ key: String) -> Any? {
        CFPreferencesCopyAppValue(key as CFString, aerialDomain)
    }

    private static func setPref(_ key: String, _ value: Any?) {
        CFPreferencesSetAppValue(key as CFString, value as CFPropertyList?, aerialDomain)
        CFPreferencesAppSynchronize(aerialDomain)
    }

    private static func overrideIsOurs() -> Bool {
        (pref(overrideKey) as? String) == catalogURL.path && (pref(forceLocalKey) as? Bool) == true
    }

    private static func installCatalogOverride() {
        let defaults = UserDefaults.standard
        // Remember someone else's override (e.g. a tweak the user made) so we can put it back.
        if defaults.object(forKey: savedOverrideKey) == nil {
            let current = pref(overrideKey) as? String
            defaults.set(current == catalogURL.path ? "" : (current ?? ""), forKey: savedOverrideKey)
            defaults.set((pref(forceLocalKey) as? Bool) ?? false, forKey: savedForceKey)
        }
        setPref(overrideKey, catalogURL.path)
        setPref(forceLocalKey, true)
    }

    private static func removeCatalogOverride() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: savedOverrideKey) ?? ""
        setPref(overrideKey, previous.isEmpty ? nil : previous)
        setPref(forceLocalKey, defaults.bool(forKey: savedForceKey) ? true : nil)
        defaults.removeObject(forKey: savedOverrideKey)
        defaults.removeObject(forKey: savedForceKey)
        try? FileManager.default.removeItem(at: catalogURL)
    }

    private static func removeFromManifest() {
        var root = loadManifest()
        root["categories"] = (root["categories"] as? [[String: Any]] ?? []).filter { $0["id"] as? String != categoryID }
        root["assets"] = (root["assets"] as? [[String: Any]] ?? []).filter {
            !(($0["categories"] as? [String])?.contains(categoryID) ?? false)
        }
        _ = saveManifest(root)
    }

    private static func isCached(_ id: String) -> Bool {
        UserDefaults.standard.dictionaryRepresentation()
            .contains { $0.key.hasPrefix("nativeAerialAsset.v2.") && ($0.value as? String) == id }
    }

    /// Drops videos prepared by Kumo 1.0 (they started on the raw first frame).
    private static func removeLegacyAssets() {
        let defaults = UserDefaults.standard
        let active = defaults.string(forKey: activeAssetKey)
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix("nativeAerialAsset.") && !key.hasPrefix("nativeAerialAsset.v2.") {
            if let id = value as? String, id != active {
                try? FileManager.default.removeItem(at: videoURL(id))
                try? FileManager.default.removeItem(at: thumbURL(id))
            }
            defaults.removeObject(forKey: key)
        }
    }

    /// Deletes prepared videos for wallpapers that are no longer active, keeping a small cache.
    private static func pruneUnusedAssets(keeping id: String) {
        let defaults = UserDefaults.standard
        let cached = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("nativeAerialAsset.") }
        guard cached.count > 5 else { return }
        for (key, value) in cached {
            guard let other = value as? String, other != id else { continue }
            try? FileManager.default.removeItem(at: videoURL(other))
            try? FileManager.default.removeItem(at: thumbURL(other))
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: Store (Index.plist)

    private static func loadStore() -> [String: Any]? {
        guard let data = try? Data(contentsOf: storeURL) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
    }

    private static func configData(_ id: String) -> Data? {
        try? PropertyListSerialization.data(fromPropertyList: ["assetID": id], format: .binary, options: 0)
    }

    private static func assetID(inChoice choice: [String: Any]) -> String? {
        guard choice["Provider"] as? String == provider, let data = choice["Configuration"] as? Data,
              let config = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { return nil }
        return config["assetID"] as? String
    }

    private static func storeChoices(_ store: [String: Any]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let choices = (dict["Content"] as? [String: Any])?["Choices"] as? [[String: Any]] {
                    out += choices
                }
                dict.values.forEach(walk)
            }
        }
        walk(store)
        return out
    }

    private static func storeUsesKumo() -> Bool {
        guard let store = loadStore() else { return false }
        let ours = Set(UserDefaults.standard.dictionaryRepresentation()
            .filter { $0.key.hasPrefix("nativeAerialAsset.") }.compactMap { $0.value as? String })
        return storeChoices(store).contains { assetID(inChoice: $0).map(ours.contains) ?? false }
    }

    /// True if the current wallpaper choice for any display or Space is our Aerial.
    private static func storePoints(to id: String) -> Bool {
        guard let store = loadStore() else { return false }
        var scopes: [Any] = []
        if let all = store["AllSpacesAndDisplays"] { scopes.append(all) }
        if let displays = store["Displays"] as? [String: Any] { scopes += Array(displays.values) }
        return scopes.contains { scope in storeChoices(["s": scope]).contains { assetID(inChoice: $0) == id } }
    }

    /// Makes the Kumo aerial the wallpaper for desktop and lock screen on every display and Space.
    private static func writeStore(assetID id: String) -> Bool {
        guard var store = loadStore(), let config = configData(id) else { return false }
        let now = Date()
        let content: [String: Any] = [
            "Choices": [["Provider": provider, "Files": [Any](), "Configuration": config]],
            "Shuffle": "$null",
        ]
        let project: [String: Any] = ["Content": content, "LastSet": now, "LastUse": now]
        let entry: [String: Any] = ["Type": "linked", "Linked": project]

        store["AllSpacesAndDisplays"] = entry
        store["SystemDefault"] = entry
        if var displays = store["Displays"] as? [String: Any] {
            for key in displays.keys { displays[key] = entry }
            store["Displays"] = displays
        }
        if var spaces = store["Spaces"] as? [String: Any] {
            for key in spaces.keys {
                guard var space = spaces[key] as? [String: Any] else { continue }
                if space["Default"] != nil { space["Default"] = entry }
                if var displays = space["Displays"] as? [String: Any] {
                    for d in displays.keys { displays[d] = entry }
                    space["Displays"] = displays
                }
                spaces[key] = space
            }
            store["Spaces"] = spaces
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: store, format: .binary, options: 0) else { return false }
        return (try? data.write(to: storeURL, options: .atomic)) != nil
    }

    static func restartAgent() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["WallpaperAgent", "WallpaperAerialsExtension"]
        try? p.run()
        p.waitUntilExit()
    }
}
