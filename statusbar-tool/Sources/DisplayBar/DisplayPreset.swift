import AppKit
import ColorSync
import CoreGraphics
import Foundation
import CryptoKit

struct SavedColorProfile: Codable, Equatable {
    var name: String
    var path: String?
    var data: Data?

    func matches(_ other: SavedColorProfile?) -> Bool {
        guard let other else { return false }
        if let data, let actual = other.data { return data == actual }
        guard let path, let actual = other.path else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL ==
            URL(fileURLWithPath: actual).resolvingSymlinksInPath().standardizedFileURL
    }
}

struct SavedDisplayConfiguration: Codable, Equatable {
    var persistentID: String
    var serialID: String?
    var name: String
    var enabled: Bool
    var wasOnline: Bool
    var resolution: String?
    var hertz: Int?
    var colorDepth: Int?
    var hiDPI: Bool?
    var rotation: Int?
    var origin: String?
    var isMain: Bool
    var mirrorSourceID: String?
    var hdrEnabled: Bool?
    var brightness: Float?
    var colorProfile: SavedColorProfile?
    // Persisted link requests, not a measurement of physical output.
    var linkDescription: DisplayLinkDescription?

    init(display: DisplayInfo, mirrorSourceID: String? = nil, hdrEnabled: Bool? = nil,
         brightness: Float? = nil, colorProfile: SavedColorProfile? = nil) {
        persistentID = display.persistentID
        serialID = display.serialID
        name = display.title
        enabled = display.online && display.enabled == true
        wasOnline = display.online
        resolution = display.resolution
        hertz = display.hertz
        colorDepth = display.colorDepth
        hiDPI = display.scaling.map { $0 == "on" }
        rotation = display.rotation
        origin = display.origin
        isMain = enabled && display.isMain
        self.mirrorSourceID = enabled ? mirrorSourceID : nil
        self.hdrEnabled = enabled ? hdrEnabled : nil
        self.brightness = enabled ? brightness : nil
        self.colorProfile = enabled ? colorProfile : nil
        linkDescription = enabled ? display.linkDescription : nil
    }

    // Mode numbers are session-specific. Resolve semantic attributes on every restore.
    func mode(on display: DisplayInfo) -> DisplayMode? {
        display.modes.filter {
            $0.resolution == resolution && $0.isHiDPI == hiDPI &&
                (hertz == nil ? $0.hertz == nil : $0.hertz == hertz) &&
                (colorDepth == nil || $0.colorDepth.map(presentedColorDepth) == colorDepth.map(presentedColorDepth))
        }.sorted { left, right in
            if left.isCurrent != right.isCurrent { return left.isCurrent }
            return left.modeNumber < right.modeNumber
        }.first
    }

    func matchesMode(_ actual: SavedDisplayConfiguration) -> Bool {
        actual.resolution == resolution && actual.hiDPI == hiDPI && actual.hertz == hertz &&
            actual.rotation == rotation && actual.colorDepth.map(presentedColorDepth) == colorDepth.map(presentedColorDepth)
    }

    static func point(_ origin: String?) -> (Int32, Int32)? {
        guard let origin else { return nil }
        let pieces = origin.trimmingCharacters(in: CharacterSet(charactersIn: "() "))
            .split(separator: ",", omittingEmptySubsequences: false)
        guard pieces.count == 2, let x = Int32(pieces[0].trimmingCharacters(in: .whitespaces)),
              let y = Int32(pieces[1].trimmingCharacters(in: .whitespaces)) else { return nil }
        return (x, y)
    }
}

struct DisplayPreset: Codable, Equatable {
    var version = 1
    var savedAt = Date()
    var displays: [SavedDisplayConfiguration]
    var captureNotes: [String] = []

    func validate() throws {
        guard version == 1 else { throw presetError("不支持的默认配置版本。") }
        guard !displays.isEmpty, Set(displays.map(\.persistentID)).count == displays.count else {
            throw presetError("默认配置为空或包含重复的屏幕。")
        }
        let enabled = displays.filter(\.enabled)
        guard !enabled.isEmpty, enabled.filter(\.isMain).count == 1 else {
            throw presetError("默认配置必须包含至少一块开启的屏幕和一块主屏幕。")
        }
        for saved in enabled {
            guard UUID(uuidString: saved.persistentID) != nil || saved.serialID?.isEmpty == false else {
                throw presetError("\(saved.name)：缺少稳定的屏幕标识，未保存默认配置。")
            }
            guard let resolution = saved.resolution, saved.hiDPI != nil,
                  SavedDisplayConfiguration.point(saved.origin) != nil,
                  let rotation = saved.rotation, [0, 90, 180, 270].contains(rotation) else {
                throw presetError("\(saved.name)：没有读到完整的显示模式或位置，未覆盖原默认配置。")
            }
            let dimensions = resolution.split(separator: "x")
            guard dimensions.count == 2, dimensions.allSatisfy({ Int($0).map { $0 > 0 } == true }),
                  saved.hertz.map({ $0 > 0 }) ?? true,
                  saved.brightness.map({ $0.isFinite && $0 >= 0 && $0 <= 1 }) ?? true else {
                throw presetError("\(saved.name)：显示参数无效。")
            }
            if let hdr = saved.hdrEnabled, let eotf = saved.linkDescription?.eotf,
               [0, 2].contains(eotf), (eotf == 2) != hdr {
                throw presetError("\(saved.name)：HDR 与保存的链路配置不一致，未覆盖原默认配置。")
            }
            if saved.isMain, saved.mirrorSourceID != nil || SavedDisplayConfiguration.point(saved.origin)!.0 != 0 || SavedDisplayConfiguration.point(saved.origin)!.1 != 0 {
                throw presetError("主屏幕必须位于 (0,0)，且不能是镜像从屏。")
            }
            var visited: Set<String> = [saved.persistentID]
            var source = saved.mirrorSourceID
            while let identifier = source {
                guard visited.insert(identifier).inserted,
                      let parent = enabled.first(where: { $0.persistentID == identifier }) else {
                    throw presetError("\(saved.name)：镜像关系无效。")
                }
                source = parent.mirrorSourceID
            }
        }
    }
}

func presetError(_ message: String) -> NSError {
    NSError(domain: "DisplayBar.DefaultConfiguration", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

final class DisplayPresetStore {
    let url: URL
    init(url: URL = FileManager.default.homeDirectoryForCurrentUser
         .appendingPathComponent("Library/Application Support/DisplayBar/default-displays.json")) {
        self.url = url
    }
    func load() throws -> DisplayPreset? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let preset = try JSONDecoder().decode(DisplayPreset.self, from: Data(contentsOf: url))
        try preset.validate()
        return preset
    }
    func save(_ preset: DisplayPreset) throws {
        try preset.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(preset)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct PresetDisplayState {
    var display: DisplayInfo
    var saved: SavedDisplayConfiguration
}

protocol DisplayPresetEnvironment {
    func readDisplays() throws -> [PresetDisplayState]
    func enable(_ saved: SavedDisplayConfiguration) throws
    func rotate(_ saved: SavedDisplayConfiguration, display: DisplayInfo) throws
    func setMode(_ mode: DisplayMode, display: DisplayInfo) throws
    func setHDR(_ enabled: Bool, display: DisplayInfo) throws
    func setLink(_ link: DisplayLinkDescription, display: DisplayInfo) throws
    func setBrightness(_ value: Float, display: DisplayInfo) throws
    func setProfile(_ profile: SavedColorProfile, display: DisplayInfo) throws
    func disable(_ display: DisplayInfo) throws
    func setLayout(_ entries: [(SavedDisplayConfiguration, DisplayInfo)]) throws
}

struct PresetRestoreReport {
    var issues: [String] = []
    var isComplete: Bool { issues.isEmpty }
    mutating func add(_ message: String) { if !issues.contains(message) { issues.append(message) } }
}

final class DisplayPresetRestorer {
    let environment: DisplayPresetEnvironment
    init(environment: DisplayPresetEnvironment) { self.environment = environment }

    static func match(_ saved: SavedDisplayConfiguration, in states: [PresetDisplayState],
                      savedDisplays: [SavedDisplayConfiguration] = []) -> PresetDisplayState? {
        // Never use a contextual numeric ID across app/OS restarts.
        if UUID(uuidString: saved.persistentID) != nil,
           let exact = states.first(where: { $0.display.persistentID.caseInsensitiveCompare(saved.persistentID) == .orderedSame && $0.display.online }) { return exact }
        guard let serial = saved.serialID, !serial.isEmpty,
              savedDisplays.filter({ $0.serialID == serial }).count <= 1 else { return nil }
        let matches = states.filter { $0.display.online && $0.display.serialID == serial }
        return matches.count == 1 ? matches[0] : nil
    }

    func restore(_ preset: DisplayPreset, progress: (String) -> Void = { _ in }) throws -> PresetRestoreReport {
        try preset.validate()
        var report = PresetRestoreReport(issues: preset.captureNotes)
        let desired = preset.displays.filter(\.enabled)
        func current(_ saved: SavedDisplayConfiguration) throws -> PresetDisplayState? {
            Self.match(saved, in: try environment.readDisplays(), savedDisplays: preset.displays)
        }
        func attempt(_ saved: SavedDisplayConfiguration, _ title: String, _ action: () throws -> Void) {
            progress("\(title)：\(saved.name)")
            do { try action() } catch { report.add("\(saved.name) · \(title)：\(error.localizedDescription)") }
        }
        // Enable first. A missing saved display must never cause the last live screen to turn off.
        for saved in desired {
            attempt(saved, "开启屏幕") {
                if try current(saved)?.display.enabled != true { try environment.enable(saved) }
                guard try current(saved)?.display.enabled == true else { throw presetError("屏幕未连接或未能开启。") }
            }
        }
        for saved in desired {
            guard let initial = try current(saved), initial.display.enabled == true else { continue }
            attempt(saved, "恢复显示模式与 HDR") {
                if initial.display.rotation != saved.rotation {
                    try environment.rotate(saved, display: initial.display)
                }
                func configureMode() throws {
                    guard let live = try current(saved), live.display.enabled == true else { throw presetError("屏幕不可用。") }
                    if saved.matchesMode(live.saved) { return }
                    guard let mode = saved.mode(on: live.display) else {
                        throw presetError("当前连接下没有匹配的分辨率、刷新率、HiDPI 或图形位深模式。")
                    }
                    try environment.setMode(mode, display: live.display)
                }
                if let enabled = saved.hdrEnabled, try current(saved)?.saved.hdrEnabled != enabled {
                    // Some HDR modes appear only after enabling HDR; other links require a
                    // compatible refresh rate before HDR can be enabled. Allow either order.
                    try? configureMode()
                    guard let live = try current(saved) else { throw presetError("屏幕不可用。") }
                    try environment.setHDR(enabled, display: live.display)
                }
                try configureMode()
                if let enabled = saved.hdrEnabled, try current(saved)?.saved.hdrEnabled != enabled {
                    guard let live = try current(saved) else { throw presetError("屏幕不可用。") }
                    try environment.setHDR(enabled, display: live.display)
                }
                guard let actual = try current(saved), saved.matchesMode(actual.saved) else {
                    throw presetError("系统没有采用目标显示模式。")
                }
                if let enabled = saved.hdrEnabled, actual.saved.hdrEnabled != enabled {
                    throw presetError("HDR 状态未恢复。")
                }
            }
            if let link = saved.linkDescription {
                attempt(saved, "恢复链路配置请求") {
                    guard let live = try current(saved) else { throw presetError("屏幕不可用。") }
                    guard saved.matchesMode(live.saved), saved.hdrEnabled == nil || live.saved.hdrEnabled == saved.hdrEnabled else {
                        throw presetError("显示模式或 HDR 未恢复，已跳过不兼容的链路请求。")
                    }
                    if live.saved.linkDescription != link { try environment.setLink(link, display: live.display) }
                }
            }
            if let profile = saved.colorProfile {
                attempt(saved, "恢复颜色配置") {
                    guard let live = try current(saved) else { throw presetError("屏幕不可用。") }
                    if !profile.matches(live.saved.colorProfile) { try environment.setProfile(profile, display: live.display) }
                }
            }
            if let value = saved.brightness {
                attempt(saved, "恢复亮度") {
                    guard let live = try current(saved) else { throw presetError("屏幕不可用。") }
                    if live.saved.brightness.map({ abs($0 - value) > 0.02 }) ?? true {
                        try environment.setBrightness(value, display: live.display)
                    }
                }
            }
        }
        let live = try environment.readDisplays()
        let availableDesired = desired.compactMap { Self.match($0, in: live, savedDisplays: preset.displays) }.filter { $0.display.enabled == true }
        guard !availableDesired.isEmpty else {
            report.add("未找到可用的默认开启屏幕，已保留当前开启的屏幕。")
            return report
        }
        for saved in preset.displays where !saved.enabled {
            guard let state = try current(saved), state.display.enabled == true else { continue }
            attempt(saved, "关闭屏幕") { try environment.disable(state.display) }
        }
        let layoutStates = try environment.readDisplays()
        let entries = desired.compactMap { saved -> (SavedDisplayConfiguration, DisplayInfo)? in
            guard let state = Self.match(saved, in: layoutStates, savedDisplays: preset.displays), state.display.enabled == true else { return nil }
            return (saved, state.display)
        }
        progress("恢复主屏幕、镜像和排列")
        do { try environment.setLayout(entries) } catch { report.add("屏幕排列：\(error.localizedDescription)") }
        progress("检查恢复结果")
        let final = try environment.readDisplays()
        for saved in preset.displays {
            guard let state = Self.match(saved, in: final, savedDisplays: preset.displays) else {
                if saved.enabled { report.add("\(saved.name)：屏幕未连接或未能开启。") }
                continue
            }
            let actual = state.saved
            guard actual.enabled == saved.enabled else { report.add("\(saved.name)：屏幕开关状态未恢复。"); continue }
            guard saved.enabled else { continue }
            if !saved.matchesMode(actual) {
                report.add("\(saved.name)：显示模式未完全恢复。")
            }
            if actual.origin != saved.origin || actual.isMain != saved.isMain { report.add("\(saved.name)：主屏幕或位置未恢复。") }
            let expectedSource = saved.mirrorSourceID.flatMap { id in preset.displays.first { $0.persistentID == id } }
                .flatMap { Self.match($0, in: final, savedDisplays: preset.displays)?.display.persistentID }
            if (saved.mirrorSourceID != nil && expectedSource == nil) || actual.mirrorSourceID != expectedSource {
                report.add("\(saved.name)：镜像关系未恢复。")
            }
            if let hdr = saved.hdrEnabled, actual.hdrEnabled != hdr { report.add("\(saved.name)：HDR 状态未恢复。") }
            if let profile = saved.colorProfile, !profile.matches(actual.colorProfile) { report.add("\(saved.name)：颜色配置未恢复。") }
            if let value = saved.brightness, actual.brightness.map({ abs($0 - value) > 0.02 }) ?? true { report.add("\(saved.name)：亮度未恢复。") }
            if let link = saved.linkDescription, actual.linkDescription != link { report.add("\(saved.name)：保存的链路配置请求未恢复；实际输出仍由系统协商。") }
        }
        let matchedIDs = Set(preset.displays.compactMap { Self.match($0, in: final, savedDisplays: preset.displays)?.display.persistentID })
        if final.contains(where: { $0.saved.enabled && !matchedIDs.contains($0.display.persistentID) }) {
            report.add("默认配置以外的新屏幕保持当前状态。")
        }
        return report
    }
}

final class NativeDisplayPresetEnvironment: DisplayPresetEnvironment {
    let displayPlacer: DisplayPlacer
    let rescuePath: String
    let colorProfiles: ColorProfileController
    let read: () throws -> [PresetDisplayState]
    private let hdr = HDRController()
    private let brightness = BrightnessController()
    private let connection = ConnectionModeController()

    init(displayPlacer: DisplayPlacer, rescuePath: String, colorProfiles: ColorProfileController,
         read: @escaping () throws -> [PresetDisplayState]) {
        self.displayPlacer = displayPlacer
        self.rescuePath = rescuePath
        self.colorProfiles = colorProfiles
        self.read = read
    }
    func readDisplays() throws -> [PresetDisplayState] { try read() }
    private func checked(_ result: CommandResult) throws {
        guard result.status == 0 else { throw presetError(result.combinedOutput.isEmpty ? "显示命令执行失败。" : result.combinedOutput) }
    }
    func enable(_ saved: SavedDisplayConfiguration) throws {
        guard UUID(uuidString: saved.persistentID) != nil else { throw presetError("缺少稳定的屏幕标识，请重新连接后保存默认配置。") }
        let target = try DisplayPresetRestorer.match(saved, in: readDisplays())?.display ?? identifierDisplay(saved)
        _ = try? displayPlacer.setEnabled(true, display: target)
        Thread.sleep(forTimeInterval: 0.3)
        if try DisplayPresetRestorer.match(saved, in: readDisplays())?.display.enabled != true,
           FileManager.default.isExecutableFile(atPath: rescuePath) {
            _ = try Shell.run(rescuePath, ["id:\(target.persistentID) enabled:true quiet:true"], timeout: 15)
        }
        let deadline = Date().addingTimeInterval(2)
        repeat {
            if try DisplayPresetRestorer.match(saved, in: readDisplays())?.display.enabled == true { return }
            Thread.sleep(forTimeInterval: 0.15)
        } while Date() < deadline
        throw presetError("屏幕未连接或系统未能重新开启它。")
    }
    private func identifierDisplay(_ saved: SavedDisplayConfiguration) -> DisplayInfo {
        DisplayInfo(persistentID: saved.persistentID, contextualID: nil, serialID: saved.serialID, type: saved.name,
                    resolution: saved.resolution, hertz: saved.hertz, colorDepth: saved.colorDepth,
                    scaling: saved.hiDPI == true ? "on" : "off", origin: saved.origin, rotation: saved.rotation,
                    graphicsColorDepth: nil, linkDescription: saved.linkDescription, isBuiltin: nil,
                    enabled: true, isMain: saved.isMain)
    }
    func rotate(_ saved: SavedDisplayConfiguration, display: DisplayInfo) throws {
        guard let rotation = saved.rotation else { throw presetError("未保存旋转参数。") }
        try checked(Shell.run(displayPlacer.executable, ["id:\(display.persistentID) degree:\(rotation)"], timeout: 30))
        Thread.sleep(forTimeInterval: 0.4)
    }
    func setMode(_ mode: DisplayMode, display: DisplayInfo) throws {
        if let modeID = mode.coreGraphicsModeID {
            guard let id = display.contextualID,
                  let modes = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary) as? [CGDisplayMode],
                  let cgMode = modes.first(where: { Int($0.ioDisplayModeID) == modeID }) else { throw presetError("目标模式已不可用。") }
            guard CGDisplaySetDisplayMode(id, cgMode, nil) == .success else { throw presetError("系统拒绝目标显示模式。") }
        } else {
            let displays = try readDisplays().map(\.display).filter { $0.online && $0.enabled == true }
            try checked(displayPlacer.setMode(mode, for: display, preserving: displays))
        }
        Thread.sleep(forTimeInterval: 0.35)
    }
    func setHDR(_ enabled: Bool, display: DisplayInfo) throws {
        guard let id = display.contextualID else { throw presetError("未读取到当前屏幕标识。") }
        try hdr.setEnabled(enabled, displayID: id)
    }
    func setLink(_ link: DisplayLinkDescription, display: DisplayInfo) throws {
        try connection.restoreLinkDescription(link, display: display)
        guard let mode = display.modes.first(where: \.isCurrent) else { throw presetError("链路请求已保存，但无法重新应用当前模式。") }
        try setMode(mode, display: display)
    }
    func setBrightness(_ value: Float, display: DisplayInfo) throws {
        guard let id = display.contextualID else { throw presetError("未读取到当前屏幕标识。") }
        try brightness.setBrightness(value, displayID: id)
    }
    func setProfile(_ profile: SavedColorProfile, display: DisplayInfo) throws {
        let url = try profile.materialize()
        try colorProfiles.setProfile(ColorProfileOption(name: profile.name, path: url.path),
                                     displayIdentifier: display.contextualID.map(String.init) ?? display.persistentID, profileID: "1")
    }
    func disable(_ display: DisplayInfo) throws {
        let states = try readDisplays()
        guard states.contains(where: { $0.display.persistentID != display.persistentID && $0.saved.enabled }) else {
            throw presetError("需要保留至少一块开启的屏幕。")
        }
        try checked(displayPlacer.setEnabled(false, display: display))
        Thread.sleep(forTimeInterval: 0.3)
    }
    func setLayout(_ entries: [(SavedDisplayConfiguration, DisplayInfo)]) throws {
        guard !entries.isEmpty else { throw presetError("没有可恢复排列的在线屏幕。") }
        let ids = Dictionary(uniqueKeysWithValues: entries.compactMap { saved, display in display.contextualID.map { (saved.persistentID, $0) } })
        guard ids.count == entries.count else { throw presetError("未读取到完整的屏幕标识。") }
        // Validate mirror references before opening a transaction.
        for (saved, _) in entries where saved.mirrorSourceID != nil {
            guard ids[saved.mirrorSourceID!] != nil else { throw presetError("镜像源屏幕未连接。") }
        }
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else { throw presetError("无法开始屏幕排列设置。") }
        var committed = false
        defer { if !committed { CGCancelDisplayConfiguration(configuration) } }
        func check(_ error: CGError) throws {
            guard error == .success else { throw presetError("屏幕排列设置失败（\(error.rawValue)）。") }
        }
        for (_, display) in entries {
            if CGDisplayMirrorsDisplay(display.contextualID!) != kCGNullDirectDisplay {
                try check(CGConfigureDisplayMirrorOfDisplay(configuration, display.contextualID!, kCGNullDirectDisplay))
            }
        }
        for (saved, display) in entries {
            if let source = saved.mirrorSourceID {
                try check(CGConfigureDisplayMirrorOfDisplay(configuration, display.contextualID!, ids[source]!))
            } else if let (x, y) = SavedDisplayConfiguration.point(saved.origin) {
                try check(CGConfigureDisplayOrigin(configuration, display.contextualID!, x, y))
            }
        }
        try check(CGCompleteDisplayConfiguration(configuration, .permanently))
        committed = true
        Thread.sleep(forTimeInterval: 0.5)
    }
}

extension SavedColorProfile {
    static func capture(displayID: CGDirectDisplayID) -> SavedColorProfile? {
        guard let profile = ColorSyncProfileCreateWithDisplayID(displayID)?.takeRetainedValue() else { return nil }
        let name = ColorSyncProfileCopyDescriptionString(profile)?.takeRetainedValue() as String? ?? "已保存的颜色配置"
        let path = (ColorSyncProfileGetURL(profile, nil)?.takeUnretainedValue() as URL?)?.path
        let data = ColorSyncProfileCopyData(profile, nil)?.takeRetainedValue() as Data?
        return SavedColorProfile(name: name, path: path, data: data)
    }
    func materialize(in directory: URL = FileManager.default.homeDirectoryForCurrentUser
                     .appendingPathComponent("Library/ColorSync/Profiles/DisplayBarDefaults")) throws -> URL {
        if let path, let existing = try? Data(contentsOf: URL(fileURLWithPath: path)), data == nil || existing == data {
            return URL(fileURLWithPath: path)
        }
        guard let data, !data.isEmpty else { throw presetError("保存的 ICC 文件不可读取，且没有可用的备份。") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A content-derived name preserves embedded profiles if the original ICC is removed or changed.
        let filename = data.sha256Filename + ".icc"
        let url = directory.appendingPathComponent(filename)
        if (try? Data(contentsOf: url)) != data { try data.write(to: url, options: .atomic) }
        return url
    }
}

private extension Data {
    var sha256Filename: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}
