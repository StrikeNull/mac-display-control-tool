import AppKit
import ColorSync
import CoreGraphics
import Darwin
import Foundation

enum MenuAction {
    case refresh
    case saveDefaultConfiguration
    case restoreDefaultConfiguration
    case launchAtLogin(Bool)
    case projection(DisplayProjectionMode)
    case arrangement(DisplayArrangement)
    case openDisplayArrangementSettings
    case enable(DisplayInfo)
    case disable(DisplayInfo)
    case makeMain(DisplayInfo)
    case hdr(DisplayInfo, Bool)
    case displayMode(DisplayInfo, DisplayMode)
    case displayResolution(DisplayInfo, String)
    case displayRefreshRate(DisplayInfo, Int)
    case displayColorDepth(DisplayInfo, Int)
    case displayHiDPI(DisplayInfo, Bool)
    case displayBrightness(DisplayInfo, Float)
    case colorProfile(DisplayInfo, ColorProfileOption)
    case resetColorProfile(DisplayInfo)
    case rescue(DisplayInfo?)
    case quit
}

enum DisplayProjectionMode {
    case extend
    case duplicate
    case mainOnly
    case secondaryOnly

    var title: String {
        switch self {
        case .extend:
            return "扩展"
        case .duplicate:
            return "复制"
        case .mainOnly:
            return "仅主屏"
        case .secondaryOnly:
            return "仅副屏"
        }
    }
}

enum DisplayArrangement {
    case secondaryLeft
    case secondaryRight
    case secondaryAbove
    case secondaryBelow

    var title: String {
        switch self {
        case .secondaryLeft:
            return "副屏在左"
        case .secondaryRight:
            return "副屏在右"
        case .secondaryAbove:
            return "副屏在上"
        case .secondaryBelow:
            return "副屏在下"
        }
    }
}

final class ActionBox: NSObject {
    let action: MenuAction

    init(_ action: MenuAction) {
        self.action = action
    }
}

final class ActionButton: NSButton {
    var menuAction: MenuAction?
}

final class BrightnessSlider: NSSlider {
    var display: DisplayInfo?
    weak var valueLabel: NSTextField?
}

final class FlippedView: NSView {
    override var isFlipped: Bool {
        true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let hdr = HDRController()
    private let brightness = BrightnessController()
    private let connectionMode = ConnectionModeController()
    private let launchAtLogin = LaunchAtLoginController()
    private var colorProfiles: ColorProfileController!
    private var displayPlacer: DisplayPlacer!
    private var projectRoot: URL!
    private var onlineDisplays: [DisplayInfo] = []
    private var knownDisplays: [DisplayInfo] = []
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var colorProfileOperationInFlight = false
    private var colorSections: [String: NSStackView] = [:]
    private var alertPresentationInFlight = false
    private let presetStore = DisplayPresetStore()
    private var defaultPreset: DisplayPreset?
    private var presetOperationInFlight = false
    private var presetStatus = "尚未保存默认配置"
    private weak var presetStatusField: NSTextField?

    private lazy var displayplacerPath: String = Self.firstExecutablePath([
        ProcessInfo.processInfo.environment["DISPLAYPLACER"],
        Self.bundledResource("displayplacer")?.path,
        "/opt/homebrew/bin/displayplacer",
        "/usr/local/bin/displayplacer"
    ].compactMap { $0 }) ?? "/opt/homebrew/bin/displayplacer"
    private let knownDisplaysKey = "knownDisplays"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        projectRoot = Self.findProjectRoot()
        displayPlacer = DisplayPlacer(executable: displayplacerPath)
        colorProfiles = ColorProfileController(helperPath: Self.bundledResource("profilectl")?.path ?? projectRoot.appendingPathComponent("statusbar-tool/build/profilectl").path)

        configureStatusItemButton()
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self

        do {
            defaultPreset = try presetStore.load()
            if let preset = defaultPreset { presetStatus = defaultPresetSummary(preset) }
        } catch { presetStatus = "默认配置读取失败：\(error.localizedDescription)" }
        loadKnownDisplays()
        refreshDisplays(showErrors: false)
        rebuildMenu()
    }

    private func configureStatusItemButton() {
        guard let button = statusItem.button else {
            return
        }
        button.title = "DB"
        button.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        button.toolTip = "DisplayBar"
        button.target = self
        button.action = #selector(togglePopover(_:))
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }

        if !presetOperationInFlight { refreshDisplays(showErrors: false) }
        rebuildPopover()
        guard let button = statusItem.button else {
            return
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        startPopoverEventMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        stopPopoverEventMonitors()
    }

    private func startPopoverEventMonitors() {
        stopPopoverEventMonitors()

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else {
                return event
            }
            if event.type == .keyDown, event.keyCode == 53 {
                self.popover.performClose(nil)
                return nil
            }
            if self.popover.isShown,
               event.window !== self.popover.contentViewController?.view.window,
               event.window !== self.statusItem.button?.window {
                self.popover.performClose(nil)
            }
            return event
        }

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.popover.performClose(nil)
            }
        }
    }

    private func stopPopoverEventMonitors() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
    }

    @objc private func handleMenuAction(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ActionBox else {
            return
        }
        let action = box.action
        performAction(action)
    }

    @objc private func handleControlAction(_ sender: NSControl) {
        guard let button = sender as? ActionButton,
              let action = button.menuAction else {
            return
        }
        performAction(action)
    }

    @objc private func handlePopUpSelection(_ sender: NSPopUpButton) {
        guard let box = sender.selectedItem?.representedObject as? ActionBox else {
            return
        }
        performAction(box.action)
    }

    @objc private func handleBrightnessSlider(_ sender: BrightnessSlider) {
        guard let display = sender.display else {
            return
        }
        sender.valueLabel?.stringValue = "\(Int((sender.doubleValue * 100).rounded()))%"
        performAction(.displayBrightness(display, Float(sender.doubleValue)))
    }

    private func performAction(_ action: MenuAction) {
        guard !presetOperationInFlight else { return }
        switch action {
        case .saveDefaultConfiguration:
            saveDefaultConfiguration()
        case .restoreDefaultConfiguration:
            restoreDefaultConfiguration()
        case .refresh:
            refreshDisplays(showErrors: true)
            rebuildMenu()
        case .launchAtLogin(let enabled):
            performLaunchAtLogin(enabled)
        case .projection(let mode):
            performProjectionMode(mode)
        case .arrangement(let arrangement):
            performArrangement(arrangement)
        case .openDisplayArrangementSettings:
            openDisplayArrangementSettings()
        case .enable(let display):
            performDisplayEnable(true, display: display)
        case .disable(let display):
            performDisplayEnable(false, display: display)
        case .makeMain(let display):
            performMakeMain(display)
        case .hdr(let display, let enabled):
            performHDR(enabled, display: display)
        case .displayMode(let display, let mode):
            performDisplayMode(mode, display: display)
        case .displayResolution(let display, let resolution):
            performDisplayResolution(resolution, display: display)
        case .displayRefreshRate(let display, let hertz):
            performDisplayRefreshRate(hertz, display: display)
        case .displayColorDepth(let display, let colorDepth):
            performDisplayColorDepth(colorDepth, display: display)
        case .displayHiDPI(let display, let enabled):
            performDisplayHiDPI(enabled, display: display)
        case .displayBrightness(let display, let value):
            performDisplayBrightness(value, display: display)
        case .colorProfile(let display, let option):
            performColorProfile(option, display: display)
        case .resetColorProfile(let display):
            resetColorProfile(display)
        case .rescue(let display):
            performRescue(display)
        case .quit:
            NSApp.terminate(nil)
        }
    }

    private func shouldReopenMenu(after action: MenuAction) -> Bool {
        switch action {
        case .displayMode, .displayResolution, .displayRefreshRate, .displayHiDPI, .hdr:
            return true
        default:
            return false
        }
    }

    private func reopenMenuSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.statusItem.button?.performClick(nil)
        }
    }

    private func rebuildPopover(restoring scrollOrigin: NSPoint? = nil) {
        colorSections.removeAll()
        let contentView = FlippedView()
        contentView.translatesAutoresizingMaskIntoConstraints = false

        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(stack)
        scrollView.documentView = documentView
        contentView.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: documentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: 460),
            documentView.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        addPopoverHeader(to: stack)
        addGlobalPopoverControls(to: stack)

        let displays = visibleDisplays()
        if displays.isEmpty {
            stack.addArrangedSubview(label("没有读到显示器", font: .systemFont(ofSize: 13), color: .secondaryLabelColor))
        } else {
            for display in displays {
                stack.addArrangedSubview(displaySection(for: display))
            }
        }
        addRecoverableDisplays(to: stack)

        let controller = NSViewController()
        controller.view = contentView
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: 488, height: 700)
        if presetOperationInFlight { disableColorControls(in: contentView) }

        if let scrollOrigin {
            DispatchQueue.main.async {
                scrollView.contentView.scroll(to: scrollOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }

    private func addPopoverHeader(to stack: NSStackView) {
        let row = horizontalStack(spacing: 8)
        let title = label("DisplayBar", font: .boldSystemFont(ofSize: 16))
        row.addArrangedSubview(title)
        row.addArrangedSubview(flexibleSpace())
        row.addArrangedSubview(actionButton("刷新", action: .refresh))
        row.addArrangedSubview(actionButton("退出", action: .quit))
        stack.addArrangedSubview(row)
    }

    private func addGlobalPopoverControls(to stack: NSStackView) {
        let box = sectionBox()
        let section = verticalStack(spacing: 8)
        box.contentView?.addSubview(section)
        pin(section, to: box.contentView)

        let presetRow = horizontalStack(spacing: 8)
        presetRow.addArrangedSubview(actionButton("保存当前配置为默认", action: .saveDefaultConfiguration,
                                                enabled: !presetOperationInFlight && !colorProfileOperationInFlight))
        presetRow.addArrangedSubview(actionButton("恢复默认配置", action: .restoreDefaultConfiguration,
                                                enabled: defaultPreset != nil && !presetOperationInFlight && !colorProfileOperationInFlight))
        section.addArrangedSubview(presetRow)
        let status = label(presetStatus, font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        status.lineBreakMode = .byTruncatingTail
        status.toolTip = defaultPreset.map { defaultPresetSummary($0) + "\n" + $0.captureNotes.joined(separator: "\n") } ?? presetStatus
        presetStatusField = status
        section.addArrangedSubview(status)

        let projection = popUpButton(
            title: "屏幕模式",
            options: [
                ("扩展", .projection(.extend), activeDisplays.count >= 2),
                ("复制", .projection(.duplicate), activeDisplays.count >= 2),
                ("仅主屏", .projection(.mainOnly), activeDisplays.count >= 2),
                ("仅副屏", .projection(.secondaryOnly), activeDisplays.count >= 2)
            ],
            selectedTitle: nil
        )
        section.addArrangedSubview(labeledRow("屏幕模式", control: projection))

        let arrangement = popUpButton(
            title: "屏幕排列",
            options: [
                ("副屏在左", .arrangement(.secondaryLeft), activeDisplays.count >= 2),
                ("副屏在右", .arrangement(.secondaryRight), activeDisplays.count >= 2),
                ("副屏在上", .arrangement(.secondaryAbove), activeDisplays.count >= 2),
                ("副屏在下", .arrangement(.secondaryBelow), activeDisplays.count >= 2)
            ],
            selectedTitle: nil
        )
        section.addArrangedSubview(labeledRow("屏幕排列", control: arrangement))
        section.addArrangedSubview(actionButton("屏幕排列（系统配置）", action: .openDisplayArrangementSettings))

        let startsAtLogin = launchAtLogin.isEnabled()
        section.addArrangedSubview(checkbox("开机启动", checked: startsAtLogin, action: .launchAtLogin(!startsAtLogin)))

        stack.addArrangedSubview(box)
    }

    private func displaySection(for display: DisplayInfo) -> NSView {
        let box = sectionBox()
        let section = verticalStack(spacing: 8)
        box.contentView?.addSubview(section)
        pin(section, to: box.contentView)

        let titleRow = horizontalStack(spacing: 8)
        titleRow.addArrangedSubview(label(display.title, font: .boldSystemFont(ofSize: 14)))
        titleRow.addArrangedSubview(flexibleSpace())
        if display.online && display.enabled == true && display.isMain == false {
            titleRow.addArrangedSubview(actionButton("设为主屏幕", action: .makeMain(display)))
        }
        section.addArrangedSubview(titleRow)

        if display.detail.isEmpty == false {
            section.addArrangedSubview(label(display.detail, font: .systemFont(ofSize: 12), color: .secondaryLabelColor))
        }

        let powerRow = horizontalStack(spacing: 8)
        let canPowerControl = display.isBuiltin != true
        powerRow.addArrangedSubview(actionButton("开启屏幕", action: .enable(display), enabled: canPowerControl && (display.online == false || display.enabled != true)))
        powerRow.addArrangedSubview(actionButton("关闭屏幕", action: .disable(display), enabled: canPowerControl && display.online && enabledDisplayCount > 1))
        if canPowerControl, display.online == false && FileManager.default.isExecutableFile(atPath: patchedPath.path) {
            powerRow.addArrangedSubview(actionButton("救援开启", action: .rescue(display)))
        }
        section.addArrangedSubview(powerRow)

        section.addArrangedSubview(label(currentDisplayModeTitle(display), font: .systemFont(ofSize: 12), color: .secondaryLabelColor))
        addBrightnessControl(for: display, to: section)
        addDisplayModeControls(for: display, to: section)
        addToggleControls(for: display, to: section)
        let colorSection = verticalStack(spacing: 8)
        addColorControls(for: display, to: colorSection)
        colorSections[display.persistentID] = colorSection
        section.addArrangedSubview(colorSection)

        return box
    }

    private func addBrightnessControl(for display: DisplayInfo, to section: NSStackView) {
        guard display.online, display.enabled == true, let displayID = display.contextualID else {
            return
        }

        guard let current = brightness.brightness(displayID: displayID) else {
            section.addArrangedSubview(labeledRow(
                "亮度",
                control: label("当前屏幕不支持软件亮度控制", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
            ))
            return
        }

        let row = horizontalStack(spacing: 8)
        let slider = BrightnessSlider(value: Double(current), minValue: 0, maxValue: 1, target: self, action: #selector(handleBrightnessSlider(_:)))
        slider.display = display
        slider.controlSize = .small
        slider.isContinuous = false
        slider.widthAnchor.constraint(equalToConstant: 270).isActive = true
        row.addArrangedSubview(slider)

        let percent = Int((current * 100).rounded())
        let valueLabel = label("\(percent)%", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 54).isActive = true
        slider.valueLabel = valueLabel
        row.addArrangedSubview(valueLabel)

        section.addArrangedSubview(labeledRow("亮度", control: row))
    }

    private func addRecoverableDisplays(to stack: NSStackView) {
        let visibleIDs = Set(visibleDisplays().map(\.persistentID))
        let recoverable = mergedDisplays().filter { display in
            visibleIDs.contains(display.persistentID) == false &&
                (display.online == false || display.enabled != true)
        }
        guard recoverable.isEmpty == false else {
            return
        }

        let box = sectionBox()
        let section = verticalStack(spacing: 8)
        box.contentView?.addSubview(section)
        pin(section, to: box.contentView)
        section.addArrangedSubview(label("已关闭/离线屏幕", font: .boldSystemFont(ofSize: 13)))

        for display in recoverable {
            let row = horizontalStack(spacing: 8)
            row.addArrangedSubview(label(display.title, font: .systemFont(ofSize: 12), color: .secondaryLabelColor))
            row.addArrangedSubview(flexibleSpace())
            row.addArrangedSubview(actionButton("开启", action: .enable(display)))
            if display.online == false && FileManager.default.isExecutableFile(atPath: patchedPath.path) {
                row.addArrangedSubview(actionButton("救援", action: .rescue(display)))
            }
            section.addArrangedSubview(row)
        }

        stack.addArrangedSubview(box)
    }

    private func addDisplayModeControls(for display: DisplayInfo, to section: NSStackView) {
        guard display.online, display.modes.isEmpty == false else {
            section.addArrangedSubview(label("没有模式列表", font: .systemFont(ofSize: 12), color: .secondaryLabelColor))
            return
        }

        let modes = displayModeMenuModes(display.modes)
        let grouped = Dictionary(grouping: modes, by: { $0.resolution })
        let resolutions = grouped.keys.sorted { left, right in
            let lhs = grouped[left]?.first
            let rhs = grouped[right]?.first
            if lhs?.width != rhs?.width {
                return (lhs?.width ?? 0) > (rhs?.width ?? 0)
            }
            return (lhs?.height ?? 0) > (rhs?.height ?? 0)
        }
        let resolutionPopup = popUpButton(
            title: "分辨率",
            options: resolutions.map { resolution in
                let mode = bestMode(for: display, resolution: resolution)
                var title = resolution
                if let mode, mode.hertz != display.hertz, let rate = mode.hertz {
                    title += "（\(rate)Hz）"
                } else if mode == nil {
                    title += display.scaling == "on" ? "（仅标准模式）" : "（仅 HiDPI）"
                }
                return (title, MenuAction.displayResolution(display, resolution), mode != nil)
            },
            selectedTitle: nil,
            selectedIndex: resolutions.firstIndex { $0 == display.resolution }
        )
        section.addArrangedSubview(labeledRow("分辨率", control: resolutionPopup))

        let sourceModes = modes.filter { $0.resolution == display.resolution && $0.isHiDPI == (display.scaling == "on") }
        let rates = Array(Set(sourceModes.compactMap(\.hertz))).sorted(by: >)
        let refreshPopup = popUpButton(
            title: "刷新率",
            options: rates.map { ("\($0)Hz", MenuAction.displayRefreshRate(display, $0), true) },
            selectedTitle: display.hertz.map { "\($0)Hz" }
        )
        section.addArrangedSubview(labeledRow("刷新率", control: refreshPopup))

        let configuredDepth = display.linkDescription?.bitDepth.map { "\($0)-bit" } ?? "未知"
        let colorDepthPopup = popUpButton(
            title: "颜色位数",
            options: [
                ("8-bit", MenuAction.displayColorDepth(display, 8), true),
                ("10-bit", MenuAction.displayColorDepth(display, 10), true)
            ],
            selectedTitle: configuredDepth
        )
        section.addArrangedSubview(labeledRow("位深请求", control: colorDepthPopup))

        let graphicsDepth = display.graphicsColorDepth
            .map { "\($0)-bit" } ?? display.colorDepth.map(colorDepthTitle) ?? "未知"
        section.addArrangedSubview(labeledRow(
            "图形位深",
            control: label(graphicsDepth, font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        ))

        let linkDepth = display.linkDescription?.title ?? "未知"
        section.addArrangedSubview(labeledRow(
            "保存的链路",
            control: label(linkDepth, font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        ))
        section.addArrangedSubview(label("位深请求仅保存配置，实际输出由 macOS 与屏幕协商。", font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
    }

    private func addToggleControls(for display: DisplayInfo, to section: NSStackView) {
        let row = horizontalStack(spacing: 14)
        let hiDPIEnabled = display.scaling == "on"
        let canToggle = bestMode(for: display, hertz: display.hertz, hiDPI: !hiDPIEnabled) != nil
        let hiDPI = checkbox("HiDPI", checked: hiDPIEnabled, action: .displayHiDPI(display, !hiDPIEnabled), enabled: display.online && canToggle)
        hiDPI.toolTip = canToggle ? "保留当前分辨率和刷新率" : "当前分辨率/刷新率没有对应的另一种缩放模式"
        row.addArrangedSubview(hiDPI)

        if display.online, let contextualID = display.contextualID, hdr.supports(displayID: contextualID) {
            let enabled = hdr.isEnabled(displayID: contextualID)
            row.addArrangedSubview(checkbox("HDR", checked: enabled, action: .hdr(display, !enabled)))
        } else {
            let hdrLabel = label("HDR 不支持", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
            row.addArrangedSubview(hdrLabel)
        }
        section.addArrangedSubview(row)
    }

    private func addColorControls(for display: DisplayInfo, to section: NSStackView) {
        guard display.online else {
            section.addArrangedSubview(label("颜色配置：屏幕离线", font: .systemFont(ofSize: 12), color: .secondaryLabelColor))
            return
        }

        let profileLookup = colorProfileLookup(for: display)
        let currentProfiles = profileLookup.profiles
        let current = currentProfiles.first { $0.isCurrent } ?? currentProfiles.first
        let canWriteProfiles = colorProfilesCanWrite(for: display)
        let currentName = displayName(forProfileName: current?.name, path: current?.path)
        let currentValue = label(currentName ?? "未知", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        section.addArrangedSubview(labeledRow("当前颜色配置", control: currentValue))

        var options = colorProfileOptions(for: display, profiles: currentProfiles)
        if let currentPath = current?.path,
           options.contains(where: { $0.path == currentPath }) == false {
            options.append(ColorProfileOption(
                name: displayName(forProfileName: current?.name, path: currentPath) ?? "当前颜色配置",
                path: currentPath
            ))
        }
        options = Array(Dictionary(grouping: options, by: \.path).compactMap { $0.value.first })
        let normalizedCurrentPath = current?.path.map { ($0 as NSString).standardizingPath.lowercased() }
        options.sort {
            let leftIsCurrent = $0.normalizedPath == normalizedCurrentPath
            let rightIsCurrent = $1.normalizedPath == normalizedCurrentPath
            if leftIsCurrent != rightIsCurrent { return leftIsCurrent }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        let selectedIndex = normalizedCurrentPath.flatMap { currentPath in
            options.firstIndex { $0.normalizedPath == currentPath }
        }
        let profilePopup = popUpButton(
            title: "选择颜色配置",
            options: options.map { ($0.name, MenuAction.colorProfile(display, $0), true) },
            selectedTitle: currentName,
            selectedIndex: selectedIndex
        )
        profilePopup.isEnabled = canWriteProfiles && !options.isEmpty
        let actionItems = profilePopup.itemArray.filter { $0.representedObject is ActionBox }
        for (item, option) in zip(actionItems, options) { item.toolTip = option.path }
        section.addArrangedSubview(labeledRow("颜色配置", control: profilePopup))
        if canWriteProfiles {
            section.addArrangedSubview(actionButton("恢复默认颜色配置", action: .resetColorProfile(display), enabled: current != nil))
        } else {
            section.addArrangedSubview(actionButton("颜色配置（系统配置）", action: .openDisplayArrangementSettings, enabled: true))
        }
        if colorProfileOperationInFlight { disableColorControls(in: section) }
    }

    private func colorProfileOptions(for display: DisplayInfo, profiles: [DisplayColorProfile]) -> [ColorProfileOption] {
        let profileOptions = profiles.compactMap { profile -> ColorProfileOption? in
            guard let path = profile.path else {
                return nil
            }
            return ColorProfileOption(
                name: displayName(forProfileName: profile.name, path: path) ?? "未知颜色配置",
                path: path
            )
        }
        let installed = colorProfiles.installedProfiles()
        if installed.isEmpty {
            return profileOptions
        }

        let matched = installed.filter { colorProfileOption($0, matches: display) }
        let preferred = profileOptions + matched
        let preferredPaths = Set(preferred.map(\.normalizedPath))
        return preferred + installed.filter { preferredPaths.contains($0.normalizedPath) == false }
    }

    private func colorProfileOption(_ option: ColorProfileOption, matches display: DisplayInfo) -> Bool {
        let haystack = "\(option.name) \(option.path)".lowercased()
        let needles = [
            display.persistentID,
            display.serialID ?? ""
        ].map { $0.lowercased() }.filter { $0.isEmpty == false }
        return needles.contains { haystack.contains($0) }
    }

    private func colorProfileLookup(for display: DisplayInfo) -> (identifier: String, profiles: [DisplayColorProfile]) {
        var identifiers: [String] = []
        if let contextualID = display.contextualID {
            identifiers.append("\(contextualID)")
        }
        identifiers.append(display.persistentID)

        if let contextualID = display.contextualID,
           let current = colorProfiles.currentProfile(displayID: contextualID) {
            var profiles = colorProfiles.displayProfiles(identifier: "\(contextualID)")
            profiles.removeAll { profile in
                if let left = profile.path, let right = current.path {
                    return (left as NSString).standardizingPath == (right as NSString).standardizingPath
                }
                return profile.name == current.name
            }
            profiles.insert(current, at: 0)
            return ("\(contextualID)", profiles)
        }

        for identifier in identifiers {
            let profiles = colorProfiles.displayProfiles(identifier: identifier)
            if profiles.isEmpty == false {
                return (identifier, profiles)
            }
        }

        return (identifiers.first ?? display.persistentID, [])
    }

    private func colorProfilesCanWrite(for display: DisplayInfo) -> Bool {
        var identifiers: [String] = []
        if let contextualID = display.contextualID {
            identifiers.append("\(contextualID)")
        }
        identifiers.append(display.persistentID)
        return identifiers.contains { colorProfiles.displayProfiles(identifier: $0).isEmpty == false }
    }

    private func displayName(forProfileName name: String?, path: String?) -> String? {
        if let path, let displayProfileName = displayProfileFileName(path: path) {
            return displayProfileName
        }

        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty == false {
            return trimmed
        }

        guard let path, path.isEmpty == false else {
            return nil
        }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private func displayProfileFileName(path: String) -> String? {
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

    private func label(_ text: String, font: NSFont, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    private func horizontalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    private func verticalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func flexibleSpace() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    private func sectionBox() -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.borderType = .lineBorder
        box.cornerRadius = 8
        box.contentViewMargins = NSSize(width: 10, height: 10)
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return box
    }

    private func pin(_ child: NSView, to parent: NSView?) {
        guard let parent else {
            return
        }
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }

    private func labeledRow(_ title: String, control: NSView) -> NSStackView {
        let row = horizontalStack(spacing: 8)
        let titleLabel = label(title, font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        titleLabel.widthAnchor.constraint(equalToConstant: 84).isActive = true
        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(control)
        control.widthAnchor.constraint(equalToConstant: 340).isActive = true
        return row
    }

    private func actionButton(_ title: String, action: MenuAction, enabled: Bool = true) -> ActionButton {
        let button = ActionButton(title: title, target: self, action: #selector(handleControlAction(_:)))
        button.menuAction = action
        button.isEnabled = enabled
        button.bezelStyle = .rounded
        button.controlSize = .small
        return button
    }

    private func checkbox(_ title: String, checked: Bool, action: MenuAction, enabled: Bool = true) -> ActionButton {
        let button = ActionButton(checkboxWithTitle: title, target: self, action: #selector(handleControlAction(_:)))
        button.menuAction = action
        button.state = checked ? .on : .off
        button.isEnabled = enabled
        return button
    }

    private func popUpButton(title: String, options: [(String, MenuAction, Bool)], selectedTitle: String?, selectedIndex: Int? = nil) -> NSPopUpButton {
        let popUp = NSPopUpButton()
        popUp.target = self
        popUp.action = #selector(handlePopUpSelection(_:))
        popUp.controlSize = .small

        if options.isEmpty {
            popUp.addItem(withTitle: "无可用选项")
            popUp.isEnabled = false
            return popUp
        }

        for option in options {
            PopupMenu.addOption(to: popUp, title: option.0, representedObject: ActionBox(option.1), enabled: option.2)
        }

        if let selectedIndex,
           options.indices.contains(selectedIndex) {
            popUp.selectItem(at: selectedIndex)
            popUp.synchronizeTitleAndSelectedItem()
            popUp.title = options[selectedIndex].0
        } else if let selectedTitle,
           let index = options.firstIndex(where: { $0.0 == selectedTitle }) {
            popUp.selectItem(at: index)
            popUp.synchronizeTitleAndSelectedItem()
            popUp.title = options[index].0
        } else {
            let unknown = NSMenuItem(title: selectedTitle ?? "未知 / 可变", action: nil, keyEquivalent: "")
            unknown.isEnabled = false
            popUp.menu?.insertItem(unknown, at: 0)
            popUp.selectItem(at: 0)
        }

        return popUp
    }

    private func refreshDisplays(showErrors: Bool) {
        do {
            let listedDisplays = try displayPlacer.list()
            onlineDisplays = displaysWithCoreGraphicsModes(listedDisplays)
            mergeKnownDisplays(onlineDisplays)
            saveKnownDisplays()
        } catch {
            let fallbackDisplays = displaysWithCoreGraphicsModes([])
            if fallbackDisplays.isEmpty == false {
                onlineDisplays = fallbackDisplays
                mergeKnownDisplays(onlineDisplays)
                saveKnownDisplays()
            } else if showErrors {
                showAlert(title: "刷新失败", message: error.localizedDescription)
            }
        }
    }

    private func displaysWithCoreGraphicsModes(_ listedDisplays: [DisplayInfo]) -> [DisplayInfo] {
        var displays = listedDisplays
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 32)
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displayIDs.count), &displayIDs, &displayCount) == .success else {
            return displays
        }

        let onlineIDs = Array(displayIDs.prefix(Int(displayCount)))
        guard onlineIDs.isEmpty == false else {
            return displays
        }

        if displays.isEmpty {
            displays = onlineIDs.map { displayID in
                let cached = knownDisplays.first { $0.contextualID == displayID }
                let currentMode = CGDisplayCopyDisplayMode(displayID)
                let resolution = currentMode.map { "\($0.width)x\($0.height)" } ?? cached?.resolution
                let hertz = currentMode.flatMap(Self.refreshRate) ?? cached?.hertz
                let scaling = currentMode.map(Self.scalingState) ?? cached?.scaling
                let graphicsColorDepth = currentMode.flatMap(Self.graphicsColorDepth)
                return DisplayInfo(
                    persistentID: Self.persistentDisplayID(displayID) ?? cached?.persistentID ?? "\(displayID)",
                    contextualID: displayID,
                    serialID: cached?.serialID,
                    type: cached?.type ?? "Display \(displayID)",
                    resolution: resolution,
                    hertz: hertz,
                    colorDepth: cached?.colorDepth ?? 8,
                    scaling: scaling,
                    origin: "(\(Int(CGDisplayBounds(displayID).origin.x)),\(Int(CGDisplayBounds(displayID).origin.y)))",
                    rotation: Int(CGDisplayRotation(displayID).rounded()),
                    graphicsColorDepth: graphicsColorDepth ?? cached?.graphicsColorDepth,
                    linkDescription: nil,
                    isBuiltin: CGDisplayIsBuiltin(displayID) != 0 || cached?.isBuiltin == true,
                    enabled: CGDisplayIsActive(displayID) != 0 || CGDisplayMirrorsDisplay(displayID) != kCGNullDirectDisplay,
                    isMain: CGDisplayIsMain(displayID) != 0,
                    online: true,
                    modes: coreGraphicsModes(for: displayID, currentMode: currentMode, colorDepth: cached?.colorDepth ?? 8)
                )
            }
            return displaysWithSavedLinkDescriptions(displays)
        }

        for index in displays.indices {
            guard let displayID = displays[index].contextualID,
                  onlineIDs.contains(displayID) else {
                continue
            }
            let currentMode = CGDisplayCopyDisplayMode(displayID)
            if let currentMode {
                displays[index].graphicsColorDepth = Self.graphicsColorDepth(currentMode)
                if displays[index].modes.isEmpty {
                    displays[index].resolution = "\(currentMode.width)x\(currentMode.height)"
                    displays[index].hertz = Self.refreshRate(currentMode)
                    displays[index].scaling = Self.scalingState(currentMode)
                }
            }
            if displays[index].modes.isEmpty {
                displays[index].modes = coreGraphicsModes(for: displayID, currentMode: currentMode, colorDepth: displays[index].colorDepth ?? 8)
            }
            displays[index].online = true
            displays[index].enabled = CGDisplayIsActive(displayID) != 0 || CGDisplayMirrorsDisplay(displayID) != kCGNullDirectDisplay
            displays[index].isMain = CGDisplayIsMain(displayID) != 0
            displays[index].isBuiltin = CGDisplayIsBuiltin(displayID) != 0 || displays[index].isBuiltin == true
            if displays[index].isBuiltin == true, displays[index].type.isEmpty || displays[index].type.lowercased().contains("external") {
                displays[index].type = "内置显示器"
            }
        }

        let knownContextualIDs = Set(displays.compactMap(\.contextualID))
        for displayID in onlineIDs where knownContextualIDs.contains(displayID) == false {
            let cached = knownDisplays.first { $0.contextualID == displayID }
            let currentMode = CGDisplayCopyDisplayMode(displayID)
            let resolution = currentMode.map { "\($0.width)x\($0.height)" } ?? cached?.resolution
            let hertz = currentMode.flatMap(Self.refreshRate) ?? cached?.hertz
            let scaling = currentMode.map(Self.scalingState) ?? cached?.scaling
            let graphicsColorDepth = currentMode.flatMap(Self.graphicsColorDepth)
            let isBuiltin = CGDisplayIsBuiltin(displayID) != 0 || cached?.isBuiltin == true
            let persistentID = Self.persistentDisplayID(displayID) ?? cached?.persistentID ?? "\(displayID)"
            displays.append(DisplayInfo(
                persistentID: persistentID,
                contextualID: displayID,
                serialID: cached?.serialID,
                type: cached?.type ?? (isBuiltin ? "内置显示器" : "Display \(displayID)"),
                resolution: resolution,
                hertz: hertz,
                colorDepth: cached?.colorDepth ?? graphicsColorDepth ?? 8,
                scaling: scaling,
                origin: "(\(Int(CGDisplayBounds(displayID).origin.x)),\(Int(CGDisplayBounds(displayID).origin.y)))",
                rotation: Int(CGDisplayRotation(displayID).rounded()),
                graphicsColorDepth: graphicsColorDepth ?? cached?.graphicsColorDepth,
                linkDescription: nil,
                isBuiltin: isBuiltin,
                enabled: CGDisplayIsActive(displayID) != 0 || CGDisplayMirrorsDisplay(displayID) != kCGNullDirectDisplay,
                isMain: CGDisplayIsMain(displayID) != 0,
                online: true,
                modes: coreGraphicsModes(for: displayID, currentMode: currentMode, colorDepth: cached?.colorDepth ?? graphicsColorDepth ?? 8)
            ))
        }

        return displaysWithSavedLinkDescriptions(displays)
    }

    private static func persistentDisplayID(_ displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID) else { return nil }
        return CFUUIDCreateString(kCFAllocatorDefault, uuid.takeRetainedValue()) as String?
    }

    private func coreGraphicsModes(for displayID: CGDirectDisplayID, currentMode: CGDisplayMode?, colorDepth: Int) -> [DisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return []
        }

        let currentModeID = currentMode.map { Int($0.ioDisplayModeID) }
        var seen: Set<String> = []
        var displayModes: [DisplayMode] = []

        for mode in modes {
            let hertz = Self.refreshRate(mode)
            let scaling = Self.scalingState(mode)
            let modeID = Int(mode.ioDisplayModeID)
            let key = "\(mode.width)x\(mode.height)-\(hertz ?? 0)-\(colorDepth)-\(scaling)-\(modeID)"
            if seen.contains(key) {
                continue
            }
            seen.insert(key)

            displayModes.append(DisplayMode(
                modeNumber: modeID,
                width: mode.width,
                height: mode.height,
                hertz: hertz,
                colorDepth: colorDepth,
                scaling: scaling,
                isCurrent: currentModeID == modeID,
                coreGraphicsModeID: modeID
            ))
        }

        return displayModes
    }

    private static func refreshRate(_ mode: CGDisplayMode) -> Int? {
        let rate = mode.refreshRate
        guard rate > 0 else {
            return nil
        }
        return Int(rate.rounded())
    }

    private static func scalingState(_ mode: CGDisplayMode) -> String {
        mode.pixelWidth > mode.width || mode.pixelHeight > mode.height ? "on" : "off"
    }

    private func reportedColorDepth(_ display: DisplayInfo) -> Int? {
        if let linkDepth = display.linkDescription?.bitDepth {
            return linkDepth
        }
        if let graphicsDepth = display.graphicsColorDepth {
            return graphicsDepth
        }
        if let colorDepth = display.colorDepth {
            return presentedColorDepth(colorDepth)
        }
        return nil
    }

    private func displayPlacerColorDepth(for requestedColorDepth: Int, display: DisplayInfo) -> Int {
        if requestedColorDepth == 8,
           let rawColorDepth = display.colorDepth,
           presentedColorDepth(rawColorDepth) == 8 {
            return rawColorDepth
        }
        return requestedColorDepth
    }

    private static func graphicsColorDepth(_ mode: CGDisplayMode) -> Int? {
        guard let encoding = mode.pixelEncoding as String? else {
            return nil
        }

        let red = encoding.filter { $0 == "R" }.count
        let green = encoding.filter { $0 == "G" }.count
        let blue = encoding.filter { $0 == "B" }.count
        let components = [red, green, blue].filter { $0 > 0 }
        guard components.count == 3 else {
            return nil
        }

        return components.min()
    }

    private func displaysWithSavedLinkDescriptions(_ displays: [DisplayInfo]) -> [DisplayInfo] {
        let urls = WindowServerPreferences.urls() + [URL(fileURLWithPath: "/Library/Preferences/com.apple.windowserver.displays.plist")]
        let plists = urls.compactMap { url -> Any? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        }
        return displays.map { original in
            var display = original
            display.linkDescription = nil
            let hdrEnabled = display.contextualID.map { hdr.isEnabled(displayID: $0) }
            for plist in plists {
                if !WindowServerPreferences.descriptions(in: plist, display: display, hdrEnabled: hdrEnabled).isEmpty {
                    display.linkDescription = WindowServerPreferences.unambiguousDescription(in: plist, display: display, hdrEnabled: hdrEnabled)
                    break
                }
            }
            return display
        }
    }

    private func rebuildMenu() {
        statusItem.menu = nil
        let activeCount = activeDisplays.count
        statusItem.button?.title = activeCount > 1 ? "DB \(activeCount)" : "DB"
        if popover.isShown {
            rebuildPopover(restoring: currentPopoverScrollOrigin())
        }
        return

        let menu = NSMenu()

        addItem("刷新", action: .refresh, to: menu)
        addProjectionItems(to: menu)
        addArrangementItems(to: menu)
        if FileManager.default.isExecutableFile(atPath: patchedPath.path) {
            addItem("救援唤醒离线屏幕", action: .rescue(nil), to: menu)
        }

        menu.addItem(.separator())

        let merged = mergedDisplays()
        if merged.isEmpty {
            let empty = NSMenuItem(title: "没有读到显示器", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for display in merged {
                let displayItem = NSMenuItem(title: display.title, action: nil, keyEquivalent: "")
                let submenu = NSMenu()

                let detail = NSMenuItem(title: display.detail.isEmpty ? display.persistentID : display.detail, action: nil, keyEquivalent: "")
                detail.isEnabled = false
                submenu.addItem(detail)
                submenu.addItem(.separator())

                let canPowerControl = display.isBuiltin != true
                addItem("开启屏幕", action: .enable(display), to: submenu, enabled: canPowerControl && (display.online == false || display.enabled != true))
                addItem("关闭屏幕", action: .disable(display), to: submenu, enabled: canPowerControl && display.online && enabledDisplayCount > 1)
                addItem("设为主屏幕", action: .makeMain(display), to: submenu, enabled: display.online && display.enabled == true && display.isMain == false)

                if canPowerControl, display.online == false && FileManager.default.isExecutableFile(atPath: patchedPath.path) {
                    addItem("救援开启这个屏幕", action: .rescue(display), to: submenu)
                }

                submenu.addItem(.separator())
                addDisplayModeItems(for: display, to: submenu)

                submenu.addItem(.separator())
                addHDRItems(for: display, to: submenu)

                submenu.addItem(.separator())
                addColorProfileItems(for: display, to: submenu)

                displayItem.submenu = submenu
                menu.addItem(displayItem)
            }
        }

        menu.addItem(.separator())
        addItem("退出", action: .quit, to: menu)

        statusItem.menu = menu
        statusItem.button?.title = onlineDisplays.count > 1 ? "DB \(onlineDisplays.count)" : "DB"
    }

    private func currentPopoverScrollOrigin() -> NSPoint? {
        guard let view = popover.contentViewController?.view,
              let scrollView = firstScrollView(in: view) else {
            return nil
        }
        return scrollView.contentView.bounds.origin
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView {
            return scrollView
        }
        for subview in view.subviews {
            if let scrollView = firstScrollView(in: subview) {
                return scrollView
            }
        }
        return nil
    }

    private func addProjectionItems(to menu: NSMenu) {
        let projectionItem = NSMenuItem(title: "屏幕模式", action: nil, keyEquivalent: "")
        let projectionMenu = NSMenu()
        let hasTwoDisplays = activeDisplays.count >= 2

        addItem("扩展", action: .projection(.extend), to: projectionMenu, enabled: hasTwoDisplays)
        addItem("复制", action: .projection(.duplicate), to: projectionMenu, enabled: hasTwoDisplays)
        projectionMenu.addItem(.separator())
        addItem("仅主屏", action: .projection(.mainOnly), to: projectionMenu, enabled: hasTwoDisplays)
        addItem("仅副屏", action: .projection(.secondaryOnly), to: projectionMenu, enabled: hasTwoDisplays)

        projectionItem.submenu = projectionMenu
        menu.addItem(projectionItem)
    }

    private func addArrangementItems(to menu: NSMenu) {
        let arrangementItem = NSMenuItem(title: "屏幕排列", action: nil, keyEquivalent: "")
        let arrangementMenu = NSMenu()
        let hasTwoDisplays = activeDisplays.count >= 2

        for arrangement in [DisplayArrangement.secondaryLeft, .secondaryRight, .secondaryAbove, .secondaryBelow] {
            addItem(arrangement.title, action: .arrangement(arrangement), to: arrangementMenu, enabled: hasTwoDisplays)
        }
        arrangementMenu.addItem(.separator())
        addItem("屏幕排列（系统配置）", action: .openDisplayArrangementSettings, to: arrangementMenu)

        arrangementItem.submenu = arrangementMenu
        menu.addItem(arrangementItem)
    }

    private func addHDRItems(for display: DisplayInfo, to menu: NSMenu) {
        guard display.online, let contextualID = display.contextualID else {
            let item = NSMenuItem(title: "HDR：屏幕离线", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }

        guard hdr.supports(displayID: contextualID) else {
            let item = NSMenuItem(title: "HDR：不支持", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }

        let enabled = hdr.isEnabled(displayID: contextualID)
        let item = addItem("HDR", action: .hdr(display, !enabled), to: menu)
        item.state = enabled ? .on : .off
        item.toolTip = enabled ? "点击关闭 HDR" : "点击开启 HDR"
    }

    private func addDisplayModeItems(for display: DisplayInfo, to menu: NSMenu) {
        guard display.online else {
            let item = NSMenuItem(title: "分辨率 / 刷新率：屏幕离线", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }

        let modes = display.modes
        guard modes.isEmpty == false else {
            let item = NSMenuItem(title: "分辨率 / 刷新率：没有模式列表", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }

        let menuModes = displayModeMenuModes(modes)
        let current = modes.first { $0.isCurrent }
        let currentTitle = current.map { "当前模式：\($0.resolution)  \($0.title)" } ?? currentDisplayModeTitle(display)
        let currentItem = NSMenuItem(title: currentTitle, action: nil, keyEquivalent: "")
        currentItem.isEnabled = false
        menu.addItem(currentItem)

        let graphicsDepth = display.graphicsColorDepth
            .map { "\($0)-bit" } ?? display.colorDepth.map(colorDepthTitle) ?? "未知"
        let graphicsItem = NSMenuItem(title: "图形位深：\(graphicsDepth)", action: nil, keyEquivalent: "")
        graphicsItem.isEnabled = false
        menu.addItem(graphicsItem)

        let linkDepth = display.linkDescription?.title ?? "未知"
        let linkItem = NSMenuItem(title: "保存的链路配置：\(linkDepth)", action: nil, keyEquivalent: "")
        linkItem.isEnabled = false
        menu.addItem(linkItem)

        addResolutionItems(for: display, modes: menuModes, to: menu)
        addRefreshRateItems(for: display, modes: menuModes, to: menu)
        addHiDPIItem(for: display, to: menu)
    }

    private func currentDisplayModeTitle(_ display: DisplayInfo) -> String {
        var parts: [String] = []
        if let resolution = display.resolution {
            parts.append(resolution)
        }
        if let hertz = display.hertz {
            parts.append("\(hertz)Hz")
        }
        if let graphicsColorDepth = display.graphicsColorDepth {
            parts.append("\(graphicsColorDepth)-bit")
        } else if let colorDepth = display.colorDepth {
            parts.append(colorDepthTitle(colorDepth))
        }
        if display.scaling == "on" {
            parts.append("HiDPI")
        } else if display.scaling != nil {
            parts.append("标准")
        }
        return parts.isEmpty ? "当前模式：未知" : "当前模式：\(parts.joined(separator: "  "))"
    }

    private func addResolutionItems(for display: DisplayInfo, modes: [DisplayMode], to menu: NSMenu) {
        let item = NSMenuItem(title: "分辨率", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let grouped = Dictionary(grouping: modes, by: { $0.resolution })
        let resolutions = grouped.keys.sorted { left, right in
            let lhs = grouped[left]?.first
            let rhs = grouped[right]?.first
            if lhs?.width != rhs?.width {
                return (lhs?.width ?? 0) > (rhs?.width ?? 0)
            }
            return (lhs?.height ?? 0) > (rhs?.height ?? 0)
        }

        for resolution in resolutions {
            let mode = bestMode(for: display, resolution: resolution)
            let resolutionItem = addItem(resolution, action: .displayResolution(display, resolution), to: submenu, enabled: mode != nil)
            resolutionItem.state = display.resolution == resolution ? .on : .off
            if let mode {
                resolutionItem.toolTip = "保留 HiDPI 状态，目标：\(mode.title)"
            }
        }

        item.submenu = submenu
        menu.addItem(item)
    }

    private func addRefreshRateItems(for display: DisplayInfo, modes: [DisplayMode], to menu: NSMenu) {
        let item = NSMenuItem(title: "刷新率", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let sourceModes = modes.filter { $0.resolution == display.resolution && $0.isHiDPI == (display.scaling == "on") }
        let rates = Array(Set(sourceModes.compactMap(\.hertz))).sorted(by: >)

        if rates.isEmpty {
            let empty = NSMenuItem(title: "没有刷新率列表", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        } else {
            for hertz in rates {
                let rateItem = addItem("\(hertz)Hz", action: .displayRefreshRate(display, hertz), to: submenu)
                rateItem.state = display.hertz == hertz ? .on : .off
                if let mode = bestMode(for: display, hertz: hertz) {
                    rateItem.toolTip = "保留当前分辨率/HiDPI，displayplacer mode:\(mode.modeNumber)"
                }
            }
        }

        item.submenu = submenu
        menu.addItem(item)
    }

    private func addHiDPIItem(for display: DisplayInfo, to menu: NSMenu) {
        let hiDPIEnabled = display.scaling == "on"
        let canSetScaling = display.online && bestMode(for: display, hertz: display.hertz, hiDPI: !hiDPIEnabled) != nil
        let item = addItem("HiDPI", action: .displayHiDPI(display, !hiDPIEnabled), to: menu, enabled: canSetScaling)
        item.state = hiDPIEnabled ? .on : .off
        item.toolTip = hiDPIEnabled
            ? "点击切换到标准模式，保留当前分辨率/刷新率"
            : "点击开启 HiDPI，保留当前分辨率/刷新率"
    }

    private func displayModeMenuModes(_ modes: [DisplayMode]) -> [DisplayMode] {
        DisplayModeSelection.menuModes(modes)
    }

    private func bestMode(for display: DisplayInfo, resolution: String? = nil, hertz: Int? = nil, colorDepth: Int? = nil, hiDPI: Bool? = nil) -> DisplayMode? {
        DisplayModeSelection.bestMode(for: display, resolution: resolution, hertz: hertz, colorDepth: colorDepth, hiDPI: hiDPI)
    }

    private func addColorProfileItems(for display: DisplayInfo, to menu: NSMenu) {
        guard display.online else {
            let item = NSMenuItem(title: "颜色配置：屏幕离线", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }

        let lookup = colorProfileLookup(for: display)
        let currentProfiles = lookup.profiles
        let current = currentProfiles.first { $0.isCurrent } ?? currentProfiles.first
        let canWriteProfiles = colorProfilesCanWrite(for: display)
        let currentTitle = current.map { "当前颜色配置：\($0.name)" } ?? "当前颜色配置：未知"
        let currentItem = NSMenuItem(title: currentTitle, action: nil, keyEquivalent: "")
        currentItem.isEnabled = false
        menu.addItem(currentItem)

        if canWriteProfiles {
            addItem("恢复默认颜色配置", action: .resetColorProfile(display), to: menu, enabled: current != nil)
        } else {
            addItem("颜色配置（系统配置）", action: .openDisplayArrangementSettings, to: menu)
        }

        let profileMenuItem = NSMenuItem(title: "选择颜色配置", action: nil, keyEquivalent: "")
        let profileMenu = NSMenu()
        let options = colorProfileOptions(for: display, profiles: currentProfiles)
        profileMenuItem.isEnabled = canWriteProfiles

        if options.isEmpty {
            let empty = NSMenuItem(title: "没有找到 ICC/ICM 文件", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            profileMenu.addItem(empty)
        } else {
            for option in options {
                let item = addItem(option.name, action: .colorProfile(display, option), to: profileMenu)
                if let currentPath = current?.path, currentPath == option.path {
                    item.state = .on
                }
                item.toolTip = option.path
            }
        }

        profileMenuItem.submenu = profileMenu
        menu.addItem(profileMenuItem)
    }

    @discardableResult
    private func addItem(_ title: String, action: MenuAction, to menu: NSMenu, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(handleMenuAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = ActionBox(action)
        item.isEnabled = enabled
        menu.addItem(item)
        return item
    }

    private func performProjectionMode(_ mode: DisplayProjectionMode) {
        guard let pair = displayPair() else {
            showAlert(title: "屏幕模式失败", message: "需要两个在线屏幕。")
            return
        }

        switch mode {
        case .extend:
            performExtendProjection()
        case .duplicate:
            performDuplicateProjection(main: pair.main, secondary: pair.secondary)
        case .mainOnly:
            performSingleDisplayProjection(keep: pair.main, disable: pair.secondary)
        case .secondaryOnly:
            performSingleDisplayProjection(keep: pair.secondary, disable: pair.main)
        }
    }

    private func performArrangement(_ arrangement: DisplayArrangement) {
        guard let pair = displayPair() else {
            showAlert(title: "屏幕排列失败", message: "需要两个在线屏幕。")
            return
        }

        let secondaryOrigin: String
        switch arrangement {
        case .secondaryLeft:
            secondaryOrigin = "(-\(pair.secondary.width ?? 0),146)"
        case .secondaryRight:
            secondaryOrigin = "(\(pair.main.width ?? 1920),0)"
        case .secondaryAbove:
            let x = ((pair.main.width ?? 1920) - (pair.secondary.width ?? 2048)) / 2
            secondaryOrigin = "(\(x),-\(pair.secondary.height ?? 858))"
        case .secondaryBelow:
            let x = ((pair.main.width ?? 1920) - (pair.secondary.width ?? 2048)) / 2
            secondaryOrigin = "(\(x),\(pair.main.height ?? 1080))"
        }

        runDisplayConfiguration(
            title: "屏幕排列",
            arguments: [
                displayConfigArgument(for: pair.main, origin: "(0,0)", forceMain: true),
                displayConfigArgument(for: pair.secondary, origin: secondaryOrigin)
            ]
        )
    }

    private func openDisplayArrangementSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func performExtendProjection() {
        restoreKnownLayoutAfterEnable()
        Thread.sleep(forTimeInterval: 0.5)
        refreshDisplays(showErrors: false)
        rebuildMenu()
    }

    private func performDuplicateProjection(main: DisplayInfo, secondary: DisplayInfo) {
        let resolution = main.resolution ?? "1920x1080"
        let scaling = main.scaling ?? "on"
        let degree = main.rotation ?? 0
        let mirrorArgument = "id:\(main.persistentID)+\(secondary.persistentID) res:\(resolution) scaling:\(scaling) origin:(0,0) degree:\(degree)"

        runDisplayConfiguration(title: "复制屏幕", arguments: [mirrorArgument])
    }

    private func performSingleDisplayProjection(keep: DisplayInfo, disable: DisplayInfo) {
        runDisplayConfiguration(
            title: "屏幕模式",
            arguments: [
                displayConfigArgument(for: keep, origin: "(0,0)", forceMain: true),
                "id:\(disable.persistentID) enabled:false"
            ]
        )
    }

    private func runDisplayConfiguration(title: String, arguments: [String], afterRefresh: (() -> Void)? = nil) {
        do {
            let result = try Shell.run(displayplacerPath, arguments, timeout: 30)
            Thread.sleep(forTimeInterval: 0.7)
            refreshDisplays(showErrors: false)
            afterRefresh?()
            if result.status != 0 {
                showAlert(title: "\(title)可能未完全生效", message: result.combinedOutput.isEmpty ? "displayplacer 返回非零状态。" : result.combinedOutput)
            }
            rebuildMenu()
        } catch {
            showAlert(title: "\(title)失败", message: error.localizedDescription)
        }
    }

    private func displayConfigArgument(
        for display: DisplayInfo,
        origin: String,
        forceMain: Bool = false,
        resolutionOverride: String? = nil,
        hertzOverride: Int? = nil,
        colorDepthOverride: Int? = nil,
        scalingOverride: String? = nil
    ) -> String {
        let resolution = resolutionOverride ?? display.resolution ?? "\(display.width ?? 1920)x\(display.height ?? 1080)"
        let hertz = hertzOverride ?? display.hertz ?? 60
        let colorDepth = colorDepthOverride ?? display.colorDepth ?? 8
        let scaling = scalingOverride ?? display.scaling ?? "on"
        let degree = display.rotation ?? 0
        return "id:\(display.persistentID) res:\(resolution) hz:\(hertz) color_depth:\(colorDepth) enabled:true scaling:\(scaling) origin:\(origin) degree:\(degree)"
    }

    private func parseOrigin(_ origin: String?) -> (x: Int, y: Int)? {
        guard let origin else {
            return nil
        }

        let trimmed = origin
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        let parts = trimmed.split(separator: ",")
        guard parts.count == 2,
              let x = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let y = Int(parts[1].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return (x, y)
    }

    private func defaultPresetSummary(_ preset: DisplayPreset) -> String {
        let date = DateFormatter.localizedString(from: preset.savedAt, dateStyle: .short, timeStyle: .short)
        let enabled = preset.displays.filter(\.enabled).count
        return "默认配置：\(preset.displays.count) 块屏幕（开启 \(enabled)） · \(date)"
    }

    // Called on the main queue so snapshots and the visible display list cannot race.
    private func readPresetStates() throws -> [PresetDisplayState] {
        let listed = try? displayPlacer.list()
        let fresh = displaysWithCoreGraphicsModes(listed ?? [])
        guard !fresh.isEmpty else { throw presetError("未能读取当前屏幕，原默认配置保持不变。") }
        onlineDisplays = fresh
        mergeKnownDisplays(fresh)
        saveKnownDisplays()
        return try mergedDisplays().map { original in
            var display = original
            var mirror: String?
            var hdrEnabled: Bool?
            var value: Float?
            var profile: SavedColorProfile?
            if display.online, let id = display.contextualID {
                guard CGDisplayIsOnline(id) != 0 else {
                    display.online = false
                    display.enabled = false
                    return PresetDisplayState(display: display, saved: SavedDisplayConfiguration(display: display))
                }
                if let identifier = Self.persistentDisplayID(id), UUID(uuidString: display.persistentID) != nil,
                   identifier.caseInsensitiveCompare(display.persistentID) != .orderedSame {
                    throw presetError("屏幕连接在读取过程中发生变化，请重试。")
                }
                let source = CGDisplayMirrorsDisplay(id)
                display.enabled = CGDisplayIsActive(id) != 0 || source != kCGNullDirectDisplay
                display.isMain = CGDisplayIsMain(id) != 0
                display.origin = "(\(Int(CGDisplayBounds(id).origin.x)),\(Int(CGDisplayBounds(id).origin.y)))"
                display.rotation = Int(CGDisplayRotation(id).rounded())
                if source != kCGNullDirectDisplay { mirror = Self.persistentDisplayID(source) }
                if display.enabled == true {
                    hdrEnabled = hdr.confirmedEnabledState(displayID: id)
                    value = brightness.snapshotBrightness(displayID: id)
                    profile = SavedColorProfile.capture(displayID: id)
                }
            }
            let saved = SavedDisplayConfiguration(display: display, mirrorSourceID: mirror,
                hdrEnabled: hdrEnabled, brightness: value, colorProfile: profile)
            return PresetDisplayState(display: display, saved: saved)
        }
    }

    private func presetEnvironment() -> NativeDisplayPresetEnvironment {
        NativeDisplayPresetEnvironment(displayPlacer: displayPlacer, rescuePath: patchedPath.path, colorProfiles: colorProfiles) { [unowned self] in
            if Thread.isMainThread { return try self.readPresetStates() }
            return try DispatchQueue.main.sync { try self.readPresetStates() }
        }
    }

    private func runPresetOperation(_ title: String, operation: @escaping () throws -> (String, [String])) {
        guard !colorProfileOperationInFlight else {
            showAlert(title: "请等待颜色配置完成", message: "颜色配置切换完成后即可保存或恢复默认配置。")
            return
        }
        presetOperationInFlight = true
        presetStatus = title
        rebuildMenu()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try operation() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.presetOperationInFlight = false
                self.defaultPreset = (try? self.presetStore.load()) ?? nil
                self.refreshDisplays(showErrors: false)
                switch result {
                case .success(let (message, issues)):
                    self.presetStatus = message
                    self.rebuildMenu()
                    if !issues.isEmpty { self.showAlert(title: message, message: issues.joined(separator: "\n")) }
                case .failure(let error):
                    self.presetStatus = "\(title.replacingOccurrences(of: "正在", with: ""))失败"
                    self.rebuildMenu()
                    self.showAlert(title: self.presetStatus, message: error.localizedDescription)
                }
            }
        }
    }

    private func saveDefaultConfiguration() {
        let environment = presetEnvironment()
        runPresetOperation("正在保存默认配置") { [self] in
            let states = try environment.readDisplays()
            var notes: [String] = []
            for state in states where state.saved.enabled {
                if state.saved.colorProfile == nil { notes.append("\(state.saved.name)：颜色配置无法读取，本次未记录。") }
                if let profile = state.saved.colorProfile, profile.data == nil {
                    notes.append("\(state.saved.name)：ICC 仅记录了文件路径，未能备份数据。")
                }
                if state.saved.linkDescription == nil { notes.append("\(state.saved.name)：链路位深/编码配置无法读取，本次未记录。") }
                if let id = state.display.contextualID, self.hdr.supports(displayID: id), state.saved.hdrEnabled == nil {
                    notes.append("\(state.saved.name)：HDR 接口读数不一致，本次未记录。")
                }
            }
            let preset = DisplayPreset(displays: states.map(\.saved), captureNotes: notes)
            try self.presetStore.save(preset)
            return (notes.isEmpty ? "默认配置已保存（\(states.count) 块屏幕）" : "默认配置已保存，部分参数不可读取", notes)
        }
    }

    private func restoreDefaultConfiguration() {
        let environment = presetEnvironment()
        runPresetOperation("正在恢复默认配置") { [self] in
            guard let preset = try self.presetStore.load() else { throw presetError("请先保存当前配置为默认。") }
            let report = try DisplayPresetRestorer(environment: environment).restore(preset) { [weak self] message in
                DispatchQueue.main.async {
                    self?.presetStatus = message
                    self?.presetStatusField?.stringValue = message
                }
            }
            return (report.isComplete ? "默认配置已恢复" : "默认配置部分恢复，请检查未完成项", report.issues)
        }
    }

    private func performLaunchAtLogin(_ enabled: Bool) {
        do {
            try launchAtLogin.setEnabled(enabled)
            rebuildPopover(restoring: currentPopoverScrollOrigin())
        } catch {
            showAlert(title: "开机启动设置失败", message: error.localizedDescription)
            rebuildPopover(restoring: currentPopoverScrollOrigin())
        }
    }

    private func performDisplayEnable(_ enabled: Bool, display: DisplayInfo) {
        if display.isBuiltin == true {
            showAlert(title: enabled ? "开启屏幕失败" : "关闭屏幕失败", message: "内置显示器不提供屏幕开关控制。")
            return
        }

        if !enabled, enabledDisplayCount <= 1 {
            showAlert(title: "关闭屏幕失败", message: "需要保留至少一块开启的屏幕。")
            return
        }
        var outputs: [String] = []

        do {
            if enabled, display.online == false, let contextualID = display.contextualID, FileManager.default.isExecutableFile(atPath: patchedPath.path) {
                let rescueResult = try Shell.run(patchedPath.path, ["id:\(contextualID) enabled:true quiet:true"], timeout: 15)
                if rescueResult.combinedOutput.isEmpty == false {
                    outputs.append(rescueResult.combinedOutput)
                }
                Thread.sleep(forTimeInterval: 0.7)
            }

            let result = try displayPlacer.setEnabled(enabled, display: display)
            if result.combinedOutput.isEmpty == false {
                outputs.append(result.combinedOutput)
            }

            Thread.sleep(forTimeInterval: 0.7)
            refreshDisplays(showErrors: false)

            if displayEnableStateMatches(display, enabled: enabled) {
                if enabled {
                    restoreKnownLayoutAfterEnable()
                    Thread.sleep(forTimeInterval: 0.5)
                    refreshDisplays(showErrors: false)
                }
                rebuildMenu()
                return
            }

            let message = outputs
                .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
                .joined(separator: "\n")
            showAlert(
                title: enabled ? "开启屏幕失败" : "关闭屏幕失败",
                message: message.isEmpty ? "命令执行后没有读到目标屏幕状态变化。" : message
            )
        } catch {
            showAlert(title: enabled ? "开启屏幕失败" : "关闭屏幕失败", message: error.localizedDescription)
        }
    }



    private func performMakeMain(_ display: DisplayInfo) {
        let displays = activeDisplays
        guard displays.contains(where: { $0.persistentID == display.persistentID }) else {
            showAlert(title: "设置主屏幕失败", message: "目标屏幕当前不在线。")
            return
        }

        guard let targetOrigin = parseOrigin(display.origin) else {
            showAlert(title: "设置主屏幕失败", message: "没有读到目标屏幕当前位置。")
            return
        }

        let arguments = displays.map { current -> String in
            let currentOrigin = parseOrigin(current.origin) ?? (x: 0, y: 0)
            let translatedOrigin = "(\(currentOrigin.x - targetOrigin.x),\(currentOrigin.y - targetOrigin.y))"
            return displayConfigArgument(for: current, origin: translatedOrigin, forceMain: current.persistentID == display.persistentID)
        }

        runDisplayConfiguration(title: "设置主屏幕", arguments: arguments)
    }

    private func performDisplayResolution(_ resolution: String, display: DisplayInfo) {
        guard let mode = bestMode(for: display, resolution: resolution) else {
            showAlert(title: "分辨率设置失败", message: "没有找到 \(resolution) 对应的可用模式。")
            return
        }

        performDisplayMode(mode, display: display)
    }

    private func performDisplayRefreshRate(_ hertz: Int, display: DisplayInfo) {
        guard let mode = bestMode(for: display, hertz: hertz) else {
            showAlert(title: "刷新率设置失败", message: "当前分辨率下没有找到 \(hertz)Hz 对应的可用模式。")
            return
        }

        performDisplayMode(mode, display: display)
    }

    private func performDisplayColorDepth(_ colorDepth: Int, display: DisplayInfo) {
        guard display.online, display.enabled == true else {
            showAlert(title: "颜色位数设置失败", message: "目标屏幕当前不在线。")
            return
        }

        do {
            try connectionMode.setBitDepth(colorDepth, display: display)
        } catch {
            showAlert(title: "颜色位数设置失败", message: error.localizedDescription)
            return
        }

        let displays = activeDisplays.isEmpty ? [display] : activeDisplays
        let arguments = displays.map { current -> String in
            if current.persistentID == display.persistentID {
                return displayConfigArgument(
                    for: current,
                    origin: current.origin ?? "(0,0)",
                    forceMain: current.isMain,
                    resolutionOverride: current.resolution,
                    hertzOverride: current.hertz,
                    colorDepthOverride: current.colorDepth,
                    scalingOverride: current.scaling
                )
            }
            return displayConfigArgument(for: current, origin: current.origin ?? "(0,0)", forceMain: current.isMain)
        }

        runDisplayConfiguration(title: "颜色位数", arguments: arguments) { [weak self] in
            guard let self else {
                return
            }
            let updated = self.onlineDisplays.first { $0.persistentID == display.persistentID }
            let savedDepth = updated?.linkDescription?.bitDepth
            if savedDepth != colorDepth {
                self.showAlert(
                    title: "\(colorDepthTitle(colorDepth)) 请求未保存",
                    message: "刷新后没有读到一致的目标位深配置。实际输出位深由 macOS 和显示器协商，保存配置不能证明链路已经采用该位深。"
                )
            }
        }
    }

    private func performDisplayHiDPI(_ enabled: Bool, display: DisplayInfo) {
        guard display.online, display.enabled == true else {
            showAlert(title: "HiDPI 设置失败", message: "目标屏幕当前不在线。")
            return
        }
        guard let mode = bestMode(for: display, hertz: display.hertz, hiDPI: enabled) else {
            showAlert(title: "HiDPI 设置失败", message: "当前分辨率和刷新率没有对应的目标缩放模式。请先选择兼容的分辨率或刷新率。")
            rebuildMenu()
            return
        }
        performDisplayMode(mode, display: display)
    }

    private func performDisplayBrightness(_ value: Float, display: DisplayInfo) {
        guard display.online, display.enabled == true, let displayID = display.contextualID else {
            showAlert(title: "亮度设置失败", message: "目标屏幕当前不在线。")
            return
        }

        do {
            try brightness.setBrightness(value, displayID: displayID)
        } catch {
            showAlert(title: "亮度设置失败", message: error.localizedDescription)
            rebuildPopover(restoring: currentPopoverScrollOrigin())
        }
    }

    private func performDisplayMode(_ mode: DisplayMode, display: DisplayInfo) {
        guard display.online, display.enabled == true else {
            showAlert(title: "显示模式设置失败", message: "目标屏幕当前不在线。")
            return
        }
        do {
            if let coreGraphicsModeID = mode.coreGraphicsModeID {
                guard let contextualID = display.contextualID,
                      let cgMode = coreGraphicsMode(displayID: contextualID, modeID: coreGraphicsModeID) else {
                    throw NSError(domain: "DisplayBar.Mode", code: 1, userInfo: [NSLocalizedDescriptionKey: "目标模式已不可用，请刷新屏幕列表。"])
                }
                let error = CGDisplaySetDisplayMode(contextualID, cgMode, nil)
                guard error == .success else {
                    throw NSError(domain: "DisplayBar.Mode", code: Int(error.rawValue), userInfo: [NSLocalizedDescriptionKey: "CoreGraphics 返回错误：\(error.rawValue)"])
                }
            } else {
                let result = try displayPlacer.setMode(mode, for: display, preserving: activeDisplays.isEmpty ? [display] : activeDisplays)
                guard result.status == 0 else {
                    throw NSError(domain: "DisplayBar.Mode", code: Int(result.status), userInfo: [NSLocalizedDescriptionKey: result.combinedOutput])
                }
            }
            let deadline = Date().addingTimeInterval(2)
            repeat {
                Thread.sleep(forTimeInterval: 0.15)
                refreshDisplays(showErrors: false)
                if displayModeStateMatches(display, mode: mode) {
                    rebuildMenu()
                    return
                }
            } while Date() < deadline
            showAlert(title: "显示模式未生效", message: "请求 \(mode.resolution)  \(mode.title)，但系统没有采用该模式。macOS 可能回退到了其他可用模式。")
        } catch {
            showAlert(title: "显示模式设置失败", message: error.localizedDescription)
            refreshDisplays(showErrors: false)
        }
        rebuildMenu()
    }

    private func coreGraphicsMode(displayID: CGDirectDisplayID, modeID: Int) -> CGDisplayMode? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return nil
        }

        return modes.first { Int($0.ioDisplayModeID) == modeID }
    }

    private func performHDR(_ enabled: Bool, display: DisplayInfo) {
        guard display.online, display.enabled == true, let contextualID = display.contextualID else {
            showAlert(title: "HDR 操作失败", message: "目标屏幕当前不在线。")
            return
        }
        do {
            try hdr.setEnabled(enabled, displayID: contextualID)
        } catch {
            showAlert(title: enabled ? "开启 HDR 失败" : "关闭 HDR 失败", message: error.localizedDescription)
        }
        refreshDisplays(showErrors: false)
        rebuildMenu()
    }

    private func performColorProfile(_ option: ColorProfileOption, display: DisplayInfo) {
        let lookup = colorProfileLookup(for: display)
        let current = lookup.profiles.first { $0.isCurrent } ?? lookup.profiles.first
        let profileID = current?.profileID ?? "1"

        runColorProfileOperation { [self] in
            try self.colorProfiles.setProfile(option, displayIdentifier: lookup.identifier, profileID: profileID)
        }
    }

    private func resetColorProfile(_ display: DisplayInfo) {
        let lookup = colorProfileLookup(for: display)
        let current = lookup.profiles.first { $0.isCurrent } ?? lookup.profiles.first
        let profileID = current?.profileID ?? "1"

        runColorProfileOperation { [self] in
            try self.colorProfiles.resetProfile(displayIdentifier: lookup.identifier, profileID: profileID)
        }
    }

    private func disableColorControls(in view: NSView) {
        (view as? NSControl)?.isEnabled = false
        for child in view.subviews { disableColorControls(in: child) }
    }

    private func refreshColorSections() {
        guard popover.isShown else { rebuildMenu(); return }
        for (identifier, section) in colorSections {
            for view in section.arrangedSubviews {
                section.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            if let display = onlineDisplays.first(where: { $0.persistentID == identifier }) {
                addColorControls(for: display, to: section)
            }
        }
    }

    private func runColorProfileOperation(_ operation: @escaping () throws -> Void) {
        guard colorProfileOperationInFlight == false else {
            return
        }

        colorProfileOperationInFlight = true
        for section in colorSections.values { disableColorControls(in: section) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try operation()
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        return
                    }
                    self.colorProfileOperationInFlight = false
                    self.refreshDisplays(showErrors: false)
                    self.refreshColorSections()
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        return
                    }
                    self.colorProfileOperationInFlight = false
                    self.refreshDisplays(showErrors: false)
                    self.refreshColorSections()
                    self.showAlert(title: "颜色配置失败", message: error.localizedDescription)
                }
            }
        }
    }

    private func performRescue(_ display: DisplayInfo?) {
        if let display, let contextualID = display.contextualID {
            do {
                _ = try Shell.run(patchedPath.path, ["id:\(contextualID) enabled:true quiet:true"], timeout: 15)
                Thread.sleep(forTimeInterval: 0.7)
                performDisplayEnable(true, display: display)
            } catch {
                showAlert(title: "救援开启失败", message: error.localizedDescription)
            }
            return
        }

        runProjectScript("scripts/wake-displays-patched.sh", title: "救援唤醒")
    }

    private func runProjectScript(_ relativePath: String, title: String) {
        let script = projectRoot.appendingPathComponent(relativePath).path
        do {
            let result = try Shell.run(script, [], timeout: 60)
            if result.status != 0 {
                showAlert(title: "\(title)失败", message: result.combinedOutput)
            }
            refreshDisplays(showErrors: false)
        } catch {
            showAlert(title: "\(title)失败", message: error.localizedDescription)
        }
    }

    private func restoreKnownLayoutAfterEnable() {
        let restoreScript = projectRoot.appendingPathComponent("scripts/restore-dual.sh").path
        if FileManager.default.isExecutableFile(atPath: restoreScript),
           let result = try? Shell.run(restoreScript, [], timeout: 20),
           result.status == 0 {
            return
        }

        // The fallback only changes the layout, using the current modes and display IDs.
        guard let displays = try? displayPlacer.list() else { return }
        let enabled = displays.filter { $0.enabled == true }
        guard let main = enabled.first(where: { $0.isMain }),
              let secondary = enabled.first(where: { $0.persistentID != main.persistentID }),
              let width = main.width else { return }
        var arguments: [String] = []
        for display in [main, secondary] {
            guard let mode = display.modes.first(where: \.isCurrent),
                  let rotation = display.rotation else { return }
            let origin = display.isMain ? "(0,0)" : "(\(width),0)"
            arguments.append("id:\(display.persistentID) mode:\(mode.modeNumber) origin:\(origin) degree:\(rotation)")
        }
        _ = try? Shell.run(displayplacerPath, arguments, timeout: 20)
    }

    private var enabledDisplayCount: Int {
        onlineDisplays.filter { $0.enabled == true }.count
    }

    private var activeDisplays: [DisplayInfo] {
        onlineDisplays.filter { $0.online && $0.enabled == true }
    }

    private func displayPair() -> (main: DisplayInfo, secondary: DisplayInfo)? {
        let displays = activeDisplays
        guard displays.count >= 2 else {
            return nil
        }

        let main = displays.first { $0.isMain } ?? displays[0]
        let secondary = displays.first { $0.persistentID != main.persistentID } ?? displays[1]
        return (main, secondary)
    }

    private func displayEnableStateMatches(_ display: DisplayInfo, enabled: Bool) -> Bool {
        let match = onlineDisplays.first {
            $0.persistentID == display.persistentID ||
                (display.contextualID != nil && $0.contextualID == display.contextualID) ||
                (display.serialID != nil && $0.serialID == display.serialID)
        }

        if enabled {
            return match?.enabled == true
        }

        return match == nil || match?.enabled == false
    }

    private func displayModeStateMatches(_ display: DisplayInfo, mode: DisplayMode) -> Bool {
        guard let match = onlineDisplays.first(where: {
            $0.persistentID == display.persistentID ||
                (display.contextualID != nil && $0.contextualID == display.contextualID) ||
                (display.serialID != nil && $0.serialID == display.serialID)
        }) else {
            return false
        }

        return DisplayModeSelection.matches(mode, display: match)
    }

    private var patchedPath: URL {
        Self.bundledResource("displayplacer-patched") ??
            Self.bundledResource("displayplacer") ??
            projectRoot.appendingPathComponent("bin/displayplacer-patched")
    }

    private static func firstExecutablePath(_ candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func mergedDisplays() -> [DisplayInfo] {
        var byID: [String: DisplayInfo] = [:]
        for display in knownDisplays {
            var offline = display
            offline.online = false
            byID[display.persistentID] = offline
        }
        for display in onlineDisplays {
            byID[display.persistentID] = display
        }
        return byID.values.sorted { left, right in
            if left.isMain != right.isMain {
                return left.isMain
            }
            return left.title < right.title
        }
    }

    private func visibleDisplays() -> [DisplayInfo] {
        let active = activeDisplays
        let displays = active.isEmpty ? onlineDisplays.filter(\.online) : active
        return displays.sorted { left, right in
            if left.isMain != right.isMain {
                return left.isMain
            }
            return left.title < right.title
        }
    }

    private func mergeKnownDisplays(_ displays: [DisplayInfo]) {
        var byID = Dictionary(uniqueKeysWithValues: knownDisplays.map { ($0.persistentID, $0) })
        for display in displays {
            byID[display.persistentID] = display
        }
        knownDisplays = byID.values.sorted { $0.title < $1.title }
    }

    private func loadKnownDisplays() {
        guard let data = UserDefaults.standard.data(forKey: knownDisplaysKey),
              let decoded = try? JSONDecoder().decode([DisplayInfo].self, from: data) else {
            knownDisplays = []
            return
        }
        knownDisplays = decoded
    }

    private func saveKnownDisplays() {
        if let data = try? JSONEncoder().encode(knownDisplays) {
            UserDefaults.standard.set(data, forKey: knownDisplaysKey)
            UserDefaults.standard.synchronize()
        }
    }

    private func showAlert(title: String, message: String) {
        presentAlert(
            title: title,
            message: message.isEmpty ? "没有更多输出。" : message,
            primaryButton: "好"
        )
    }

    private func presentAlert(
        title: String,
        message: String,
        primaryButton: String,
        secondaryButton: String? = nil,
        completion: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        guard alertPresentationInFlight == false else {
            return
        }
        alertPresentationInFlight = true

        if popover.isShown {
            popover.performClose(nil)
        }
        stopPopoverEventMonitors()

        // Present after the menu button's mouse event has fully unwound. Entering a
        // modal loop from inside AppKit's gesture callback can leave the alert unable
        // to receive its closing click.
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }

            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: primaryButton)
            if let secondaryButton {
                alert.addButton(withTitle: secondaryButton)
            }
            alert.window.level = .floating

            let response = alert.runModal()
            self.alertPresentationInFlight = false
            completion?(response)
        }
    }

    private static func findProjectRoot() -> URL {
        if let explicit = ProcessInfo.processInfo.environment["DISPLAY_CONTROL_TOOL_HOME"], explicit.isEmpty == false {
            return URL(fileURLWithPath: explicit)
        }

        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            return bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
        }

        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    }

    private static func bundledResource(_ name: String) -> URL? {
        guard let resourceURL = Bundle.main.resourceURL else {
            return nil
        }
        let url = resourceURL.appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
