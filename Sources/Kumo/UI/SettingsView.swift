import ServiceManagement
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general = "General"
    case wallpaper = "Wallpaper"
    case widgets = "Widgets"
    case performance = "Performance"
    case lockScreen = "Lock Screen"
    case downloads = "Downloads & Storage"
    case updates = "Updates"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: "gearshape.fill"
        case .wallpaper: "photo.fill.on.rectangle.fill"
        case .widgets: "square.grid.2x2.fill"
        case .performance: "bolt.fill"
        case .lockScreen: "lock.fill"
        case .downloads: "arrow.down.circle.fill"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .wallpaper: Color(hex: 0x8b6cff)
        case .widgets: Color(hex: 0x14b8a6)
        case .performance: .orange
        case .lockScreen: Color(hex: 0x2f7bff)
        case .downloads: .green
        case .updates: .pink
        }
    }
}

/// Two-column settings: a sidebar of panes and a grouped form for the selected one.
struct SettingsView: View {
    var onDone: () -> Void = {}
    @State private var pane: SettingsPane

    init(initialPane: SettingsPane = .general, onDone: @escaping () -> Void = {}) {
        _pane = State(initialValue: initialPane)
        self.onDone = onDone
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings")
                    .font(.system(size: 22, weight: .bold))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                ForEach(SettingsPane.allCases) { p in
                    SidebarRow(pane: p, selected: pane == p) {
                        withAnimation(.easeOut(duration: 0.15)) { pane = p }
                    }
                }
                Spacer()
                Text("Kumo \(Updater.shared.currentVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
            }
            .padding(16)
            .frame(width: 244)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.white.opacity(0.03))

            Divider()

            VStack(spacing: 0) {
                HStack {
                    Label(pane.rawValue, systemImage: pane.icon)
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Button("Done", action: onDone).keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)

                Group {
                    switch pane {
                    case .general: GeneralPane()
                    case .wallpaper: WallpaperPane()
                    case .widgets: WidgetsPane()
                    case .performance: PerformancePane()
                    case .lockScreen: LockScreenPane()
                    case .downloads: DownloadsPane()
                    case .updates: UpdatesPane()
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .id(pane)
                .transition(.opacity)
            }
        }
    }
}

private struct SidebarRow: View {
    let pane: SettingsPane
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: pane.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(pane.tint))
                Text(pane.rawValue).font(.system(size: 14, weight: selected ? .semibold : .regular))
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.white.opacity(0.12) : (hover ? Color.white.opacity(0.05) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - General

private struct GeneralPane: View {
    @AppStorage(Settings.showDockIcon) private var showDockIcon = false
    @AppStorage(Settings.openWindowAtLaunch) private var openWindowAtLaunch = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Launch Kumo at login", isOn: $launchAtLogin)
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
                Toggle("Open the Kumo window when Kumo starts (not at login)", isOn: $openWindowAtLaunch)
            } header: {
                Text("Startup")
            } footer: {
                Text("Turn off \"Open the Kumo window\" to start quietly in the menu bar, for example when launching at login.")
            }

            Section {
                Toggle("Show Kumo in the Dock", isOn: $showDockIcon)
            } header: {
                Text("App")
            } footer: {
                Text("Kumo always has a menu bar icon. The Dock icon is optional.")
            }

            Section("Library") {
                LabeledContent("Library folder") {
                    Button("Show in Finder") { NSWorkspace.shared.open(Library.baseDir) }
                }
            }
        }
        .onChange(of: showDockIcon) { AppPresence.applyDockIcon() }
        .onChange(of: launchAtLogin) { _, on in
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginError = nil
            } catch {
                loginError = "Couldn't change the login item: \(error.localizedDescription). Move Kumo to Applications and try again."
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }
}

// MARK: - Wallpaper

private struct WallpaperPane: View {
    @EnvironmentObject private var engine: WallpaperEngine
    @AppStorage(Settings.scaling) private var scaling = Scaling.fill.rawValue
    @AppStorage(Settings.dim) private var dim = 0.0
    @AppStorage(Settings.sound) private var sound = false
    @AppStorage(Settings.volume) private var volume = 0.5
    @AppStorage(Settings.speed) private var speed = 1.0
    @AppStorage(Settings.frameRate) private var frameRate = 0
    @AppStorage(Settings.displays) private var displays = DisplayMode.all.rawValue
    @AppStorage(Settings.rotateMinutes) private var rotateMinutes = 0
    @AppStorage(Settings.rotateSource) private var rotateSource = RotateSource.all.rawValue

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Scaling", selection: $scaling) {
                    ForEach(Scaling.allCases) { Text($0.title).tag($0.rawValue) }
                }
                LabeledContent("Dim wallpaper") {
                    HStack {
                        Slider(value: $dim, in: 0...0.7)
                            .frame(maxWidth: 220)
                        Text("\(Int(dim * 100))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                Picker("Show on", selection: $displays) {
                    ForEach(DisplayMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }

            Section {
                Toggle("Play sound", isOn: $sound)
                LabeledContent("Volume") {
                    HStack {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                        Slider(value: $volume, in: 0...1).frame(maxWidth: 200)
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                    }
                }
                .disabled(!sound)
                Picker("Frame rate", selection: $frameRate) {
                    Text("Original").tag(0)
                    Text("60 fps").tag(60)
                    Text("30 fps").tag(30)
                    Text("24 fps").tag(24)
                    Text("15 fps (lightest)").tag(15)
                }
                LabeledContent("Playback speed") {
                    HStack {
                        Slider(value: $speed, in: 0.25...2, step: 0.25)
                            .frame(maxWidth: 220)
                        Text(String(format: "%.2g×", speed))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text("Lower frame rates use less energy: the optimized copy is made at this rate, so fewer frames are decoded at all. A cap above the video's own rate keeps it as it is.")
            }

            Section("Rotation") {
                Picker("Change wallpaper automatically", selection: $rotateMinutes) {
                    Text("Never").tag(0)
                    Text("Every 15 minutes").tag(15)
                    Text("Every 30 minutes").tag(30)
                    Text("Every hour").tag(60)
                    Text("Every 3 hours").tag(180)
                    Text("Every day").tag(1440)
                }
                Picker("Pick from", selection: $rotateSource) {
                    ForEach(RotateSource.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .disabled(rotateMinutes == 0)
            }
        }
        .onChange(of: scaling) { engine.applyLiveSettings() }
        .onChange(of: dim) { engine.applyLiveSettings() }
        .onChange(of: sound) { engine.applyLiveSettings() }
        .onChange(of: volume) { engine.applyLiveSettings() }
        .onChange(of: speed) { engine.reloadContent() }
        .onChange(of: frameRate) { engine.reloadContent() }
        .onChange(of: displays) { engine.refreshDisplays() }
        .onChange(of: rotateMinutes) { engine.rescheduleRotation() }
    }
}

// MARK: - Widgets

private struct WidgetsPane: View {
    @AppStorage(Settings.widgetsEnabled) private var enabled = false
    @AppStorage(Settings.widgetStyle) private var style = WidgetStyle.glass.rawValue
    @AppStorage(Settings.widgetSize) private var size = WidgetSize.medium.rawValue
    @AppStorage(Settings.widgetTint) private var tint = 0
    @AppStorage(Settings.widgetAccent) private var accent = WidgetAccent.standard.rawValue
    @AppStorage(Settings.widgetsLocked) private var locked = false
    @AppStorage(Settings.clock24h) private var use24h = false
    @AppStorage(Settings.clockSeconds) private var seconds = false
    @AppStorage(WidgetKind.weather.enabledKey) private var weatherOn = false
    @AppStorage(WidgetKind.worldClock.enabledKey) private var worldOn = false
    @AppStorage(WidgetKind.countdown.enabledKey) private var countdownOn = false
    @AppStorage(WidgetKind.upNext.enabledKey) private var upNextOn = true
    @AppStorage(WidgetKind.calendar.enabledKey) private var calendarOn = true
    @AppStorage(Settings.weatherCity) private var city = ""
    @AppStorage(Settings.weatherFahrenheit) private var fahrenheit = false
    @AppStorage(Settings.worldClocks[0]) private var z1 = "America/New_York"
    @AppStorage(Settings.worldClocks[1]) private var z2 = "Europe/London"
    @AppStorage(Settings.worldClocks[2]) private var z3 = "Asia/Tokyo"
    @AppStorage(Settings.countdownTitle) private var countdownTitle = "New Year"
    @AppStorage(Settings.countdownDate) private var countdownDate = 0.0
    @AppStorage(WidgetKind.reminders.enabledKey) private var remindersOn = false
    @AppStorage(WidgetKind.photo.enabledKey) private var photoOn = false
    @AppStorage(Settings.widgetFocus) private var focus = WidgetFocus.keep.rawValue
    @AppStorage(Settings.photoFolder) private var photoFolder = ""
    @AppStorage(Settings.photoInterval) private var photoInterval = 15
    @ObservedObject private var events = EventsStore.shared
    @ObservedObject private var reminders = RemindersStore.shared
    @State private var cityDraft = ""

    var body: some View {
        Form {
            Section {
                Toggle("Show widgets on the desktop", isOn: $enabled)
            } footer: {
                Text("Widgets sit on your desktop above the wallpaper and icons, and below your windows. Drag one to move it, click one to open its app (events open in Calendar, calls get a Join button, the calendar flips through months), and right-click one to give it its own style, tint, size and accent color. The accent color is used for the calendar's month and today, headers and the music progress bar. Click the sticky note to type in it.")
            }

            Section("Widgets") {
                ForEach(WidgetKind.allCases) { kind in
                    WidgetToggle(kind: kind)
                }
            }
            .disabled(!enabled)

            Section {
                Picker("Style", selection: $style) {
                    ForEach(WidgetStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Size", selection: $size) {
                    ForEach(WidgetSize.allCases) { Text($0.title).tag($0.rawValue) }
                }
                LabeledContent("Tint") {
                    HStack(spacing: 8) {
                        ForEach(WidgetTint.allCases.filter { $0 != .artwork }) { t in
                            Button { tint = t.rawValue } label: {
                                Circle()
                                    .fill(t == .none ? AnyShapeStyle(Color.white.opacity(0.15))
                                          : t == .wallpaper ? AnyShapeStyle(AngularGradient(colors: [.pink, .orange, .yellow, .green, .blue, .purple, .pink], center: .center))
                                          : AnyShapeStyle(t.swatch))
                                    .frame(width: 20, height: 20)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: tint == t.rawValue ? 2 : 0))
                            }
                            .buttonStyle(.plain)
                            .help(t.title)
                        }
                    }
                }
                .disabled(style == WidgetStyle.minimal.rawValue)
                LabeledContent("Accent color") {
                    HStack(spacing: 8) {
                        ForEach(WidgetAccent.allCases) { a in
                            Button { accent = a.rawValue } label: {
                                Circle()
                                    .fill(a == .wallpaper ? AnyShapeStyle(AngularGradient(colors: [.pink, .orange, .yellow, .green, .blue, .purple, .pink], center: .center))
                                          : AnyShapeStyle(a.swatch))
                                    .frame(width: 20, height: 20)
                                    .overlay {
                                        if a == .standard {
                                            Image(systemName: "circle.lefthalf.filled").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                        }
                                    }
                                    .overlay(Circle().strokeBorder(a == .white ? Color.gray.opacity(0.5) : .clear, lineWidth: 1))
                                    .overlay(Circle().inset(by: -3).strokeBorder(Color.accentColor, lineWidth: accent == a.rawValue ? 2 : 0))
                            }
                            .buttonStyle(.plain)
                            .help(a == .standard ? "Standard (each widget's own color)" : a.title)
                        }
                    }
                }
                Picker("When an app is in front", selection: $focus) {
                    ForEach(WidgetFocus.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Lock widgets in place", isOn: $locked)
                Button("Reset Positions") { WidgetManager.shared.resetPositions() }
            } header: {
                Text("Look")
            } footer: {
                Text(liquidGlassNote)
            }
            .disabled(!enabled)

            Section("Clock") {
                Toggle("24-hour time", isOn: $use24h)
                Toggle("Show seconds", isOn: $seconds)
            }
            .disabled(!enabled)

            if upNextOn || calendarOn {
                Section {
                    LabeledContent("Calendar access") {
                        if events.authorized {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if events.status == .notDetermined {
                            Button("Allow Access") { events.requestAccess() }
                        } else {
                            Button("Open Privacy Settings") { events.openPrivacySettings() }
                        }
                    }
                } header: {
                    Text("Calendar and Up Next")
                } footer: {
                    Text("Events come from the calendars in the Calendar app, including iCloud, Google and Exchange accounts. They never leave your Mac.")
                }
            }

            if remindersOn {
                Section {
                    LabeledContent("Reminders access") {
                        if reminders.authorized {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if reminders.status == .notDetermined {
                            Button("Allow Access") { reminders.requestAccess() }
                        } else {
                            Button("Open Privacy Settings") { reminders.openPrivacySettings() }
                        }
                    }
                } header: {
                    Text("Reminders")
                } footer: {
                    Text("Shows your open reminders, overdue first. Click the circle to mark one done.")
                }
            }

            if photoOn {
                Section {
                    LabeledContent("Folder") {
                        HStack {
                            Text(photoFolder.isEmpty ? "None" : (photoFolder as NSString).lastPathComponent)
                                .foregroundStyle(.secondary)
                            Button("Choose…") { PhotoStore.shared.chooseFolder() }
                        }
                    }
                    Picker("Change photo", selection: $photoInterval) {
                        Text("Every minute").tag(1)
                        Text("Every 5 minutes").tag(5)
                        Text("Every 15 minutes").tag(15)
                        Text("Every hour").tag(60)
                    }
                } header: {
                    Text("Photo Frame")
                } footer: {
                    Text("Hover the photo and click the arrow to skip to the next one.")
                }
            }

            if weatherOn {
                Section {
                    TextField("City", text: $cityDraft, prompt: Text("e.g. Tokyo"))
                        .onSubmit { city = cityDraft }
                    Picker("Units", selection: $fahrenheit) {
                        Text("Celsius").tag(false)
                        Text("Fahrenheit").tag(true)
                    }
                } header: {
                    Text("Weather")
                } footer: {
                    Text("Press Return to save the city. Weather comes from Open-Meteo, which only receives the city name.")
                }
            }

            if worldOn {
                Section("World Clock") {
                    cityPicker("First city", $z1)
                    cityPicker("Second city", $z2)
                    cityPicker("Third city", $z3)
                }
            }

            if countdownOn {
                Section("Countdown") {
                    TextField("Title", text: $countdownTitle)
                    DatePicker("Date", selection: Binding(
                        get: { countdownDate > 0 ? Date(timeIntervalSinceReferenceDate: countdownDate) : nextNewYear },
                        set: { countdownDate = $0.timeIntervalSinceReferenceDate }))
                }
            }
        }
        .onAppear { cityDraft = city }
        .onChange(of: focus) { WidgetManager.shared.applyFocus(animated: true) }
        .onChange(of: photoInterval) { if photoOn { PhotoStore.shared.setRunning(true) } }
        .onChange(of: city) { Task { await WeatherStore.shared.refresh() } }
        .onChange(of: fahrenheit) { Task { await WeatherStore.shared.refresh() } }
        .onChange(of: enabled) { WidgetManager.shared.refresh() }
        .onChange(of: style) { WidgetManager.shared.refresh() }
        .onChange(of: size) { WidgetManager.shared.refresh() }
        .onChange(of: tint) { WidgetManager.shared.refresh() }
    }

    private func cityPicker(_ title: String, _ zone: Binding<String>) -> some View {
        Picker(title, selection: zone) {
            ForEach(WorldCities.all, id: \.zone) { Text($0.name).tag($0.zone) }
        }
    }

    private var nextNewYear: Date {
        let cal = Calendar.current
        return cal.date(from: DateComponents(year: cal.component(.year, from: .now) + 1, month: 1, day: 1)) ?? .now
    }

    private var liquidGlassNote: String {
        if #available(macOS 26.0, *) {
            return "Liquid Glass and Clear Glass use the system glass material, which refracts your live wallpaper."
        }
        return "Liquid Glass needs macOS 26 or later. On this Mac it falls back to Frosted."
    }
}

private struct WidgetToggle: View {
    let kind: WidgetKind
    @AppStorage private var on: Bool

    init(kind: WidgetKind) {
        self.kind = kind
        _on = AppStorage(wrappedValue: false, kind.enabledKey)
    }

    var body: some View {
        Toggle(isOn: $on) { Label(kind.title, systemImage: kind.icon) }
            .onChange(of: on) { WidgetManager.shared.refresh() }
    }
}

// MARK: - Performance

private struct PerformancePane: View {
    @EnvironmentObject private var engine: WallpaperEngine
    @AppStorage(Settings.pauseWhenCovered) private var pauseWhenCovered = true
    @AppStorage(Settings.playOnShowDesktop) private var playOnShowDesktop = true
    @AppStorage(Settings.batteryMode) private var batteryMode = BatteryMode.keep.rawValue
    @AppStorage(Settings.videoQuality) private var quality = VideoQuality.display.rawValue
    @AppStorage(Settings.pauseOnLowPower) private var pauseOnLowPower = true
    @AppStorage(Settings.pauseWhenAway) private var pauseWhenAway = true
    @AppStorage(Settings.awayMinutes) private var awayMinutes = 5
    @AppStorage(Settings.hoverPreviews) private var hoverPreviews = true

    var body: some View {
        Form {
            Section {
                Picker("Video quality", selection: $quality) {
                    ForEach(VideoQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("On battery power", selection: $batteryMode) {
                    ForEach(BatteryMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if engine.optimizing {
                    Label("Optimizing the current video…", systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Energy")
            } footer: {
                Text("Kumo makes a one-time copy of each video at your display's size (HEVC, about 5 seconds) instead of decoding a 4K file for a smaller screen. That roughly halves the video work. \"1080p\" is lighter still.")
            }

            Section {
                Toggle("When windows cover the desktop", isOn: $pauseWhenCovered)
                if pauseWhenCovered {
                    Toggle("Keep moving when you show the desktop", isOn: $playOnShowDesktop)
                }
                Toggle("When you're away from the Mac", isOn: $pauseWhenAway)
                if pauseWhenAway {
                    Picker("Away after", selection: $awayMinutes) {
                        ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                }
                Toggle("In Low Power Mode", isOn: $pauseOnLowPower)
            } header: {
                Text("Pause the wallpaper")
            } footer: {
                Text("\"Cover\" includes a maximized window that leaves only the menu bar or Dock showing. \"Keep moving\" starts the wallpaper as soon as a hot corner or Show Desktop slides your windows away. \"Away\" means no mouse or keyboard input; it starts again the moment you touch anything. Kumo always pauses while the screen is locked or asleep.")
            }

            Section {
                Toggle("Play previews when hovering cards", isOn: $hoverPreviews)
            } header: {
                Text("Browsing")
            } footer: {
                Text("Turn off to save data and battery while browsing.")
            }
        }
        .onChange(of: pauseWhenCovered) { engine.updatePause() }
        .onChange(of: playOnShowDesktop) { engine.updatePause() }
        .onChange(of: batteryMode) { engine.reloadContent() }
        .onChange(of: quality) { engine.reloadContent() }
        .onChange(of: pauseOnLowPower) { engine.updatePause() }
    }
}

// MARK: - Lock Screen

private struct LockScreenPane: View {
    @EnvironmentObject private var engine: WallpaperEngine
    @AppStorage(Settings.nativeLockScreen) private var nativeLockScreen = true
    @AppStorage(Settings.syncSystemWallpaper) private var syncSystem = true

    var body: some View {
        Form {
            if NativeAerial.isSupported {
                Section {
                    Toggle("Live lock screen for video wallpapers", isOn: $nativeLockScreen)
                    if engine.preparingNative {
                        Label("Preparing video for the lock screen…", systemImage: "hourglass")
                    } else if engine.nativeActive {
                        Label("Live on your lock screen", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                } header: {
                    Text("Live Lock Screen")
                } footer: {
                    Text("Video wallpapers are added to macOS as a native Aerial named \"Kumo\", so the system plays them live on the lock screen and when you unlock. Kumo plays them on your desktop.")
                }
            }

            Section {
                Toggle("Use a still of the wallpaper for the lock screen", isOn: $syncSystem)
                Button("Update Lock Screen Picture Now") { engine.syncLockScreen() }
            } header: {
                Text("Still Picture")
            } footer: {
                Text("For GIFs and images (and videos when Live Lock Screen is off), Kumo sets a high-resolution still as your system picture. It shows on the lock screen, the login window, in Mission Control and whenever Kumo isn't running.")
            }

            Section {
                Button("Restore Original Wallpaper") { engine.restoreOriginalWallpaper() }
            } footer: {
                Text("Puts back the wallpaper and lock screen you had before Kumo.")
            }
        }
        .onChange(of: nativeLockScreen) { if let wp = engine.current { engine.applyLockScreen(wp) } }
    }
}

// MARK: - Downloads & Storage

private struct DownloadsPane: View {
    @EnvironmentObject private var engine: WallpaperEngine
    @EnvironmentObject private var library: Library
    @ObservedObject private var store = MotionBGsStore.shared
    @AppStorage(Settings.autoSetAfterDownload) private var autoSet = true
    @State private var mediaSize: Int64 = 0
    @State private var preparedSize: Int64 = 0
    @State private var cacheSize: Int64 = 0
    @State private var optimizedSize: Int64 = 0
    @State private var confirmDeleteAll = false

    var body: some View {
        Form {
            Section("Downloads") {
                Picker("Default quality", selection: $store.quality) {
                    ForEach(MBQuality.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Set as wallpaper when a download finishes", isOn: $autoSet)
            }

            Section {
                LabeledContent("Wallpapers (\(library.custom.count))", value: format(mediaSize))
                if NativeAerial.isSupported {
                    LabeledContent("Lock screen copies") {
                        HStack {
                            Text(format(preparedSize)).foregroundStyle(.secondary)
                            Button("Clean Up") { NativeAerial.clearPreparedCopies(); refresh() }
                        }
                    }
                }
                LabeledContent("Optimized copies") {
                    HStack {
                        Text(format(optimizedSize)).foregroundStyle(.secondary)
                        Button("Clean Up") { VideoOptimizer.clearAll(); refresh(); engine.reloadContent() }
                    }
                }
                LabeledContent("Image cache") {
                    HStack {
                        Text(format(cacheSize)).foregroundStyle(.secondary)
                        Button("Clear") { ImageCache.shared.clear(); refresh() }
                    }
                }
            } header: {
                Text("Storage")
            } footer: {
                Text("Lock screen and optimized copies are converted versions of your video wallpapers. They're rebuilt automatically when needed. Online wallpapers come from MotionBGs; the artwork belongs to its creators and is for personal use.")
            }

            Section {
                Button("Show Library in Finder") { NSWorkspace.shared.open(Library.mediaDir) }
                Button("Delete All Downloads…", role: .destructive) { confirmDeleteAll = true }
                    .foregroundStyle(.red)
                    .disabled(library.custom.isEmpty)
            }
        }
        .task { refresh() }
        .confirmationDialog("Delete all \(library.custom.count) downloaded and imported wallpapers?",
                            isPresented: $confirmDeleteAll) {
            Button("Delete All", role: .destructive) {
                engine.removeAllWallpapers()
                refresh()
            }
        } message: {
            Text("This frees \(format(mediaSize + preparedSize)). Your original wallpaper is put back.")
        }
    }

    private func refresh() {
        mediaSize = Library.mediaSize
        preparedSize = NativeAerial.preparedSize
        cacheSize = ImageCache.diskSize
        optimizedSize = VideoOptimizer.size
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Updates

private struct UpdatesPane: View {
    var body: some View {
        Form { UpdatesSection() }
    }
}

struct UpdatesSection: View {
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        Section {
            LabeledContent("Version", value: updater.currentVersion)
            Toggle("Download updates automatically", isOn: Binding(
                get: { updater.automaticallyDownloads },
                set: { updater.automaticallyDownloads = $0 }))
            HStack {
                switch updater.state {
                case .checking:
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                case .downloading(let v, let p):
                    ProgressView(value: p).frame(width: 140)
                    Text("Downloading \(v)").foregroundStyle(.secondary)
                case .ready(let r):
                    Text("Kumo \(r.version) is ready.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart to Update") { updater.installAndRelaunch() }
                        .buttonStyle(.borderedProminent)
                case .upToDate:
                    Label("You're up to date", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed(let msg):
                    Text(msg).foregroundStyle(.red).font(.caption)
                case .idle:
                    EmptyView()
                }
                if updater.readyRelease == nil {
                    Spacer()
                    Button("Check Now") { Task { await updater.check(userInitiated: true) } }
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Kumo checks GitHub Releases (github.com/\(Updater.repo)) at launch and every 6 hours. Updates are verified against their SHA-256 checksum before installing.")
        }
    }
}
