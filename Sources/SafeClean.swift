// Safe Clean — a cautious macOS cleaner for "System Data".
//
// Safety design:
//  • Only looks inside a fixed allow-list of folders that macOS and apps rebuild on their own
//    (caches, logs, developer build data, old installers).
//  • Never touches anything outside your home folder, and has a hard block-list
//    (Keychains, Preferences, Application Support, Containers, Mail, Messages, Photos, Documents…).
//  • Nothing is deleted outright: files are moved to the Trash, so every step can be undone.
//  • Big items that are *not* safe to remove automatically (iPhone backups, Docker disk, app data)
//    are shown as "Info only" with a Reveal-in-Finder button — the app never removes them.

import SwiftUI
import AppKit

// MARK: - Helpers

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct RunResult {
    let status: Int32
    let output: String
}

/// Runs a command-line tool and returns its exit status and standard output.
func runTool(_ path: String, _ args: [String]) -> RunResult? {
    guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return RunResult(status: process.terminationStatus,
                     output: String(data: data, encoding: .utf8) ?? "")
}

// MARK: - Paths

enum Paths {
    static let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
    static func inHome(_ relative: String) -> URL { home.appendingPathComponent(relative) }

    // Folders whose *contents* may be moved to the Trash.
    static let caches        = inHome("Library/Caches")
    static let logs          = inHome("Library/Logs")
    static let derivedData   = inHome("Library/Developer/Xcode/DerivedData")
    static let deviceSupport = inHome("Library/Developer/Xcode/iOS DeviceSupport")
    static let simCaches     = inHome("Library/Developer/CoreSimulator/Caches")
    static let simDevices    = inHome("Library/Developer/CoreSimulator/Devices")
    static let npmCache      = inHome(".npm/_cacache")
    static let gradleCache   = inHome(".gradle/caches")
    static let iosUpdates    = inHome("Library/iTunes/iPhone Software Updates")
    static let downloads     = inHome("Downloads")

    static let trashableRoots: [URL] = [
        caches, logs, derivedData, deviceSupport, simCaches,
        npmCache, gradleCache, iosUpdates, downloads,
    ]

    // Shown for information only — never removed by this app.
    static let iosBackups = inHome("Library/Application Support/MobileSync/Backup")
    static let dockerVMs  = inHome("Library/Containers/com.docker.docker/Data/vms")
    static let appSupport = inHome("Library/Application Support")
}

// MARK: - Safety guard

enum Guard {
    /// Places the app must never remove anything from, even if a bug pointed it there.
    static let protectedPaths: [String] = [
        "Library/Keychains", "Library/Preferences", "Library/Application Support",
        "Library/Containers", "Library/Group Containers", "Library/Mobile Documents",
        "Library/CloudStorage", "Library/Mail", "Library/Messages", "Library/Photos",
        "Library/Safari", "Library/Accounts", "Library/Cookies", "Library/Calendars",
        "Library/Fonts", "Library/LaunchAgents",
        "Documents", "Desktop", "Pictures", "Movies", "Music",
    ].map { Paths.home.path + "/" + $0 }

    static let installerExtensions: Set<String> = ["dmg", "pkg"]

    /// True only when `url` sits strictly inside one of the allow-listed folders
    /// and outside every protected folder.
    static func canTrash(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let path = parent + "/" + url.lastPathComponent
        let name = url.lastPathComponent

        guard !name.isEmpty, name != ".", name != "..",
              path.hasPrefix(Paths.home.path + "/") else { return false }

        for p in protectedPaths where path == p || path.hasPrefix(p + "/") {
            return false
        }

        // In Downloads, only installer images (.dmg / .pkg) directly inside the folder.
        let downloads = Paths.downloads.resolvingSymlinksInPath().path
        if parent == downloads {
            return installerExtensions.contains(url.pathExtension.lowercased())
        }

        return Paths.trashableRoots.contains { root in
            let r = root.resolvingSymlinksInPath().path
            return r != downloads && path.hasPrefix(r + "/")
        }
    }
}

// MARK: - Model types

enum Safety: String {
    case safe = "Safe to clean"
    case review = "Review first"
    case info = "Info only"

    var color: Color {
        switch self {
        case .safe: return .green
        case .review: return .orange
        case .info: return .gray
        }
    }
}

enum ItemKind: Hashable {
    case file(URL)          // moved to the Trash
    case snapshot(String)   // Time Machine local snapshot (date string)
    case simulators         // `xcrun simctl delete unavailable`
    case reveal(URL)        // info only
}

struct CleanItem: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let detail: String
    let kind: ItemKind
    let size: Int64?        // nil = size unknown
    var selected: Bool

    var revealURL: URL? {
        switch kind {
        case .file(let u), .reveal(let u): return u
        default: return nil
        }
    }
}

struct CleanCategory: Identifiable {
    let id = UUID()
    let title: String
    let explanation: String
    let safety: Safety
    let symbol: String
    var items: [CleanItem]
    var colorIndex = 0
    var expanded = false

    var totalSize: Int64 { items.reduce(0) { $0 + ($1.size ?? 0) } }
    var selectedSize: Int64 { items.filter(\.selected).reduce(0) { $0 + ($1.size ?? 0) } }
}

struct DiskInfo {
    let name: String
    let total: Int64
    let free: Int64

    static func current() -> DiskInfo? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity else { return nil }
        return DiskInfo(name: v.volumeName ?? "Macintosh HD",
                        total: Int64(total),
                        free: v.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

// MARK: - Scanner

enum Scanner {
    /// Cache folders that belong to system services (iCloud, sync, security). Never listed.
    static let skippedCacheNames: Set<String> = [
        "CloudKit", "com.apple.bird", "com.apple.nsurlsessiond", "com.apple.containermanagerd",
        "com.apple.akd", "FamilyCircle", "com.apple.HomeKit", "com.apple.passd",
        "com.apple.Safari.SafeBrowsing", "com.apple.cloudd", "com.apple.icloud.fmfd",
        "com.local.safeclean",
    ]

    /// Application Support folders that hold private system data — skipped even for size info.
    static let skippedAppSupportNames: Set<String> = [
        "AddressBook", "CallHistoryDB", "CallHistoryTransactions", "Knowledge",
        "MobileSync", "CloudDocs", "FileProvider",
    ]

    static func scanAll() -> [CleanCategory] {
        var categories: [CleanCategory] = []

        categories.append(folderCategory(
            title: "App caches", symbol: "tray.full.fill",
            explanation: "Temporary files apps keep to load faster. Apps rebuild them as needed. Apple system caches are listed but left unchecked.",
            safety: .safe, root: Paths.caches, minSize: 1_000_000,
            filter: { !skippedCacheNames.contains($0.lastPathComponent) },
            defaultSelected: { !$0.lastPathComponent.hasPrefix("com.apple.") }))

        categories.append(folderCategory(
            title: "Logs & crash reports", symbol: "doc.text.fill",
            explanation: "Diagnostic logs written by apps. Only useful when troubleshooting.",
            safety: .safe, root: Paths.logs, minSize: 100_000))

        categories.append(folderCategory(
            title: "Xcode build data (DerivedData)", symbol: "hammer.fill",
            explanation: "Intermediate build products. Xcode rebuilds them on the next build.",
            safety: .safe, root: Paths.derivedData))

        categories.append(folderCategory(
            title: "Simulator caches", symbol: "ipad.and.iphone",
            explanation: "Cached data for iOS Simulator. Rebuilt automatically.",
            safety: .safe, root: Paths.simCaches))

        categories.append(folderCategory(
            title: "npm cache", symbol: "shippingbox.fill",
            explanation: "Downloaded packages that are fetched again when needed.",
            safety: .safe, root: Paths.npmCache, minSize: 1_000_000))
        categories.append(folderCategory(
            title: "Gradle caches", symbol: "shippingbox.fill",
            explanation: "Downloaded build dependencies. Fetched again when needed.",
            safety: .safe, root: Paths.gradleCache, minSize: 1_000_000))

        categories.append(folderCategory(
            title: "Xcode iOS device support", symbol: "cable.connector",
            explanation: "Debug symbols for iPhone versions you've connected. Xcode re-downloads them for a device when you plug it in again. Keep the newest one if you develop for iOS.",
            safety: .review, root: Paths.deviceSupport, defaultSelected: { _ in false }))

        categories.append(folderCategory(
            title: "Old iPhone/iPad software updates", symbol: "arrow.down.circle.fill",
            explanation: "iOS installer files downloaded by Finder. They're downloaded again if needed.",
            safety: .review, root: Paths.iosUpdates, defaultSelected: { _ in false }))

        let twoWeeksAgo = Date().addingTimeInterval(-14 * 24 * 3600)
        categories.append(folderCategory(
            title: "Old installers in Downloads (.dmg, .pkg)", symbol: "arrow.down.doc.fill",
            explanation: "App installers older than 2 weeks. Usually not needed once the app is installed.",
            safety: .review, root: Paths.downloads,
            filter: { url in
                guard Guard.installerExtensions.contains(url.pathExtension.lowercased()) else { return false }
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return (date ?? Date()) < twoWeeksAgo
            },
            defaultSelected: { _ in false }))

        if let snapshots = snapshotCategory() { categories.append(snapshots) }
        if let sims = simulatorCategory() { categories.append(sims) }

        // Info only
        categories.append(folderCategory(
            title: "iPhone & iPad backups", symbol: "iphone",
            explanation: "Device backups made by Finder. Not removed by this app — delete old ones in Finder › your device › Manage Backups.",
            safety: .info, root: Paths.iosBackups))

        categories.append(folderCategory(
            title: "Docker disk image", symbol: "externaldrive.fill",
            explanation: "Docker's virtual disk. Shrink it from Docker Desktop › Settings › Resources, or run `docker system prune`.",
            safety: .info, root: Paths.dockerVMs, minSize: 100_000_000))

        categories.append(folderCategory(
            title: "Large app data (Application Support)", symbol: "folder.fill",
            explanation: "Data that apps need to work. Not removed by this app. If one belongs to an app you've uninstalled, you can delete it yourself.",
            safety: .info, root: Paths.appSupport, minSize: 500_000_000,
            filter: { url in
                let n = url.lastPathComponent
                return !n.hasPrefix("com.apple.") && !skippedAppSupportNames.contains(n)
            }))

        var found = categories.filter { !$0.items.isEmpty }
        for i in found.indices { found[i].colorIndex = i }
        return found
    }

    static func folderCategory(
        title: String, symbol: String, explanation: String, safety: Safety, root: URL,
        minSize: Int64 = 0,
        filter: (URL) -> Bool = { _ in true },
        defaultSelected: (URL) -> Bool = { _ in true }
    ) -> CleanCategory {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [])) ?? []

        var items: [CleanItem] = []
        for child in children where child.lastPathComponent != ".DS_Store" && filter(child) {
            let infoOnly = safety == .info
            if !infoOnly && !Guard.canTrash(child) { continue }
            let size = allocatedSize(of: child)
            if size < minSize || size == 0 { continue }
            items.append(CleanItem(
                name: child.lastPathComponent,
                detail: child.path.replacingOccurrences(of: Paths.home.path, with: "~"),
                kind: infoOnly ? .reveal(child) : .file(child),
                size: size,
                selected: infoOnly ? false : (safety == .safe && defaultSelected(child))))
        }
        items.sort { ($0.size ?? 0) > ($1.size ?? 0) }
        return CleanCategory(title: title, explanation: explanation, safety: safety, symbol: symbol, items: items)
    }

    /// Disk space used by a file or folder. Does not follow symbolic links.
    static func allocatedSize(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        let keySet = Set(keys)
        guard let top = try? url.resourceValues(forKeys: keySet) else { return 0 }
        if top.isSymbolicLink == true { return 0 }
        if top.isRegularFile == true {
            return Int64(top.totalFileAllocatedSize ?? top.fileAllocatedSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [],
            errorHandler: { _, _ in true }) else { return 0 }

        var total: Int64 = 0
        while let file = enumerator.nextObject() as? URL {
            guard let v = try? file.resourceValues(forKeys: keySet),
                  v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return total
    }

    static let snapshotPattern = #"^\d{4}-\d{2}-\d{2}-\d{6}$"#

    static func snapshotCategory() -> CleanCategory? {
        guard let result = runTool("/usr/bin/tmutil", ["listlocalsnapshotdates", "/"]),
              result.status == 0 else { return nil }
        let dates = result.output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.range(of: snapshotPattern, options: .regularExpression) != nil }
        guard !dates.isEmpty else { return nil }

        let items = dates.map { date in
            CleanItem(name: "Local snapshot \(date)",
                      detail: "Time Machine local snapshot (size not reported by macOS)",
                      kind: .snapshot(date), size: nil, selected: false)
        }
        return CleanCategory(
            title: "Time Machine local snapshots",
            explanation: "Often a big part of “System Data”. Removing them does NOT affect backups on your Time Machine drive. macOS asks for your admin password to remove them.",
            safety: .review, symbol: "clock.arrow.circlepath", items: items)
    }

    static func simulatorCategory() -> CleanCategory? {
        guard FileManager.default.fileExists(atPath: Paths.simDevices.path),
              FileManager.default.fileExists(atPath: "/Applications/Xcode.app") else { return nil }
        let item = CleanItem(
            name: "Unavailable simulators",
            detail: "Simulators for iOS versions no longer installed (xcrun simctl delete unavailable)",
            kind: .simulators, size: nil, selected: false)
        return CleanCategory(
            title: "Old iOS simulators",
            explanation: "Simulator devices that can no longer run because their iOS runtime was removed.",
            safety: .review, symbol: "iphone.slash", items: [item])
    }
}

// MARK: - Cleaner

struct CleanResult {
    var movedBytes: Int64 = 0
    var cleaned: Set<UUID> = []
    var failures: [String] = []
}

enum Cleaner {
    static func clean(_ items: [CleanItem]) -> CleanResult {
        var result = CleanResult()
        var snapshotItems: [CleanItem] = []

        for item in items {
            switch item.kind {
            case .file(let url):
                guard Guard.canTrash(url) else {
                    result.failures.append("Blocked by safety check: \(url.path)")
                    continue
                }
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    result.movedBytes += item.size ?? 0
                    result.cleaned.insert(item.id)
                } catch {
                    result.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }

            case .snapshot(let date):
                if date.range(of: Scanner.snapshotPattern, options: .regularExpression) != nil {
                    snapshotItems.append(item)
                }

            case .simulators:
                if let r = runTool("/usr/bin/xcrun", ["simctl", "delete", "unavailable"]), r.status == 0 {
                    result.cleaned.insert(item.id)
                } else {
                    result.failures.append("Could not remove unavailable simulators.")
                }

            case .reveal:
                break // info only — never removed
            }
        }

        if !snapshotItems.isEmpty {
            // Dates were validated against a strict pattern above, so they are safe to put in a command.
            let command = snapshotItems.compactMap { item -> String? in
                if case .snapshot(let d) = item.kind { return "/usr/bin/tmutil deletelocalsnapshots \(d)" }
                return nil
            }.joined(separator: "; ")
            let script = "do shell script \"\(command)\" with administrator privileges"
            if let r = runTool("/usr/bin/osascript", ["-e", script]), r.status == 0 {
                for item in snapshotItems { result.cleaned.insert(item.id) }
            } else {
                result.failures.append("Time Machine snapshots were not removed (cancelled or not permitted).")
            }
        }
        return result
    }
}

// MARK: - View model

@MainActor
final class AppModel: ObservableObject {
    @Published var categories: [CleanCategory] = []
    @Published var disk: DiskInfo? = DiskInfo.current()
    @Published var busy = false
    @Published var hasScanned = false
    @Published var status = "Click Scan to see what's using your space. Nothing is removed until you confirm."
    @Published var failures: [String] = []
    @Published var showConfirm = false

    var selectedItems: [CleanItem] {
        categories.filter { $0.safety != .info }.flatMap { $0.items.filter(\.selected) }
    }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + ($1.size ?? 0) } }
    var cleanableSize: Int64 {
        categories.filter { $0.safety != .info }.reduce(Int64(0)) { $0 + $1.totalSize }
    }

    func scan() {
        busy = true
        failures = []
        status = "Scanning… this can take a minute."
        Task.detached(priority: .userInitiated) {
            let found = Scanner.scanAll()
            await MainActor.run {
                self.categories = found
                self.disk = DiskInfo.current()
                self.busy = false
                self.hasScanned = true
                self.status = "Found \(formatBytes(self.cleanableSize)) that can be cleaned. Safe items are already ticked."
            }
        }
    }

    func clean() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        busy = true
        status = "Moving selected items to the Trash…"
        Task.detached(priority: .userInitiated) {
            let result = Cleaner.clean(items)
            await MainActor.run {
                for i in self.categories.indices {
                    self.categories[i].items.removeAll { result.cleaned.contains($0.id) }
                }
                self.categories.removeAll { $0.items.isEmpty }
                self.failures = result.failures
                self.disk = DiskInfo.current()
                self.busy = false
                var text = "Moved \(formatBytes(result.movedBytes)) to the Trash. Empty the Trash to free the space."
                if !result.failures.isEmpty { text += " \(result.failures.count) item(s) skipped." }
                self.status = text
            }
        }
    }
}

// MARK: - Theme

enum Theme {
    static let lime = Color(red: 0.84, green: 1.00, blue: 0.00)
    static let ink = Color(red: 0.12, green: 0.125, blue: 0.11)
    static let darkBG = Color(red: 0.085, green: 0.09, blue: 0.08)
    static let darkCard = Color.white.opacity(0.06)
    static let darkStroke = Color.white.opacity(0.08)
    static let hero = LinearGradient(
        colors: [Color(red: 0.90, green: 0.90, blue: 0.92), Color(red: 0.79, green: 0.86, blue: 0.83)],
        startPoint: .top, endPoint: .bottom)
    static let sheet = LinearGradient(
        colors: [Color(red: 0.89, green: 0.89, blue: 0.91), Color(red: 0.88, green: 0.85, blue: 0.81)],
        startPoint: .top, endPoint: .bottom)
}

/// Splits "4,2 GB" into ("4,2", "GB") so the unit can be drawn small, like in the design.
func splitBytes(_ bytes: Int64) -> (String, String) {
    let s = formatBytes(bytes)
        .replacingOccurrences(of: "\u{00A0}", with: " ")
        .replacingOccurrences(of: "\u{202F}", with: " ")
    if let r = s.range(of: " ", options: .backwards) {
        return (String(s[..<r.lowerBound]), String(s[r.upperBound...]))
    }
    return (s, "")
}

let shortLabels: [String: String] = [
    "App caches": "caches", "Logs & crash reports": "logs", "Xcode build data (DerivedData)": "xcode",
    "Simulator caches": "sim", "npm cache": "npm", "Gradle caches": "gradle",
    "Xcode iOS device support": "devices", "Old iPhone/iPad software updates": "ios",
    "Old installers in Downloads (.dmg, .pkg)": "dmg", "Time Machine local snapshots": "snaps",
    "Old iOS simulators": "sims",
]

// MARK: - Small building blocks

/// Diagonal stripes, used for "empty" parts of bars.
struct Hatch: View {
    var color: Color
    var spacing: CGFloat = 8
    var lineWidth: CGFloat = 3

    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            var x: CGFloat = -size.height
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            ctx.stroke(path, with: .color(color), lineWidth: lineWidth)
        }
        .allowsHitTesting(false)
    }
}

/// Thin concentric rings in a card corner.
struct Rings: View {
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            for i in 0..<10 {
                let r = CGFloat(26 + i * 15)
                let c = CGPoint(x: size.width - 20 - CGFloat(i) * 7, y: 24 + CGFloat(i) * 5)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                           with: .color(color), lineWidth: 0.8)
            }
        }
        .allowsHitTesting(false)
    }
}

struct BigNumber: View {
    let value: String
    let unit: String
    var size: CGFloat = 32
    var color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: size, weight: .semibold))
                .monospacedDigit()
            Text(unit)
                .font(.system(size: size * 0.42, weight: .regular))
                .opacity(0.65)
                .baselineOffset(size * 0.42)
        }
        .foregroundStyle(color)
    }
}

/// Round button with an icon, like the ↗ / ← buttons in the design.
struct CircleButton: View {
    enum Style { case onDark, onLight, filledDark, glass }
    let symbol: String
    var style: Style = .onDark
    var size: CGFloat = 40
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                switch style {
                case .onDark:
                    Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1)
                case .onLight:
                    Circle().strokeBorder(Theme.ink.opacity(0.25), lineWidth: 1)
                case .filledDark:
                    Circle().fill(Theme.ink)
                case .glass:
                    Circle().fill(Color.white.opacity(0.55))
                }
                Image(systemName: symbol)
                    .font(.system(size: size * 0.36, weight: .medium))
                    .foregroundStyle(style == .onDark || style == .filledDark ? Color.white : Theme.ink)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Round check box: empty ring, or lime with a tick.
struct CircleCheck: View {
    @Binding var isOn: Bool
    var onDark = true
    var onLime = false   // on the lime card the tick is drawn dark so it stays visible

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack {
                Circle().fill(isOn ? (onLime ? Theme.ink : Theme.lime) : Color.clear)
                Circle().strokeBorder(isOn ? Color.clear : (onDark ? Color.white.opacity(0.35) : Theme.ink.opacity(0.3)),
                                      lineWidth: 1.5)
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(onLime ? Theme.lime : Theme.ink)
                }
            }
            .frame(width: 24, height: 24)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Dark pill with text and a lime ↗ circle, or a lime pill for the main action.
struct PillButton: View {
    let title: String
    var symbol = "arrow.up.right"
    var lime = false
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if busy { ProgressView().controlSize(.small) }
                Text(title).font(.system(size: 14, weight: .semibold))
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(lime ? Theme.lime : Theme.ink)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(lime ? Theme.ink : Theme.lime))
            }
            .foregroundStyle(lime ? Theme.ink : Color.white)
            .padding(.leading, 20)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .background(Capsule().fill(lime ? Theme.lime : Theme.ink))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }
}

// MARK: - Header bars (like the month cards in the design)

struct MiniBar: Identifiable {
    let id: String
    let label: String
    let fraction: Double
    let highlight: Bool
}

struct MiniBars: View {
    let bars: [MiniBar]

    var body: some View {
        HStack(alignment: .bottom, spacing: 7) {
            ForEach(bars) { bar in
                let height = 30 + 52 * CGFloat(bar.fraction)
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(bar.highlight ? Theme.ink : Color.white.opacity(0.28))
                    VStack(spacing: 0) {
                        if bar.highlight {
                            Theme.lime.frame(height: 22)
                        } else {
                            Hatch(color: Theme.ink.opacity(0.28), spacing: 5, lineWidth: 1.6).frame(height: 15)
                        }
                        Spacer(minLength: 0)
                    }
                    Text(bar.label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(bar.highlight ? Color.white : Theme.ink.opacity(0.7))
                        .padding(7)
                }
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Theme.ink.opacity(bar.highlight ? 0 : 0.16), lineWidth: 1))
            }
        }
        .frame(height: 82, alignment: .bottom)
    }
}

// MARK: - Storage meter (like "Your Sales Targets")

struct StorageMeter: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let barH: CGFloat = 36
            let knob: CGFloat = 54
            let fillW = max(barH, min(w, w * CGFloat(fraction)))
            ZStack(alignment: .leading) {
                Hatch(color: Color.white.opacity(0.16), spacing: 11, lineWidth: 4)
                    .frame(width: w, height: barH)
                    .background(Color.white.opacity(0.04))
                    .clipShape(Capsule())
                Capsule()
                    .fill(Theme.lime)
                    .frame(width: fillW, height: barH)
                Circle()
                    .fill(RadialGradient(colors: [Color.white.opacity(0.55), Theme.lime.opacity(0.25)],
                                         center: .center, startRadius: 2, endRadius: knob / 2))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.6), lineWidth: 1))
                    .overlay(
                        Image(systemName: "ellipsis")
                            .rotationEffect(.degrees(90))
                            .font(.system(size: 15, weight: .heavy))
                            .foregroundStyle(.white))
                    .frame(width: knob, height: knob)
                    .shadow(color: Theme.lime.opacity(0.7), radius: 18)
                    .offset(x: min(max(fillW - knob / 2, 0), w - knob))
            }
            .frame(width: w, height: knob)
        }
        .frame(height: 54)
    }
}

// MARK: - Main window

struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var openCategory: UUID?
    @State private var showFailures = false

    private let firstName: String = {
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "there" : first
    }()

    private var cleanable: [CleanCategory] {
        model.categories.filter { $0.safety != .info }
    }

    private var featuredID: UUID? {
        cleanable.max(by: { $0.totalSize < $1.totalSize })?.id
    }

    private var bars: [MiniBar] {
        let sized = cleanable.filter { $0.totalSize > 0 }.sorted { $0.totalSize < $1.totalSize }.suffix(6)
        guard let largest = sized.last?.totalSize, largest > 0 else {
            return ["caches", "logs", "xcode", "dmg", "snaps", "scan"].enumerated().map { i, label in
                MiniBar(id: label, label: label, fraction: [0.25, 0.4, 0.35, 0.5, 0.45, 0.9][i], highlight: i == 5)
            }
        }
        return sized.map { c in
            MiniBar(id: c.id.uuidString,
                    label: shortLabels[c.title] ?? c.title.lowercased(),
                    fraction: Double(c.totalSize) / Double(largest),
                    highlight: c.totalSize == largest)
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.darkBG.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    hero
                    darkSection
                }
            }
            .ignoresSafeArea(edges: .top)
            actionBar
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 860, minHeight: 720)
        .sheet(isPresented: Binding(get: { openCategory != nil }, set: { if !$0 { openCategory = nil } })) {
            if let id = openCategory, let index = model.categories.firstIndex(where: { $0.id == id }) {
                CategoryDetail(category: $model.categories[index])
            }
        }
        .alert("Move selected items to the Trash?", isPresented: $model.showConfirm) {
            Button("Move to Trash", role: .destructive) { model.clean() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(model.selectedItems.count) item(s), \(formatBytes(model.selectedSize)) plus any items of unknown size. You can put anything back from the Trash until you empty it.")
        }
    }

    // Light top area with the greeting
    private var hero: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Theme.lime))
                Spacer()
                CircleButton(symbol: "lock.shield", style: .glass, size: 48,
                             help: "Full Disk Access (optional): lets the app measure protected folders such as iPhone backups.") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
                CircleButton(symbol: "trash", style: .glass, size: 48, help: "Open the Trash") {
                    NSWorkspace.shared.open(Paths.inHome(".Trash"))
                }
                PillButton(title: model.hasScanned ? "Rescan" : "Scan", symbol: "arrow.clockwise",
                           busy: model.busy) {
                    if !model.busy { model.scan() }
                }
                .keyboardShortcut("r")
            }

            HStack(alignment: .bottom, spacing: 40) {
                (Text("Hi \(firstName), ").font(.system(size: 40, weight: .bold))
                 + Text("here's").font(.system(size: 40, weight: .light)).italic()
                 + Text("\nwhat's filling up\nyour Mac.").font(.system(size: 40, weight: .bold)))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(-2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                MiniBars(bars: bars)
                    .frame(maxWidth: 380)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(model.hasScanned ? "You can get back" : "Scan to see how much space you can get back")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.ink.opacity(0.85))
                if model.hasScanned {
                    let parts = splitBytes(model.cleanableSize)
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        BigNumber(value: parts.0, unit: parts.1, size: 34, color: Theme.ink)
                        Text("from caches, logs and other files\nmacOS and your apps rebuild on their own.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink.opacity(0.55))
                    }
                }
            }

            Capsule().fill(Theme.ink.opacity(0.2)).frame(width: 40, height: 4)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 32)
        .padding(.top, 44)
        .padding(.bottom, 14)
        .background(
            RoundedRectangle(cornerRadius: 38, style: .continuous)
                .fill(Theme.hero)
                .padding(.top, -60))   // pushes the top corners out of view
    }

    // Dark lower area with the meter and cards
    private var darkSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let disk = model.disk, disk.total > 0 {
                let used = max(0, disk.total - disk.free)
                Text("Your Storage · \(disk.name)")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.white.opacity(0.6))
                StorageMeter(fraction: Double(used) / Double(disk.total))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    let parts = splitBytes(used)
                    BigNumber(value: parts.0, unit: parts.1, size: 26, color: .white)
                    Text("used · \(formatBytes(disk.free)) available\nof \(formatBytes(disk.total))")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
            }

            if model.categories.isEmpty {
                safetyGrid.padding(.top, 8)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14)], spacing: 14) {
                    ForEach($model.categories) { $category in
                        CategoryTile(category: $category, featured: category.id == featuredID) {
                            openCategory = category.id
                        }
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 26)
        .padding(.bottom, 110)
    }

    private var safetyGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14)], spacing: 14) {
            SafetyTile(symbol: "checkmark.shield", title: "Only things that rebuild themselves",
                       text: "Caches, logs, developer build data and old installers.", featured: true)
            SafetyTile(symbol: "lock", title: "Important places are off-limits",
                       text: "System folders, Documents, Photos, Mail, Messages, Keychains, Preferences and app data.")
            SafetyTile(symbol: "trash", title: "Everything goes to the Trash",
                       text: "Nothing is deleted outright, so you can put anything back.")
            SafetyTile(symbol: "eye", title: "You decide",
                       text: "See everything first. Nothing happens until you click Clean and confirm.")
        }
    }

    // Floating bar at the bottom
    private var actionBar: some View {
        HStack(spacing: 12) {
            Text(model.status)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(2)
                .padding(.leading, 10)
            if !model.failures.isEmpty {
                Button("Show skipped") { showFailures = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showFailures) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(model.failures, id: \.self) { Text($0).font(.caption) }
                            }
                            .padding()
                        }
                        .frame(width: 440, height: 260)
                    }
            }
            Spacer()
            PillButton(title: "Clean \(formatBytes(model.selectedSize))", symbol: "arrow.up.right", lime: true) {
                model.showConfirm = true
            }
            .disabled(model.busy || model.selectedItems.isEmpty)
            .opacity(model.busy || model.selectedItems.isEmpty ? 0.4 : 1)
        }
        .padding(8)
        .background(
            Capsule()
                .fill(Color(white: 0.14))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
                .shadow(color: .black.opacity(0.5), radius: 20, y: 8))
        .padding(.horizontal, 28)
        .padding(.bottom, 20)
    }
}

struct SafetyTile: View {
    let symbol: String
    let title: String
    let text: String
    var featured = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(featured ? Theme.lime : Theme.ink)
                .frame(width: 40, height: 40)
                .background(Circle().fill(featured ? Theme.ink : Theme.lime))
            Spacer(minLength: 6)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(featured ? Theme.ink : .white)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(featured ? Theme.ink.opacity(0.6) : Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(featured ? Theme.lime : Theme.darkCard)
                Rings(color: featured ? Theme.ink.opacity(0.16) : Color.white.opacity(0.05))
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
            .strokeBorder(featured ? Color.clear : Theme.darkStroke))
    }
}

// MARK: - Category card

struct CategoryTile: View {
    @Binding var category: CleanCategory
    let featured: Bool
    let onOpen: () -> Void

    private var allSelected: Binding<Bool> {
        Binding(
            get: { !category.items.isEmpty && category.items.allSatisfy(\.selected) },
            set: { newValue in
                var items = category.items
                for i in items.indices { items[i].selected = newValue }
                category.items = items
            })
    }

    private var foreground: Color { featured ? Theme.ink : .white }

    private var number: (String, String) {
        if category.totalSize > 0 { return splitBytes(category.totalSize) }
        return ("\(category.items.count)", category.items.count == 1 ? "item" : "items")
    }

    private var subtitle: String {
        if category.safety == .info { return "Not removed by Safe Clean · open to review" }
        let picked = category.items.filter(\.selected).count
        let base = "\(picked) of \(category.items.count) selected"
        return category.totalSize > 0 ? base + " · \(formatBytes(category.selectedSize))" : base
    }

    private var chipColor: Color {
        if featured { return Theme.ink }
        switch category.safety {
        case .safe: return Theme.lime
        case .review: return .orange
        case .info: return Color.white.opacity(0.7)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(category.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(foreground)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Chip(text: category.safety.rawValue, color: chipColor)
                }
                Spacer(minLength: 8)
                CircleButton(symbol: "arrow.up.right", style: featured ? .filledDark : .onDark, size: 38,
                             help: "Show items", action: onOpen)
            }
            Spacer(minLength: 26)
            HStack(alignment: .bottom) {
                let parts = number
                BigNumber(value: parts.0, unit: parts.1, size: 30,
                          color: featured ? Theme.ink : (category.safety == .info ? .white : Theme.lime))
                Spacer()
                if category.safety != .info {
                    CircleCheck(isOn: allSelected, onDark: !featured, onLime: featured)
                        .help("Select all in this group")
                }
            }
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(foreground.opacity(0.5))
                .padding(.top, 6)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(featured ? Theme.lime : Theme.darkCard)
                Rings(color: featured ? Theme.ink.opacity(0.16) : Color.white.opacity(0.05))
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
            .strokeBorder(featured ? Color.clear : Theme.darkStroke))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture(perform: onOpen)
    }
}

// MARK: - Detail sheet (like "Your Sales")

struct CategoryDetail: View {
    @Binding var category: CleanCategory
    @Environment(\.dismiss) private var dismiss
    @State private var filter = "All"

    private let filters = ["All", "Selected", "Not selected"]

    private func matches(_ item: CleanItem) -> Bool {
        switch filter {
        case "Selected": return item.selected
        case "Not selected": return !item.selected
        default: return true
        }
    }

    private func setAll(_ value: Bool) {
        var items = category.items
        for i in items.indices { items[i].selected = value }
        category.items = items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                CircleButton(symbol: "arrow.left", style: .glass, size: 46, help: "Back") { dismiss() }
                Text(category.title)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer()
            }

            if category.safety != .info {
                HStack(spacing: 8) {
                    ForEach(filters, id: \.self) { f in
                        Button { filter = f } label: {
                            Text(f)
                                .font(.system(size: 13, weight: filter == f ? .semibold : .regular))
                                .foregroundStyle(filter == f ? Color.white : Theme.ink.opacity(0.7))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(
                                    Capsule().fill(filter == f ? Theme.ink : Color.white.opacity(0.35)))
                                .overlay(Capsule().strokeBorder(Theme.ink.opacity(filter == f ? 0 : 0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 10) {
                Text("Total  \(category.totalSize > 0 ? formatBytes(category.totalSize) : "\(category.items.count) items")")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.45),
                                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                if category.safety != .info {
                    Text("Selected  \(formatBytes(category.selectedSize))")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.lime)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Theme.ink))
                }
            }

            Text(category.explanation)
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach($category.items) { $item in
                        if matches(item) {
                            DetailRow(item: $item, safety: category.safety)
                            Divider().overlay(Theme.ink.opacity(0.08))
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.4)))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

            HStack(spacing: 10) {
                if category.safety != .info {
                    Button("Select all") { setAll(true) }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Capsule().strokeBorder(Theme.ink.opacity(0.25)))
                    Button("Select none") { setAll(false) }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(Capsule().strokeBorder(Theme.ink.opacity(0.25)))
                }
                Spacer()
                PillButton(title: "Done", symbol: "checkmark") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 700, height: 640)
        .background(Theme.sheet)
        .preferredColorScheme(.light)
    }
}

struct DetailRow: View {
    @Binding var item: CleanItem
    let safety: Safety

    var body: some View {
        HStack(spacing: 14) {
            if safety != .info {
                CircleCheck(isOn: $item.selected, onDark: false)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(item.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(item.size.map(formatBytes) ?? "size unknown")
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.ink)
            if let url = item.revealURL {
                CircleButton(symbol: "arrow.up.right", style: .onLight, size: 34, help: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

// MARK: - App

@main
struct SafeCleanApp: App {
    var body: some Scene {
        WindowGroup("Safe Clean") {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
    }
}
