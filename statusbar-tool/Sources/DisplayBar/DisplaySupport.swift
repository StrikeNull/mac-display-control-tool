import AppKit
import ColorSync
import CoreGraphics
import Darwin
import Foundation

@_silgen_name("CoreDisplay_Display_SupportsHDRMode")
private func CoreDisplay_Display_SupportsHDRMode(_ display: CGDirectDisplayID) -> Bool

@_silgen_name("CoreDisplay_Display_IsHDRModeEnabled")
private func CoreDisplay_Display_IsHDRModeEnabled(_ display: CGDirectDisplayID) -> Bool

@_silgen_name("CoreDisplay_Display_SetHDRModeEnabled")
private func CoreDisplay_Display_SetHDRModeEnabled(_ display: CGDirectDisplayID, _ enabled: Bool) -> Bool

@_silgen_name("CoreDisplay_Display_GetUserBrightness")
private func CoreDisplay_Display_GetUserBrightness(_ display: CGDirectDisplayID) -> Float

@_silgen_name("CoreDisplay_Display_SetUserBrightness")
private func CoreDisplay_Display_SetUserBrightness(_ display: CGDirectDisplayID, _ value: Float) -> Bool

@_silgen_name("DisplayServicesGetBrightness")
private func DisplayServicesGetBrightness(_ display: CGDirectDisplayID, _ brightness: UnsafeMutablePointer<Float>) -> Int32

@_silgen_name("DisplayServicesSetBrightness")
private func DisplayServicesSetBrightness(_ display: CGDirectDisplayID, _ brightness: Float) -> Int32

@_silgen_name("SLSDisplaySupportsHDRMode")
private func SLSDisplaySupportsHDRMode(_ display: CGDirectDisplayID) -> Bool

@_silgen_name("SLSDisplayIsHDRModeEnabled")
private func SLSDisplayIsHDRModeEnabled(_ display: CGDirectDisplayID) -> Bool

@_silgen_name("SLSDisplaySetHDRModeEnabled")
private func SLSDisplaySetHDRModeEnabled(_ display: CGDirectDisplayID, _ enabled: Bool) -> Bool

func presentedColorDepth(_ colorDepth: Int) -> Int {
    // displayplacer can report RGB888 modes as color_depth:7 on some macOS/display links.
    colorDepth == 7 ? 8 : colorDepth
}

func colorDepthTitle(_ colorDepth: Int) -> String {
    "\(presentedColorDepth(colorDepth))-bit"
}

struct DisplayMode: Codable, Equatable, Hashable {
    var modeNumber: Int
    var width: Int
    var height: Int
    var hertz: Int?
    var colorDepth: Int?
    var scaling: String?
    var isCurrent: Bool
    var coreGraphicsModeID: Int?

    var resolution: String {
        "\(width)x\(height)"
    }

    var isHiDPI: Bool {
        scaling == "on"
    }

    var title: String {
        var parts: [String] = []
        if let hertz {
            parts.append("\(hertz)Hz")
        }
        if let colorDepth {
            parts.append(colorDepthTitle(colorDepth))
        }
        parts.append(isHiDPI ? "HiDPI" : "标准")
        return parts.joined(separator: "  ")
    }
}

struct DisplayInfo: Codable, Equatable {
    var persistentID: String
    var contextualID: UInt32?
    var serialID: String?
    var type: String
    var resolution: String?
    var hertz: Int?
    var colorDepth: Int?
    var scaling: String?
    var origin: String?
    var rotation: Int?
    var graphicsColorDepth: Int?
    var linkDescription: DisplayLinkDescription?
    var isBuiltin: Bool?
    var enabled: Bool?
    var isMain: Bool
    var online: Bool = true
    var modes: [DisplayMode] = []

    var title: String {
        let base = type.isEmpty ? persistentID.prefix(8) + "..." : type
        if isMain {
            return "\(base) - 主屏"
        }
        return String(base)
    }

    var detail: String {
        var parts: [String] = []
        if let resolution {
            parts.append(resolution)
        }
        if let hertz {
            parts.append("\(hertz)Hz")
        }
        if let contextualID {
            parts.append("id:\(contextualID)")
        }
        if scaling == "on" {
            parts.append("HiDPI")
        }
        if online == false {
            parts.append("离线/上次见到")
        }
        return parts.joined(separator: "  ")
    }

    var width: Int? {
        resolutionDimensions?.width
    }

    var height: Int? {
        resolutionDimensions?.height
    }

    private var resolutionDimensions: (width: Int, height: Int)? {
        guard let resolution else {
            return nil
        }
        let parts = resolution.split(separator: "x")
        guard parts.count == 2,
              let width = Int(parts[0]),
              let height = Int(parts[1]) else {
            return nil
        }
        return (width, height)
    }
}

struct DisplayLinkDescription: Codable, Equatable {
    var bitDepth: Int?
    var pixelEncoding: Int?
    var eotf: Int?
    var range: Int?

    var title: String {
        var parts: [String] = []
        if let bitDepth {
            parts.append("\(bitDepth)-bit")
        }
        if let pixelEncoding {
            parts.append(pixelEncodingTitle(pixelEncoding))
        }
        if let eotf {
            parts.append(eotfTitle(eotf))
        }
        if let range {
            parts.append(range == 1 ? "全范围" : "有限范围")
        }
        return parts.isEmpty ? "未知" : parts.joined(separator: "  ")
    }

    private func pixelEncodingTitle(_ value: Int) -> String {
        switch value {
        case 0:
            return "RGB"
        case 1:
            return "YCbCr 4:4:4"
        case 2:
            return "YCbCr"
        default:
            return "编码 \(value)"
        }
    }

    private func eotfTitle(_ value: Int) -> String {
        switch value {
        case 0:
            return "SDR"
        case 2:
            return "HDR"
        default:
            return "EOTF \(value)"
        }
    }
}

struct CommandResult {
    var status: Int32
    var stdout: String
    var stderr: String

    var combinedOutput: String {
        let output = [stdout, stderr].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return output.joined(separator: "\n")
    }
}

struct DisplayColorProfile {
    var profileID: String
    var name: String
    var path: String?
    var isCurrent: Bool
    var isDefault: Bool
}

struct ColorProfileOption {
    var name: String
    var path: String

    var normalizedPath: String {
        (path as NSString).standardizingPath.lowercased()
    }
}

final class Shell {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 20) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let tempDirectory = FileManager.default.temporaryDirectory
        let stdoutURL = tempDirectory.appendingPathComponent("DisplayBar-\(UUID().uuidString).stdout")
        let stderrURL = tempDirectory.appendingPathComponent("DisplayBar-\(UUID().uuidString).stderr")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)

        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
            try? FileManager.default.removeItem(at: stdoutURL)
            try? FileManager.default.removeItem(at: stderrURL)
        }

        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        try process.run()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }

        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            throw NSError(domain: "DisplayBar.Shell", code: 124, userInfo: [
                NSLocalizedDescriptionKey: "Command timed out: \(executable) \(arguments.joined(separator: " "))"
            ])
        }

        try? stdoutHandle.close()
        try? stderrHandle.close()
        let stdoutData = (try? Data(contentsOf: stdoutURL)) ?? Data()
        let stderrData = (try? Data(contentsOf: stderrURL)) ?? Data()

        return CommandResult(
            status: process.terminationStatus,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }
}

final class DisplayPlacer {
    let executable: String

    init(executable: String) {
        self.executable = executable
    }

    func list() throws -> [DisplayInfo] {
        let result = try Shell.run(executable, ["list"], timeout: 30)
        guard result.status == 0 else {
            throw NSError(domain: "DisplayBar.DisplayPlacer", code: Int(result.status), userInfo: [
                NSLocalizedDescriptionKey: result.combinedOutput.isEmpty ? "displayplacer list failed." : result.combinedOutput
            ])
        }
        return Self.parseList(result.stdout)
    }

    func setEnabled(_ enabled: Bool, display: DisplayInfo) throws -> CommandResult {
        let value = enabled ? "true" : "false"
        let result = try Shell.run(executable, ["id:\(display.persistentID) enabled:\(value)"], timeout: 30)
        return result
    }

    func setMode(_ mode: DisplayMode, for display: DisplayInfo, preserving displays: [DisplayInfo]) throws -> CommandResult {
        let arguments = Self.modeArguments(mode, for: display, preserving: displays)
        return try Shell.run(executable, arguments, timeout: 30)
    }

    static func modeArguments(_ mode: DisplayMode, for display: DisplayInfo, preserving displays: [DisplayInfo]) -> [String] {
        let targets = displays.contains { $0.persistentID == display.persistentID } ? displays : displays + [display]
        return targets.compactMap { current -> String? in
            guard current.online, current.enabled == true else {
                return nil
            }
            let origin = current.origin ?? "(0,0)"
            let degree = current.rotation ?? 0

            if current.persistentID == display.persistentID {
                return "id:\(current.persistentID) mode:\(mode.modeNumber) origin:\(origin) degree:\(degree)"
            }

            if let selected = current.modes.first(where: { $0.isCurrent }), selected.coreGraphicsModeID == nil {
                return "id:\(current.persistentID) mode:\(selected.modeNumber) origin:\(origin) degree:\(degree)"
            }

            guard let resolution = current.resolution,
                  let hertz = current.hertz,
                  let colorDepth = current.colorDepth,
                  let scaling = current.scaling else {
                return nil
            }

            return "id:\(current.persistentID) res:\(resolution) hz:\(hertz) color_depth:\(colorDepth) enabled:true scaling:\(scaling) origin:\(origin) degree:\(degree)"
        }

    }

    static func parseList(_ text: String) -> [DisplayInfo] {
        var displays: [DisplayInfo] = []
        var current: DisplayInfo?
        var parsingModes = false

        func finishCurrent() {
            guard let display = current else {
                return
            }
            displays.append(display)
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("Persistent screen id:") {
                finishCurrent()
                parsingModes = false
                let id = value(after: "Persistent screen id:", in: line)
                current = DisplayInfo(
                    persistentID: id,
                    contextualID: nil,
                    serialID: nil,
                    type: "",
                    resolution: nil,
                    hertz: nil,
                    colorDepth: nil,
                    scaling: nil,
                    origin: nil,
                    rotation: nil,
                    graphicsColorDepth: nil,
                    linkDescription: nil,
                    isBuiltin: false,
                    enabled: nil,
                    isMain: false,
                    modes: []
                )
                continue
            }

            if line.hasPrefix("Resolutions for rotation") {
                parsingModes = true
                continue
            }

            if parsingModes {
                if let mode = parseMode(line) {
                    current?.modes.append(mode)
                }
                continue
            }

            guard current != nil else {
                continue
            }

            if line.hasPrefix("Contextual screen id:") {
                current?.contextualID = UInt32(value(after: "Contextual screen id:", in: line))
            } else if line.hasPrefix("Serial screen id:") {
                current?.serialID = value(after: "Serial screen id:", in: line)
            } else if line.hasPrefix("Type:") {
                current?.type = value(after: "Type:", in: line)
            } else if line.hasPrefix("Resolution:") {
                current?.resolution = value(after: "Resolution:", in: line)
            } else if line.hasPrefix("Hertz:") {
                current?.hertz = Int(value(after: "Hertz:", in: line))
            } else if line.hasPrefix("Color Depth:") {
                current?.colorDepth = Int(value(after: "Color Depth:", in: line))
            } else if line.hasPrefix("Scaling:") {
                current?.scaling = value(after: "Scaling:", in: line)
            } else if line.hasPrefix("Origin:") {
                let origin = value(after: "Origin:", in: line)
                current?.isMain = origin.contains("main display")
                current?.origin = origin.replacingOccurrences(of: " - main display", with: "")
            } else if line.hasPrefix("Rotation:") {
                current?.rotation = Int(value(after: "Rotation:", in: line))
            } else if line.hasPrefix("Enabled:") {
                current?.enabled = value(after: "Enabled:", in: line).lowercased() == "true"
            }
        }

        finishCurrent()
        return displays
    }

    private static func value(after prefix: String, in line: String) -> String {
        String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    }

    private static func parseMode(_ line: String) -> DisplayMode? {
        let pattern = #"^mode\s+(\d+):\s+res:(\d+)x(\d+)(?:\s+hz:(\d+))?\s+color_depth:(\d+)(?:\s+scaling:(on|off))?(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range), match.numberOfRanges == 8 else {
            return nil
        }

        func capture(_ index: Int) -> String? {
            guard match.range(at: index).location != NSNotFound,
                  let range = Range(match.range(at: index), in: line) else {
                return nil
            }
            return String(line[range])
        }

        guard let modeNumber = capture(1).flatMap(Int.init),
              let width = capture(2).flatMap(Int.init),
              let height = capture(3).flatMap(Int.init) else {
            return nil
        }

        return DisplayMode(
            modeNumber: modeNumber,
            width: width,
            height: height,
            hertz: capture(4).flatMap(Int.init),
            colorDepth: capture(5).flatMap(Int.init),
            scaling: capture(6) ?? "off",
            isCurrent: capture(7)?.contains("current mode") == true,
            coreGraphicsModeID: nil
        )
    }
}

final class HDRController {
    struct State {
        var core: Bool?
        var sky: Bool?

        var isEnabled: Bool { core == true || sky == true }

        func matches(_ enabled: Bool) -> Bool {
            let readings = [core, sky].compactMap { $0 }
            return !readings.isEmpty && readings.allSatisfy { $0 == enabled }
        }
    }

    private func state(displayID: UInt32) -> State {
        let display = CGDirectDisplayID(displayID)
        return State(
            core: CoreDisplay_Display_SupportsHDRMode(display) ? CoreDisplay_Display_IsHDRModeEnabled(display) : nil,
            sky: SLSDisplaySupportsHDRMode(display) ? SLSDisplayIsHDRModeEnabled(display) : nil
        )
    }

    func confirmedEnabledState(displayID: UInt32) -> Bool? {
        let reading = state(displayID: displayID)
        if reading.matches(true) { return true }
        if reading.matches(false) { return false }
        return nil
    }

    func supports(displayID: UInt32) -> Bool {
        let display = CGDirectDisplayID(displayID)
        return CoreDisplay_Display_SupportsHDRMode(display) || SLSDisplaySupportsHDRMode(display)
    }

    func isEnabled(displayID: UInt32) -> Bool {
        state(displayID: displayID).isEnabled
    }

    func setEnabled(_ enabled: Bool, displayID: UInt32) throws {
        let display = CGDirectDisplayID(displayID)
        if CoreDisplay_Display_SupportsHDRMode(display) {
            _ = CoreDisplay_Display_SetHDRModeEnabled(display, enabled)
        }
        Thread.sleep(forTimeInterval: 0.15)
        if !state(displayID: displayID).matches(enabled), SLSDisplaySupportsHDRMode(display) {
            _ = SLSDisplaySetHDRModeEnabled(display, enabled)
        }
        let deadline = Date().addingTimeInterval(2)
        repeat {
            if state(displayID: displayID).matches(enabled) { return }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        throw NSError(domain: "DisplayBar.HDR", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "HDR 状态未达到请求值，或系统接口的读数不一致。请在系统显示设置中检查实际状态。"
        ])
    }
}

final class BrightnessController {
    func snapshotBrightness(displayID: UInt32) -> Float? {
        var value: Float = -1
        guard DisplayServicesGetBrightness(displayID, &value) == 0,
              value.isFinite, value >= 0, value <= 1 else { return nil }
        return value
    }

    func brightness(displayID: UInt32) -> Float? {
        var value: Float = -1
        let error = DisplayServicesGetBrightness(CGDirectDisplayID(displayID), &value)
        if error == 0, value.isFinite, value >= 0, value <= 1 {
            return value
        }

        let fallback = CoreDisplay_Display_GetUserBrightness(CGDirectDisplayID(displayID))
        guard fallback.isFinite, fallback >= 0, fallback <= 1,
              CoreDisplay_Display_SetUserBrightness(CGDirectDisplayID(displayID), fallback) else {
            return nil
        }
        return fallback
    }

    func setBrightness(_ brightness: Float, displayID: UInt32) throws {
        let clamped = min(max(brightness, 0), 1)
        let display = CGDirectDisplayID(displayID)
        if DisplayServicesSetBrightness(display, clamped) == 0 {
            return
        }

        if CoreDisplay_Display_SetUserBrightness(display, clamped) {
            return
        }

        throw NSError(domain: "DisplayBar.Brightness", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "macOS 没有接受亮度设置。这块屏幕可能需要 DDC/CI，或当前连接方式不允许第三方程序调整亮度。"
        ])
    }
}

final class ConnectionModeController {
    func setBitDepth(_ bitDepth: Int, display: DisplayInfo) throws {
        guard [8, 10, 12].contains(bitDepth) else {
            throw NSError(domain: "DisplayBar.ConnectionMode", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "不支持的 connectionMode 位深：\(bitDepth)-bit。"
            ])
        }

        try writeLink(display: display) { plist in
            WindowServerPreferences.updateBitDepth(in: plist, display: display, bitDepth: bitDepth,
                hdrEnabled: display.contextualID.flatMap { HDRController().confirmedEnabledState(displayID: $0) })
        }
    }

    func restoreLinkDescription(_ link: DisplayLinkDescription, display: DisplayInfo) throws {
        try writeLink(display: display) { plist in
            WindowServerPreferences.updateLinkDescription(in: plist, display: display, linkDescription: link,
                hdrEnabled: display.contextualID.flatMap { HDRController().confirmedEnabledState(displayID: $0) })
        }
    }

    private func writeLink(display: DisplayInfo, update: (NSMutableDictionary) -> Bool) throws {
        let urls = WindowServerPreferences.urls()
        var changed = false
        var lastError: Error?

        for url in urls {
            do {
                guard FileManager.default.isWritableFile(atPath: url.path) else {
                    continue
                }
                let data = try Data(contentsOf: url)
                guard let plist = try PropertyListSerialization.propertyList(
                    from: data,
                    options: [.mutableContainersAndLeaves],
                    format: nil
                ) as? NSMutableDictionary else {
                    continue
                }

                if update(plist) {
                    try backupIfNeeded(url)
                    let output = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    try output.write(to: url, options: .atomic)
                    changed = true
                }
            } catch {
                lastError = error
            }
        }

        guard changed else {
            throw NSError(domain: "DisplayBar.ConnectionMode", code: 2, userInfo: [
                NSLocalizedDescriptionKey: lastError?.localizedDescription ?? "没有找到可写的 WindowServer connectionMode 配置。"
            ])
        }

        _ = try? Shell.run("/usr/bin/killall", ["cfprefsd"], timeout: 5)
    }

    private func backupIfNeeded(_ url: URL) throws {
        let directory = url.deletingLastPathComponent().appendingPathComponent("DisplayBarBackups", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let backup = directory.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: backup.path) == false {
            try FileManager.default.copyItem(at: url, to: backup)
        }
    }

}

final class LaunchAtLoginController {
    private let label = "local.display-control-tool.DisplayBar.login"

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents")
            .appendingPathComponent("\(label).plist")
    }

    func isEnabled() -> Bool {
        guard let plist = NSDictionary(contentsOf: launchAgentURL) as? [String: Any],
              plist["Label"] as? String == label,
              let arguments = plist["ProgramArguments"] as? [String] else {
            return false
        }
        return arguments.contains(Bundle.main.bundlePath)
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try enable()
        } else {
            try disable()
        }
    }

    private func enable() throws {
        let directory = launchAgentURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-gj", Bundle.main.bundlePath],
            "RunAtLoad": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: launchAgentURL, options: .atomic)
    }

    private func disable() throws {
        let uid = getuid()
        _ = try? Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)", launchAgentURL.path], timeout: 5)
        if FileManager.default.fileExists(atPath: launchAgentURL.path) {
            try FileManager.default.removeItem(at: launchAgentURL)
        }
    }
}

final class ColorProfileController {
    let helperPath: String

    init(helperPath: String) {
        self.helperPath = helperPath
    }

    func displayProfiles(identifier: String) -> [DisplayColorProfile] {
        guard FileManager.default.isExecutableFile(atPath: helperPath),
              let result = try? Shell.run(helperPath, ["list", identifier], timeout: 15),
              result.status == 0 else {
            return []
        }
        return Self.parseDisplayProfiles(result.stdout)
    }

    func currentProfile(displayID: UInt32) -> DisplayColorProfile? {
        guard let unmanagedProfile = ColorSyncProfileCreateWithDisplayID(displayID) else {
            return nil
        }

        let profile = unmanagedProfile.takeRetainedValue()
        let description = ColorSyncProfileCopyDescriptionString(profile)?.takeRetainedValue() as String?
        var unmanagedError: Unmanaged<CFError>?
        let url = ColorSyncProfileGetURL(profile, &unmanagedError)?.takeUnretainedValue() as URL?
        return DisplayColorProfile(
            profileID: "1",
            name: description ?? url.map { Self.profileName(path: $0.path) } ?? "当前颜色配置",
            path: url?.path,
            isCurrent: true,
            isDefault: true
        )
    }

    func installedProfiles() -> [ColorProfileOption] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = [
            "/System/Library/ColorSync/Profiles",
            "/System/Library/CoreServices/Resources/Profiles",
            "/Library/ColorSync/Profiles",
            "\(home)/Library/ColorSync/Profiles"
        ]

        var byPath: [String: ColorProfileOption] = [:]
        let allowed = Set(["icc", "icm"])

        for root in roots {
            guard let enumerator = FileManager.default.enumerator(atPath: root) else {
                continue
            }
            for case let relative as String in enumerator {
                let ext = (relative as NSString).pathExtension.lowercased()
                guard allowed.contains(ext) else {
                    continue
                }
                let path = (root as NSString).appendingPathComponent(relative)
                guard Self.isDisplayICCProfile(path: path) else {
                    continue
                }
                byPath[path] = ColorProfileOption(name: Self.profileName(path: path), path: path)
            }
        }

        return byPath.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func setProfile(_ option: ColorProfileOption, displayIdentifier: String, profileID: String) throws {
        let result = try Shell.run(helperPath, ["set", displayIdentifier, profileID, option.path], timeout: 20)
        guard result.status == 0 else {
            let output = result.combinedOutput
            NSLog("DisplayBar ColorSync set failed: status=%d, verification=%@", result.status,
                  output.contains("set:unverified") ? "unconfirmed" : "rejected")
            throw NSError(domain: "DisplayBar.ColorProfile", code: Int(result.status), userInfo: [
                NSLocalizedDescriptionKey: output.contains("set:failed")
                    ? "ColorSync 没有接受本次颜色配置请求，系统未提供具体原因。请检查所选配置及屏幕连接状态，或在系统显示设置中修改。"
                    : (output.contains("set:unverified") ? "系统接受了颜色配置请求，但读回结果与目标不一致。请检查系统显示设置。" : (output.isEmpty ? "ColorSync did not accept the selected profile." : output))
            ])
        }
        if let displayID = UInt32(displayIdentifier) {
            try verifyCurrentProfile(option, displayID: displayID)
        }
    }

    private func verifyCurrentProfile(_ option: ColorProfileOption, displayID: UInt32) throws {
        let expectedURL = URL(fileURLWithPath: option.path).resolvingSymlinksInPath().standardizedFileURL
        var error: Unmanaged<CFError>?
        let expectedProfile = ColorSyncProfileCreateWithURL(expectedURL as CFURL, &error)?.takeRetainedValue()
        let expectedData = expectedProfile.flatMap { ColorSyncProfileCopyData($0, nil)?.takeRetainedValue() as Data? }
        let deadline = Date().addingTimeInterval(2)
        repeat {
            if let current = currentProfile(displayID: displayID), let path = current.path,
               URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL == expectedURL { return }
            if let profile = ColorSyncProfileCreateWithDisplayID(displayID)?.takeRetainedValue(),
               let data = ColorSyncProfileCopyData(profile, nil)?.takeRetainedValue() as Data?,
               let expectedData, data == expectedData { return }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        throw NSError(domain: "DisplayBar.ColorProfile", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "系统没有采用所选颜色配置。已重新读取当前配置，请检查系统显示设置。"
        ])
    }

    func resetProfile(displayIdentifier: String, profileID: String) throws {
        let result = try Shell.run(helperPath, ["reset", displayIdentifier, profileID], timeout: 20)
        guard result.status == 0 else {
            let output = result.combinedOutput
            NSLog("DisplayBar ColorSync reset failed: status=%d, verification=%@", result.status,
                  output.contains("set:unverified") ? "unconfirmed" : "rejected")
            throw NSError(domain: "DisplayBar.ColorProfile", code: Int(result.status), userInfo: [
                NSLocalizedDescriptionKey: output.contains("set:failed")
                    ? "ColorSync 没有接受本次恢复颜色配置请求，系统未提供具体原因。请检查屏幕连接状态，或在系统显示设置中恢复。"
                    : (output.contains("set:unverified") ? "恢复默认颜色配置后，系统读回状态未确认。请检查系统显示设置。" : (output.isEmpty ? "ColorSync did not reset the profile." : output))
            ])
        }
    }

    private static func parseDisplayProfiles(_ text: String) -> [DisplayColorProfile] {
        var profiles: [DisplayColorProfile] = []
        let pattern = #"profile id:(.*?) name:(.*?) default:(true|false) current:(true|false) value:(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return profiles
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  match.numberOfRanges == 6 else {
                continue
            }

            func capture(_ index: Int) -> String {
                guard let range = Range(match.range(at: index), in: line) else {
                    return ""
                }
                return String(line[range])
            }

            let value = capture(5)
            let path = value == "<factory>" ? nil : value
            let rawName = capture(2).trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = path.map { profileName(path: $0) }
            let displayName: String
            if let fileName, fileName.isEmpty == false {
                displayName = fileName
            } else if rawName.isEmpty {
                displayName = capture(1)
            } else {
                displayName = rawName
            }
            profiles.append(DisplayColorProfile(
                profileID: capture(1),
                name: displayName,
                path: path,
                isCurrent: capture(4) == "true",
                isDefault: capture(3) == "true"
            ))
        }

        return profiles
    }

    private static func profileName(path: String) -> String {
        if let displayName = displayProfileName(path: path) {
            return displayName
        }

        let url = URL(fileURLWithPath: path)
        var unmanagedError: Unmanaged<CFError>?
        guard let unmanagedProfile = ColorSyncProfileCreateWithURL(url as CFURL, &unmanagedError),
              let profile = Optional(unmanagedProfile.takeRetainedValue()),
              let unmanagedDescription = ColorSyncProfileCopyDescriptionString(profile) else {
            return url.deletingPathExtension().lastPathComponent
        }
        let description = unmanagedDescription.takeRetainedValue()
        return description as String
    }

    private static func displayProfileName(path: String) -> String? {
        let normalizedPath = (path as NSString).standardizingPath
        guard normalizedPath.contains("/ColorSync/Profiles/Displays/") else {
            return nil
        }

        let baseName = URL(fileURLWithPath: normalizedPath).deletingPathExtension().lastPathComponent
        let uuidLength = 36
        guard baseName.count > uuidLength + 1 else {
            return baseName.isEmpty ? nil : baseName
        }

        let uuidStart = baseName.index(baseName.endIndex, offsetBy: -uuidLength)
        let separator = baseName.index(before: uuidStart)
        guard baseName[separator] == "-" else {
            return baseName
        }

        let uuid = String(baseName[uuidStart...])
        let groupLengths = uuid.split(separator: "-", omittingEmptySubsequences: false).map(\.count)
        guard groupLengths == [8, 4, 4, 4, 12],
              uuid.allSatisfy({ $0 == "-" || $0.isHexDigit }) else {
            return baseName
        }

        let displayName = String(baseName[..<separator])
        return displayName.isEmpty ? baseName : displayName
    }

    private static func isDisplayICCProfile(path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return false
        }
        defer {
            try? handle.close()
        }
        let data = handle.readData(ofLength: 16)
        guard data.count >= 16 else {
            return false
        }
        let signature = String(bytes: data[12..<16], encoding: .ascii)
        return signature == "mntr"
    }
}


// Selection and execution use the same mode provider for each display.
enum DisplayModeSelection {
    static func menuModes(_ modes: [DisplayMode]) -> [DisplayMode] {
        var byKey: [String: DisplayMode] = [:]
        for mode in modes where mode.isCurrent || (mode.width >= 1024 && mode.height >= 536) {
            let key = "\(mode.resolution)-\(mode.hertz ?? 0)-\(mode.colorDepth ?? 0)-\(mode.isHiDPI)"
            if let previous = byKey[key], previous.isCurrent || (!mode.isCurrent && previous.modeNumber < mode.modeNumber) {
                continue
            }
            byKey[key] = mode
        }
        return Array(byKey.values)
    }

    static func bestMode(for display: DisplayInfo, resolution: String? = nil, hertz: Int? = nil,
                         colorDepth: Int? = nil, hiDPI: Bool? = nil) -> DisplayMode? {
        guard let targetResolution = resolution ?? display.resolution else { return nil }
        let targetHiDPI = hiDPI ?? (display.scaling == "on")
        let candidates = menuModes(display.modes).filter {
            $0.resolution == targetResolution && $0.isHiDPI == targetHiDPI &&
                (hertz == nil || $0.hertz == hertz) &&
                (colorDepth == nil || $0.colorDepth == colorDepth)
        }
        return candidates.sorted { left, right in
            let lhs = score(left, display: display)
            let rhs = score(right, display: display)
            return lhs == rhs ? left.modeNumber < right.modeNumber : lhs > rhs
        }.first
    }

    private static func score(_ mode: DisplayMode, display: DisplayInfo) -> Int {
        var score = mode.hertz == display.hertz ? 100_000 : 0
        if let currentRate = display.hertz, let rate = mode.hertz {
            score -= abs(currentRate - rate) * 100
        }
        if mode.colorDepth == display.colorDepth { score += 1_000 }
        if mode.isCurrent { score += 10 }
        return score
    }

    static func matches(_ mode: DisplayMode, display: DisplayInfo) -> Bool {
        guard display.online, display.enabled == true, display.resolution == mode.resolution,
              (display.scaling == "on") == mode.isHiDPI,
              mode.hertz == nil || display.hertz == mode.hertz else { return false }
        return display.modes.contains {
            $0.isCurrent && $0.modeNumber == mode.modeNumber &&
                $0.coreGraphicsModeID == mode.coreGraphicsModeID
        }
    }
}

enum WindowServerPreferences {
    static func isDisplayPreference(_ url: URL) -> Bool {
        let prefix = "com.apple.windowserver.displays."
        let name = url.lastPathComponent
        guard name.hasPrefix(prefix), name.hasSuffix(".plist") else { return false }
        let identifier = String(name.dropFirst(prefix.count).dropLast(".plist".count))
        return UUID(uuidString: identifier) != nil
    }

    static func urls(in directory: URL = FileManager.default.homeDirectoryForCurrentUser
                     .appendingPathComponent("Library/Preferences/ByHost")) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter(isDisplayPreference).sorted { $0.path < $1.path }
    }

    static func matches(_ record: [String: Any], display: DisplayInfo, hdrEnabled: Bool? = nil) -> Bool {
        guard let uuid = record["UUID"] as? String,
              uuid.caseInsensitiveCompare(display.persistentID) == .orderedSame,
              let info = record["CurrentInfo"] as? [String: Any],
              let width = number(info["Wide"]), let height = number(info["High"]),
              Int(width) == display.width, Int(height) == display.height,
              let scale = number(info["Scale"]),
              abs(scale - (display.scaling == "on" ? 2 : 1)) < 0.01 else { return false }
        if let rate = display.hertz {
            guard let configuredRate = number(info["Hz"]), abs(configuredRate - Double(rate)) < 1 else { return false }
        }
        if let rotation = display.rotation, let configuredRotation = number(record["Rotation"]),
           abs(configuredRotation - Double(rotation)) >= 0.01 { return false }
        if let hdrEnabled, let link = record["LinkDescription"] as? [String: Any],
           let eotf = number(link["EOTF"]), (eotf == 0 || eotf == 2), (eotf == 2) != hdrEnabled { return false }
        return true
    }

    // Only edit an existing link record for the current mode; never invent HDR/range/encoding defaults.
    static func updateBitDepth(in object: Any, display: DisplayInfo, bitDepth: Int, hdrEnabled: Bool? = nil) -> Bool {
        updateLinkDescription(in: object, display: display,
            linkDescription: DisplayLinkDescription(bitDepth: bitDepth), hdrEnabled: hdrEnabled)
    }

    static func updateLinkDescription(in object: Any, display: DisplayInfo,
                                      linkDescription: DisplayLinkDescription, hdrEnabled: Bool? = nil) -> Bool {
        var matched = false
        if let dictionary = object as? NSMutableDictionary {
            if let record = dictionary as? [String: Any], matches(record, display: display, hdrEnabled: hdrEnabled),
               let link = dictionary["LinkDescription"] as? NSMutableDictionary {
                if let value = linkDescription.bitDepth { link["BitDepth"] = value }
                if let value = linkDescription.pixelEncoding { link["PixelEncoding"] = value }
                if let value = linkDescription.eotf { link["EOTF"] = value }
                if let value = linkDescription.range { link["Range"] = value }
                matched = true
            }
            for value in dictionary.allValues {
                matched = updateLinkDescription(in: value, display: display, linkDescription: linkDescription, hdrEnabled: hdrEnabled) || matched
            }
        } else if let array = object as? NSMutableArray {
            for value in array {
                matched = updateLinkDescription(in: value, display: display, linkDescription: linkDescription, hdrEnabled: hdrEnabled) || matched
            }
        }
        return matched
    }

    static func descriptions(in object: Any, display: DisplayInfo, hdrEnabled: Bool? = nil) -> [DisplayLinkDescription] {
        if let record = object as? [String: Any] {
            var result: [DisplayLinkDescription] = []
            if matches(record, display: display, hdrEnabled: hdrEnabled), let link = record["LinkDescription"] as? [String: Any] {
                result.append(DisplayLinkDescription(
                    bitDepth: number(link["BitDepth"]).map(Int.init),
                    pixelEncoding: number(link["PixelEncoding"]).map(Int.init),
                    eotf: number(link["EOTF"]).map(Int.init),
                    range: number(link["Range"]).map(Int.init)
                ))
            }
            return result + record.values.flatMap { descriptions(in: $0, display: display, hdrEnabled: hdrEnabled) }
        }
        return (object as? [Any] ?? []).flatMap { descriptions(in: $0, display: display, hdrEnabled: hdrEnabled) }
    }

    static func unambiguousDescription(in object: Any, display: DisplayInfo, hdrEnabled: Bool? = nil) -> DisplayLinkDescription? {
        let matches = descriptions(in: object, display: display, hdrEnabled: hdrEnabled)
        guard let first = matches.first, matches.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }
}

enum PopupMenu {
    static func addOption(to popup: NSPopUpButton, title: String, representedObject: Any?, enabled: Bool) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = representedObject
        item.isEnabled = enabled
        popup.menu?.autoenablesItems = false
        popup.menu?.addItem(item)
    }
}
