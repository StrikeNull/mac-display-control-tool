import AppKit
import CoreGraphics
import Foundation

var checks = 0
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else { fatalError("FAIL: \(message)") }
}

let uuid = "00000000-0000-4000-8000-000000000001"
let fixture = """
Persistent screen id: \(uuid)
Contextual screen id: 2
Type: Test display
Resolution: 1920x1080
Hertz: 180
Color Depth: 8
Scaling: on
Origin: (0,0) - main display
Rotation: 0
Enabled: true
Resolutions for rotation 0:
  mode 5: res:1920x1080 hz:180 color_depth:8
  mode 6: res:1920x1080 hz:180 color_depth:8 scaling:on <-- current mode
  mode 7: res:1920x1080 color_depth:8 scaling:on
  mode 8: res:2560x1440 hz:180 color_depth:8
  mode 9: res:2560x1440 hz:144 color_depth:8 scaling:on
  mode 10: res:1280x800 hz:60 color_depth:8
"""
var display = DisplayPlacer.parseList(fixture)[0]
expect(display.modes.count == 6, "parse every mode, including unspecified refresh rate")
expect(display.modes.first { $0.isCurrent }?.modeNumber == 6, "recognize current-mode suffix")
expect(display.modes[0].scaling == "off", "omitted scaling means standard")
expect(display.modes[2].hertz == nil, "preserve unknown/variable refresh rate")
expect(display.modes.allSatisfy { $0.coreGraphicsModeID == nil }, "displayplacer IDs retain their provider")

let choice = DisplayModeSelection.bestMode(for: display, resolution: "2560x1440")
expect(choice?.modeNumber == 9, "keep HiDPI over a matching refresh rate in standard mode")
expect(DisplayModeSelection.bestMode(for: display, resolution: "1280x800") == nil, "reject a resolution without current scaling")
expect(DisplayModeSelection.bestMode(for: display, hertz: 180, hiDPI: false)?.modeNumber == 5, "toggle scaling only with an exact compatible mode")
expect(DisplayModeSelection.bestMode(for: display, hertz: 60, hiDPI: false) == nil, "reject unsupported scaling/rate combination")
expect(DisplayModeSelection.bestMode(for: display, hertz: 144) == nil, "refresh change preserves current resolution")
expect(DisplayModeSelection.matches(display.modes[1], display: display), "exact current mode verifies successfully")
expect(!DisplayModeSelection.matches(display.modes[0], display: display), "same size/rate in another scaling is not success")
var wrongID = display.modes[1]
wrongID.modeNumber = 100
expect(!DisplayModeSelection.matches(wrongID, display: display), "fallback to another mode is not success")
var duplicate = display.modes[1]
duplicate.modeNumber = 1
duplicate.isCurrent = false
expect(DisplayModeSelection.menuModes(display.modes + [duplicate]).contains { $0.modeNumber == 6 }, "deduplicate while preserving current ID")
var lowMode = display.modes[1]
lowMode.width = 800
lowMode.height = 450
expect(DisplayModeSelection.menuModes([lowMode]).count == 1, "keep a current low resolution visible")
let args = DisplayPlacer.modeArguments(display.modes[1], for: display, preserving: [])
expect(args.count == 1 && args[0].contains("mode:6") && !args[0].contains("res:"), "execute exact displayplacer ID, including a missing target in preservation list")
var secondDisplay = display
secondDisplay.persistentID = "OTHER"
let pairArgs = DisplayPlacer.modeArguments(display.modes[1], for: display, preserving: [display, secondDisplay])
expect(pairArgs.count == 2 && pairArgs[1].contains("mode:6"), "preserve another display by its exact current mode")

for core in [false, true] {
    for sky in [false, true] {
        let state = HDRController.State(core: core, sky: sky)
        expect(state.matches(false) == (!core && !sky), "HDR off requires all supported interfaces off")
        expect(state.matches(true) == (core && sky), "HDR on requires all supported interfaces on")
    }
}
expect(HDRController.State(core: nil, sky: false).matches(false), "ignore unsupported HDR interface")
expect(!HDRController.State(core: nil, sky: nil).matches(false), "unsupported HDR is not a successful toggle")

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DisplayBarTests-\(UUID())")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
let original = directory.appendingPathComponent("com.apple.windowserver.displays.\(uuid).plist")
for name in [original.lastPathComponent, "com.apple.windowserver.displays.\(uuid).DisplayBarBackup.plist",
             "com.apple.windowserver.displays.\(uuid).DisplayBarBackup.DisplayBarBackup.plist", "com.apple.windowserver.displays.invalid.plist"] {
    try Data().write(to: directory.appendingPathComponent(name))
}
expect(WindowServerPreferences.urls(in: directory).map { $0.lastPathComponent } == [original.lastPathComponent], "exclude recursive backups and unrelated files")

func record(rate: Int = 180, scale: Int = 2, eotf: Int = 0, withLink: Bool = true) -> [String: Any] {
    var result: [String: Any] = ["UUID": uuid, "Rotation": 0,
        "CurrentInfo": ["Wide": 1920, "High": 1080, "Hz": rate, "Scale": scale]]
    if withLink { result["LinkDescription"] = ["BitDepth": 8, "EOTF": eotf, "PixelEncoding": 0, "Range": 1] }
    return result
}
let source: [String: Any] = ["Configs": [record(), record(rate: 60), record(scale: 1), record(eotf: 2), record(withLink: false)]]
let serialized = try PropertyListSerialization.data(fromPropertyList: source, format: .binary, options: 0)
let plist = try PropertyListSerialization.propertyList(from: serialized, options: [.mutableContainersAndLeaves], format: nil) as! NSMutableDictionary
expect(WindowServerPreferences.updateBitDepth(in: plist, display: display, bitDepth: 10, hdrEnabled: false), "find a mutable current-mode link record")
let configs = plist["Configs"] as! [[String: Any]]
let link = configs[0]["LinkDescription"] as! [String: Int]
expect(link["BitDepth"] == 10, "save requested depth")
expect(link["EOTF"] == 0 && link["PixelEncoding"] == 0 && link["Range"] == 1, "preserve SDR/RGB/full-range settings")
expect((configs[1]["LinkDescription"] as! [String: Int])["BitDepth"] == 8, "leave other refresh-rate history intact")
expect((configs[2]["LinkDescription"] as! [String: Int])["BitDepth"] == 8, "leave other scaling history intact")
expect((configs[3]["LinkDescription"] as! [String: Int])["BitDepth"] == 8, "leave HDR history intact for an SDR request")
expect(configs[4]["LinkDescription"] == nil, "do not synthesize missing link encoding/range/HDR")
expect(WindowServerPreferences.unambiguousDescription(in: plist, display: display, hdrEnabled: false)?.bitDepth == 10, "read only a matching mode and HDR configuration")
let conflicting: [String: Any] = ["Configs": [record(), ["UUID": uuid, "CurrentInfo": ["Wide": 1920, "High": 1080, "Hz": 180, "Scale": 2], "LinkDescription": ["BitDepth": 10]]]]
expect(WindowServerPreferences.unambiguousDescription(in: conflicting, display: display) == nil, "conflicting history must report unknown, not the first entry")

let popup = NSPopUpButton()
PopupMenu.addOption(to: popup, title: "sRGB", representedObject: "path-A", enabled: true)
PopupMenu.addOption(to: popup, title: "sRGB", representedObject: "path-B", enabled: true)
expect(popup.numberOfItems == 2, "same-name ICC profiles remain separate menu entries")
expect(popup.item(at: 0)?.representedObject as? String == "path-A", "first ICC path retains its action")
popup.selectItem(at: 1)
expect(popup.selectedItem?.representedObject as? String == "path-B", "selection index identifies the second ICC path")

// Optional, read-only comparison with the machine's original displayplacer list.
if let executable = ProcessInfo.processInfo.environment["DISPLAYBAR_TEST_DISPLAYPLACER"] {
    let output = try Shell.run(executable, ["list"])
    expect(output.status == 0, "read live display modes")
    let displays = DisplayPlacer.parseList(output.stdout)
    let rawModeCount = output.stdout.components(separatedBy: .newlines).filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("mode ") }.count
    expect(displays.reduce(0) { $0 + $1.modes.count } == rawModeCount, "parse all live displayplacer modes")
    expect(displays.allSatisfy { !$0.modes.isEmpty }, "live mode lists are not lost")
    print("Live modes parsed: \(rawModeCount)")
    func liveUUID(_ id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id) else { return nil }
        return CFUUIDCreateString(kCFAllocatorDefault, uuid.takeRetainedValue()) as String?
    }
    var liveConfigurations: [SavedDisplayConfiguration] = []
    for var d in displays {
        guard let id = d.contextualID else { continue }
        d.online = CGDisplayIsOnline(id) != 0
        d.enabled = CGDisplayIsActive(id) != 0 || CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay
        d.isMain = CGDisplayIsMain(id) != 0
        d.origin = "(\(Int(CGDisplayBounds(id).origin.x)),\(Int(CGDisplayBounds(id).origin.y)))"
        d.rotation = Int(CGDisplayRotation(id).rounded())
        let mirror = CGDisplayMirrorsDisplay(id)
        let hdrState = HDRController().confirmedEnabledState(displayID: id)
        let configuration = SavedDisplayConfiguration(display: d,
            mirrorSourceID: mirror == kCGNullDirectDisplay ? nil : liveUUID(mirror),
            hdrEnabled: hdrState, brightness: BrightnessController().snapshotBrightness(displayID: id),
            colorProfile: SavedColorProfile.capture(displayID: id))
        if configuration.enabled {
            expect(configuration.mode(on: d) != nil, "live snapshot can resolve its current mode without reusing mode IDs")
        }
        liveConfigurations.append(configuration)
    }
    let liveSnapshot = DisplayPreset(displays: liveConfigurations)
    try liveSnapshot.validate()
    let liveStore = DisplayPresetStore(url: directory.appendingPathComponent("live-default.json"))
    try liveStore.save(liveSnapshot)
    let liveReloaded = try liveStore.load()
    expect(liveReloaded == liveSnapshot, "round-trip current hardware snapshot including readable ICC/HDR data without applying it")
    print("Read-only live snapshot validated: \(liveConfigurations.count) displays")
}
print("PASS: \(checks) regression checks")

// Full default-configuration persistence and orchestration use a simulated display backend.
func expectThrows(_ message: String, _ action: () throws -> Void) {
    do { try action(); expect(false, message) } catch { expect(true, message) }
}
let secondUUID = "00000000-0000-4000-8000-000000000002"
let thirdUUID = "00000000-0000-4000-8000-000000000003"
let iccBytes = Data("saved ICC fixture".utf8)
var defaultDisplay = display
defaultDisplay.serialID = "s111"
let defaultProfile = SavedColorProfile(name: "Saved sRGB", path: "/missing/original.icc", data: iccBytes)
defaultDisplay.linkDescription = DisplayLinkDescription(bitDepth: 10, pixelEncoding: 0, eotf: 0, range: 1)
var savedMain = SavedDisplayConfiguration(display: defaultDisplay, hdrEnabled: false, brightness: 0.65, colorProfile: defaultProfile)
var offDisplay = display
offDisplay.persistentID = secondUUID
offDisplay.serialID = "s222"
offDisplay.isMain = false
offDisplay.enabled = false
offDisplay.origin = "(-1920,0)"
let savedOff = SavedDisplayConfiguration(display: offDisplay)
let defaultSnapshot = DisplayPreset(displays: [savedMain, savedOff])
let store = DisplayPresetStore(url: directory.appendingPathComponent("defaults/config.json"))
let initialDefault = try store.load()
expect(initialDefault == nil, "no default exists before saving")
try store.save(defaultSnapshot)
let loaded = try store.load()
expect(loaded == defaultSnapshot, "persist every screen, mode, HDR, brightness, ICC bytes and link fields across reload")
expect(loaded?.displays[1].enabled == false, "persist disabled display state")
var invalid = defaultSnapshot
invalid.version = 999
expectThrows("reject unknown preset versions") { try store.save(invalid) }
let preservedDefault = try store.load()
expect(preservedDefault == defaultSnapshot, "an invalid save preserves the previous default atomically")
invalid = defaultSnapshot
invalid.displays[0].enabled = false
expectThrows("reject an all-off default") { try invalid.validate() }
invalid = defaultSnapshot
invalid.displays[0].origin = "not-a-point"
expectThrows("reject invalid layout coordinates") { try invalid.validate() }
invalid = defaultSnapshot
invalid.displays.append(savedMain)
expectThrows("reject duplicate display identities") { try invalid.validate() }
invalid = defaultSnapshot
invalid.displays[0].mirrorSourceID = secondUUID
expectThrows("reject a mirror pointing to an off display") { try invalid.validate() }
let restoredICC = try defaultProfile.materialize(in: directory.appendingPathComponent("ICC"))
let restoredICCData = try Data(contentsOf: restoredICC)
expect(restoredICCData == iccBytes, "embedded ICC survives removal of its original file")
let reusedICC = try defaultProfile.materialize(in: directory.appendingPathComponent("ICC"))
expect(reusedICC == restoredICC, "same profile reuses its content-derived backup path")
var renumbered = display
renumbered.serialID = "s111"
renumbered.modes = display.modes.map { mode in var m = mode; m.modeNumber += 300; return m }
expect(savedMain.mode(on: renumbered)?.modeNumber == 306, "restore resolves semantic mode attributes after mode IDs change")
var incompatible = renumbered
incompatible.modes.removeAll { $0.isHiDPI }
expect(savedMain.mode(on: incompatible) == nil, "restore never falls back silently from HiDPI to standard")
var duplicateSerial = renumbered
duplicateSerial.persistentID = thirdUUID
duplicateSerial.serialID = savedMain.serialID
var alias = renumbered
alias.persistentID = secondUUID
expect(DisplayPresetRestorer.match(savedMain, in: [PresetDisplayState(display: alias, saved: SavedDisplayConfiguration(display: alias))])?.display.persistentID == secondUUID, "unique serial can recover a changed persistent ID")
expect(DisplayPresetRestorer.match(savedMain, in: [alias, duplicateSerial].map { PresetDisplayState(display: $0, saved: SavedDisplayConfiguration(display: $0)) }) == nil, "duplicate serials cannot identify a different physical display")
var numeric = savedMain
numeric.persistentID = "2"
numeric.serialID = nil
var reused = display
reused.persistentID = "2"
expect(DisplayPresetRestorer.match(numeric, in: [PresetDisplayState(display: reused, saved: SavedDisplayConfiguration(display: reused))]) == nil, "never restore to a reused contextual ID")

final class FakePresetEnvironment: DisplayPresetEnvironment {
    var states: [PresetDisplayState]
    var events: [String] = []
    var failHDR = false
    var modesAfterHDR: [DisplayMode]?
    var missing: Set<String> = []
    init(_ displays: [DisplayInfo]) {
        states = displays.map { PresetDisplayState(display: $0, saved: SavedDisplayConfiguration(display: $0, hdrEnabled: true, brightness: 0.2)) }
    }
    func readDisplays() throws -> [PresetDisplayState] { states }
    func index(_ display: DisplayInfo) -> Int { states.firstIndex { $0.display.persistentID == display.persistentID }! }
    func enable(_ saved: SavedDisplayConfiguration) throws {
        events.append("enable:\(saved.persistentID)")
        if missing.contains(saved.persistentID) { throw presetError("missing display") }
        if let i = states.firstIndex(where: { $0.display.persistentID == saved.persistentID }) {
            states[i].display.online = true
            states[i].display.enabled = true
            states[i].saved.enabled = true
        }
    }
    func rotate(_ saved: SavedDisplayConfiguration, display: DisplayInfo) throws {
        let i = index(display)
        states[i].display.rotation = saved.rotation
        states[i].saved.rotation = saved.rotation
        events.append("rotate")
    }
    func setMode(_ mode: DisplayMode, display: DisplayInfo) throws {
        let i = index(display)
        events.append("mode:\(display.persistentID)")
        states[i].display.resolution = mode.resolution
        states[i].display.hertz = mode.hertz
        states[i].display.scaling = mode.scaling
        states[i].display.colorDepth = mode.colorDepth
        states[i].saved.resolution = mode.resolution
        states[i].saved.hertz = mode.hertz
        states[i].saved.hiDPI = mode.isHiDPI
        states[i].saved.colorDepth = mode.colorDepth
    }
    func setHDR(_ enabled: Bool, display: DisplayInfo) throws {
        events.append("hdr")
        if failHDR { throw presetError("HDR rejected") }
        states[index(display)].saved.hdrEnabled = enabled
        if let modesAfterHDR { states[index(display)].display.modes = modesAfterHDR }
    }
    func setLink(_ link: DisplayLinkDescription, display: DisplayInfo) throws { events.append("link"); states[index(display)].saved.linkDescription = link }
    func setBrightness(_ value: Float, display: DisplayInfo) throws { events.append("brightness"); states[index(display)].saved.brightness = value }
    func setProfile(_ profile: SavedColorProfile, display: DisplayInfo) throws { events.append("profile"); states[index(display)].saved.colorProfile = profile }
    func disable(_ display: DisplayInfo) throws {
        events.append("disable:\(display.persistentID)")
        states[index(display)].display.enabled = false
        states[index(display)].saved.enabled = false
    }
    func setLayout(_ entries: [(SavedDisplayConfiguration, DisplayInfo)]) throws {
        events.append("layout")
        for (saved, display) in entries {
            let i = index(display)
            states[i].saved.origin = saved.origin
            states[i].saved.isMain = saved.isMain
            states[i].saved.mirrorSourceID = saved.mirrorSourceID
        }
    }
}
var mainNow = display
mainNow.enabled = false
mainNow.scaling = "off"
mainNow.hertz = 60
mainNow.modes = renumbered.modes
var secondaryNow = offDisplay
secondaryNow.enabled = true
let backend = FakePresetEnvironment([mainNow, secondaryNow])
let completeReport = try DisplayPresetRestorer(environment: backend).restore(defaultSnapshot)
expect(completeReport.isComplete, "restore all saved fields and both power states")
expect(backend.events.first == "enable:\(uuid)", "enable desired display before changing or disabling others")
expect(backend.events.firstIndex(of: "profile")! < backend.events.firstIndex(of: "disable:\(secondUUID)")!, "finish color restoration before switching off the other screen")
expect(backend.events.last == "layout", "restore layout/mirroring after commands that may reset them")
expect(backend.states[0].saved.colorProfile?.data == iccBytes, "restore backed-up ICC contents")
expect(backend.states[0].saved.brightness == 0.65, "restore software brightness")
expect(backend.states[0].saved.linkDescription == savedMain.linkDescription, "restore full saved link request")
let partialBackend = FakePresetEnvironment([mainNow, secondaryNow])
partialBackend.failHDR = true
let partialReport = try DisplayPresetRestorer(environment: partialBackend).restore(defaultSnapshot)
expect(!partialReport.isComplete && partialReport.issues.contains { $0.contains("HDR") }, "report a rejected HDR change instead of claiming complete restoration")
expect(partialBackend.events.contains("profile") && partialBackend.events.contains("layout"), "a failed field does not block independent color and layout restoration")
let missingBackend = FakePresetEnvironment([secondaryNow])
missingBackend.missing = [uuid]
let missingReport = try DisplayPresetRestorer(environment: missingBackend).restore(defaultSnapshot)
expect(!missingReport.isComplete, "missing saved screen is a partial restore")
expect(!missingBackend.events.contains { $0.hasPrefix("disable:") }, "never switch off the remaining screen when the desired screen is unavailable")
expect(missingBackend.states[0].saved.enabled, "keep a usable display on after missing-screen recovery")
var mirrorDisplay = offDisplay
mirrorDisplay.enabled = true
mirrorDisplay.origin = "(0,0)"
let savedMirror = SavedDisplayConfiguration(display: mirrorDisplay, mirrorSourceID: uuid)
let mirrorPreset = DisplayPreset(displays: [savedMain, savedMirror])
try mirrorPreset.validate()
let mirrorBackend = FakePresetEnvironment([display, mirrorDisplay])
let mirrorReport = try DisplayPresetRestorer(environment: mirrorBackend).restore(mirrorPreset)
expect(mirrorReport.isComplete && mirrorBackend.states[1].saved.mirrorSourceID == uuid, "restore mirror topology along with all screen fields")
expect(!partialBackend.events.contains("link"), "do not apply saved link encoding when HDR or mode restoration failed")
let delayedModeBackend = FakePresetEnvironment([mainNow, secondaryNow])
delayedModeBackend.states[0].display.modes.removeAll { $0.isHiDPI }
delayedModeBackend.modesAfterHDR = renumbered.modes
let delayedReport = try DisplayPresetRestorer(environment: delayedModeBackend).restore(defaultSnapshot)
expect(delayedReport.isComplete, "resolve a target mode that appears only after restoring HDR")
expect(delayedModeBackend.events.firstIndex(of: "hdr")! < delayedModeBackend.events.firstIndex(of: "mode:\(uuid)")!, "allow HDR-first restoration on links requiring it")
let changedOriginal = directory.appendingPathComponent("changed.icc")
try Data("replacement profile".utf8).write(to: changedOriginal)
let changedProfile = SavedColorProfile(name: "Saved", path: changedOriginal.path, data: iccBytes)
let materializedChanged = try changedProfile.materialize(in: directory.appendingPathComponent("ICC"))
let materializedData = try Data(contentsOf: materializedChanged)
expect(materializedChanged != changedOriginal && materializedData == iccBytes, "restore embedded ICC when the original path now contains another profile")
let corruptStore = DisplayPresetStore(url: directory.appendingPathComponent("corrupt.json"))
try Data("invalid JSON".utf8).write(to: corruptStore.url)
expectThrows("corrupt default data is rejected before restoration") { _ = try corruptStore.load() }
invalid = defaultSnapshot
invalid.displays[0].hdrEnabled = true
expectThrows("reject contradictory HDR and saved EOTF") { try invalid.validate() }
let linkRequest = DisplayLinkDescription(bitDepth: 8, pixelEncoding: 2, eotf: 0, range: 0)
expect(WindowServerPreferences.updateLinkDescription(in: plist, display: display, linkDescription: linkRequest, hdrEnabled: false), "restore a complete saved link request in a matching current record")
expect(WindowServerPreferences.unambiguousDescription(in: plist, display: display, hdrEnabled: false) == linkRequest, "restore saved encoding and range along with requested depth")
print("PASS: \(checks) total Swift regression checks (including default configurations)")
