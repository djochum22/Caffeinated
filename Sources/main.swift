// Caffeinated — a coffee-themed menu bar app that keeps your Mac awake
// by running `caffeinate -dis` (display, idle, and system sleep prevented).
// Click the cup in the menu bar to open a small popover UI.

import AppKit
import SwiftUI
import ServiceManagement

// MARK: - Brews (preset durations)

struct Brew: Identifiable {
    let id: String
    let symbol: String
    let seconds: Int?   // nil = until stopped
    let label: String
    var name: String { id }
}

let brews: [Brew] = [
    Brew(id: "Espresso",     symbol: "cup.and.saucer",      seconds: 15 * 60,     label: "15m"),
    Brew(id: "Cortado",      symbol: "cup.and.saucer.fill", seconds: 30 * 60,     label: "30m"),
    Brew(id: "Latte",        symbol: "mug",                 seconds: 60 * 60,     label: "1h"),
    Brew(id: "Cappuccino",   symbol: "mug.fill",            seconds: 2 * 60 * 60, label: "2h"),
    Brew(id: "French Press", symbol: "flame",               seconds: 4 * 60 * 60, label: "4h"),
    Brew(id: "Cold Brew",    symbol: "snowflake",           seconds: 8 * 60 * 60, label: "8h"),
]
let bottomless = Brew(id: "Bottomless Cup", symbol: "infinity", seconds: nil, label: "until stopped")

// MARK: - Helpers

/// Parses "90", "90m", "2h", "1h30m", "1:30" into seconds.
func parseDuration(_ raw: String) -> Int? {
    let s = raw.lowercased().replacingOccurrences(of: " ", with: "")
    guard !s.isEmpty else { return nil }

    if s.contains(":") {
        let parts = s.split(separator: ":").map { Int($0) }
        guard parts.count == 2, let h = parts[0], let m = parts[1], h >= 0, m >= 0 else { return nil }
        let total = h * 3600 + m * 60
        return total > 0 ? total : nil
    }
    if let minutes = Int(s) { return minutes > 0 ? minutes * 60 : nil }

    var total = 0
    var number = ""
    var sawUnit = false
    for ch in s {
        if ch.isNumber {
            number.append(ch)
        } else {
            guard let n = Int(number) else { return nil }
            switch ch {
            case "h": total += n * 3600
            case "m": total += n * 60
            case "s": total += n
            default: return nil
            }
            number = ""
            sawUnit = true
        }
    }
    if !number.isEmpty { // trailing bare number after a unit, e.g. "1h30" → minutes
        guard sawUnit, let n = Int(number) else { return nil }
        total += n * 60
    }
    return total > 0 ? total : nil
}

func formatClock(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func formatShort(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60
    switch (h, m) {
    case (0, _): return "\(max(m, 1))m"
    case (_, 0): return "\(h)h"
    default:     return "\(h)h \(m)m"
    }
}

// MARK: - Coffee palette (adapts to light / dark mode)

extension Color {
    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }

    static let cream    = dynamic(light: rgb(250, 243, 232), dark: rgb(38, 26, 19))     // background
    static let foam     = dynamic(light: rgb(255, 251, 245), dark: rgb(56, 40, 30))     // cards
    static let bean     = dynamic(light: rgb(61, 36, 21),    dark: rgb(245, 232, 214))  // main text
    static let roast    = dynamic(light: rgb(140, 98, 70),   dark: rgb(196, 164, 136))  // secondary text
    static let caramel  = dynamic(light: rgb(196, 120, 58),  dark: rgb(222, 150, 84))   // accent
    static let espresso = dynamic(light: rgb(92, 56, 34),    dark: rgb(170, 112, 70))   // buttons
    static let crema    = Color(nsColor: rgb(255, 248, 238))                          // text on dark buttons
    static let grounds  = dynamic(light: rgb(230, 214, 196), dark: rgb(74, 54, 41))     // borders / tracks
}

// MARK: - Brew controller (owns the caffeinate process)

@MainActor
final class BrewController: ObservableObject {
    @Published private(set) var activeName: String?
    @Published private(set) var startDate: Date?
    @Published private(set) var endDate: Date?
    @Published var showCountdown: Bool {
        didSet { UserDefaults.standard.set(showCountdown, forKey: "showCountdownInMenuBar"); onChange?() }
    }
    @Published private(set) var openAtLogin = SMAppService.mainApp.status == .enabled
    @Published var errorMessage: String?

    var onChange: (() -> Void)?
    private var process: Process?
    private var ticker: Timer?

    var isBrewing: Bool { process?.isRunning == true }

    init() {
        showCountdown = UserDefaults.standard.object(forKey: "showCountdownInMenuBar") as? Bool ?? true
    }

    func remaining(at now: Date = Date()) -> Int? {
        guard let endDate else { return nil }
        return max(0, Int(endDate.timeIntervalSince(now).rounded(.up)))
    }

    /// 0…1 fraction of the brew still left (1 = just started).
    func fractionLeft(at now: Date = Date()) -> Double {
        guard let startDate, let endDate else { return 1 }
        let total = endDate.timeIntervalSince(startDate)
        return total > 0 ? max(0, min(1, endDate.timeIntervalSince(now) / total)) : 0
    }

    func start(seconds: Int?, name: String) {
        stop()

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        // -w <our pid>: caffeinate exits by itself if this app ever dies unexpectedly.
        var args = ["-dis", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        if let seconds { args += ["-t", String(seconds)] }
        p.arguments = args
        p.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.process === finished else { return }
                self.ended()
            }
        }

        do {
            try p.run()
        } catch {
            errorMessage = "Couldn't start caffeinate: \(error.localizedDescription)"
            return
        }

        errorMessage = nil
        process = p
        activeName = name
        startDate = Date()
        endDate = seconds.map { Date().addingTimeInterval(TimeInterval($0)) }

        if endDate != nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
        onChange?()
    }

    func stop() {
        if let p = process, p.isRunning { p.terminate() }
        ended()
    }

    private func ended() {
        process = nil
        activeName = nil
        startDate = nil
        endDate = nil
        ticker?.invalidate()
        ticker = nil
        onChange?()
    }

    private func tick() {
        if let r = remaining(), r <= 0 { stop() } else { onChange?() }
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            errorMessage = nil
        } catch {
            errorMessage = "Open at Login failed — move the app to Applications first."
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Views

struct SteamView: View {
    var active: Bool
    @State private var rise = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { i in
                Capsule()
                    .fill(Color.roast.opacity(0.5))
                    .frame(width: 3, height: 10)
                    .offset(y: rise ? -6 : 2)
                    .opacity(rise ? 0 : 0.9)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false).delay(Double(i) * 0.35), value: rise)
            }
        }
        .frame(height: 16)
        .opacity(active ? 1 : 0)
        .onAppear { rise = true }
    }
}

struct HeroView: View {
    @ObservedObject var brew: BrewController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 16) {
                ZStack {
                    Circle().stroke(Color.grounds, lineWidth: 6)
                    Circle()
                        .trim(from: 0, to: brew.isBrewing ? brew.fractionLeft(at: context.date) : 0)
                        .stroke(Color.caramel, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 1), value: brew.fractionLeft(at: context.date))
                    VStack(spacing: 0) {
                        SteamView(active: brew.isBrewing)
                        Image(systemName: brew.isBrewing ? "cup.and.saucer.fill" : "cup.and.saucer")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(brew.isBrewing ? Color.espresso : Color.roast)
                    }
                    .offset(y: -4)
                }
                .frame(width: 78, height: 78)

                VStack(alignment: .leading, spacing: 3) {
                    Text(brew.isBrewing ? "Brewing" : "Decaf")
                        .font(.system(size: 12, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(1.2)
                        .foregroundStyle(brew.isBrewing ? Color.caramel : Color.roast)

                    if brew.isBrewing, let r = brew.remaining(at: context.date) {
                        Text(formatClock(r))
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.bean)
                        Text("\(brew.activeName ?? "") · until \(brew.endDate!.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.roast)
                    } else if brew.isBrewing {
                        Text("∞")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.bean)
                        Text("Bottomless Cup · until you stop it")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.roast)
                    } else {
                        Text("Sleep allowed")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.bean)
                        Text("Pick a brew to stay awake")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.roast)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct BrewButton: View {
    let brew: Brew
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: brew.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 18)
                Text(brew.label)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                Text(brew.name)
                    .font(.system(size: 9.5))
                    .opacity(0.75)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .foregroundStyle(selected ? Color.crema : Color.bean)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.espresso : (hovering ? Color.grounds : Color.foam))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.grounds, lineWidth: selected ? 0 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct PillButtonStyle: ButtonStyle {
    var fill: Color
    var text: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .foregroundStyle(text)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

struct ContentView: View {
    @ObservedObject var brew: BrewController
    @State private var custom = ""
    @State private var customError = false
    @FocusState private var customFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HeroView(brew: brew)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(brews) { b in
                    BrewButton(brew: b, selected: brew.activeName == b.name) {
                        brew.start(seconds: b.seconds, name: b.name)
                    }
                }
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "timer").foregroundStyle(Color.roast)
                    TextField("Custom pour: 45, 1h30m, 1:30", text: $custom)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.bean)
                        .focused($customFocused)
                        .onSubmit(brewCustom)
                        .onChange(of: custom) { _ in customError = false }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.foam))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(customError ? Color.red.opacity(0.7) : Color.grounds, lineWidth: 1))

                Button("Pour", action: brewCustom)
                    .buttonStyle(PillButtonStyle(fill: .caramel, text: .white))
                    .frame(width: 64)
                    .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            HStack(spacing: 8) {
                if brew.isBrewing {
                    Button { brew.stop() } label: {
                        Label("Stop Brewing", systemImage: "stop.fill")
                    }
                    .buttonStyle(PillButtonStyle(fill: .espresso, text: .crema))
                }
                Button { brew.start(seconds: nil, name: bottomless.name) } label: {
                    Label("Bottomless Cup", systemImage: "infinity")
                }
                .buttonStyle(PillButtonStyle(
                    fill: brew.activeName == bottomless.name ? .espresso : .grounds,
                    text: brew.activeName == bottomless.name ? .crema : .bean))
            }

            if let msg = brew.errorMessage ?? (customError ? "That's not a time — try 45, 90m, 2h, 1h30m or 1:30." : nil) {
                Text(msg).font(.system(size: 11)).foregroundStyle(.red.opacity(0.8))
            }

            Divider().overlay(Color.grounds)

            HStack(spacing: 14) {
                Toggle("Menu bar timer", isOn: $brew.showCountdown)
                Toggle("Open at login", isOn: Binding(get: { brew.openAtLogin }, set: { brew.setOpenAtLogin($0) }))
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.roast)
                .help("Quit Caffeinated")
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 11))
            .foregroundStyle(Color.roast)
            .tint(Color.caramel)
        }
        .padding(16)
        .frame(width: 330)
        .background(Color.cream)
    }

    private func brewCustom() {
        guard let seconds = parseDuration(custom) else { customError = true; return }
        brew.start(seconds: seconds, name: "Custom \(formatShort(seconds))")
        custom = ""
        customFocused = false
    }
}

// MARK: - App delegate (status item + popover)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    /// Invisible window placed over the cup while the popover is open. The popover is anchored to
    /// it rather than to the status button: the button changes width when the menu bar countdown
    /// appears or disappears, and AppKit then jumps an attached popover around (first to a stale
    /// spot, then to the new one). A fixed anchor keeps the popover perfectly still.
    private lazy var anchorWindow: NSWindow = {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return w
    }()
    private let brew = BrewController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(rootView: ContentView(brew: brew))
        // Let SwiftUI drive the popover size. Without this the popover is placed at a default
        // 320×320 and then grows upward past the menu bar once the real content lays out.
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host

        brew.onChange = { [weak self] in self?.refreshStatusButton() }
        refreshStatusButton()
    }

    func applicationWillTerminate(_ notification: Notification) {
        brew.stop()
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if let view = popover.contentViewController?.view {
                view.layoutSubtreeIfNeeded()
                popover.contentSize = view.fittingSize // real size before positioning
            }
            if let buttonWindow = sender.window, let anchor = anchorWindow.contentView {
                anchorWindow.setFrame(buttonWindow.convertToScreen(sender.convert(sender.bounds, to: nil)), display: false)
                anchorWindow.orderFront(nil)
                popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            } else {
                popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            }
            sender.highlight(true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        anchorWindow.orderOut(nil)
        statusItem.button?.highlight(false)
    }

    private func refreshStatusButton() {
        guard let button = statusItem.button else { return }
        let on = brew.isBrewing
        let image = NSImage(systemSymbolName: on ? "cup.and.saucer.fill" : "cup.and.saucer",
                            accessibilityDescription: on ? "Caffeinated: awake" : "Caffeinated: off")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)

        if on, brew.showCountdown, let r = brew.remaining() {
            button.title = " " + formatClock(r)
        } else if on, brew.showCountdown {
            button.title = " ∞"
        } else {
            button.title = ""
        }
        button.toolTip = on ? "Caffeinated — \(brew.activeName ?? "brewing")" : "Caffeinated — sleep allowed"
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
    app.run()
}
