// SPDX-License-Identifier: BSD-2-Clause-Patent
//
// 控制胶囊 (Control Capsule) — sheng（小米平板 6S Pro）macOS 小按钮条
// fix2：宽度 769→384（至少小一倍），六个按钮改 3 列×2 行保证字可读；
// 拖动只认空白/提示区、按钮区不拖，拖动夹在屏内并记住位置，可一键
// 回到默认位置；诊断内置在本程序里（有 sheng-doctor.sh 就跑它、没有
// 就用内置只读采集），跑完给本机规则判断的优化结论并导出报告到桌面。
//
// 设计来源与借鉴（见 README.md 的来源声明）：
//   GuangYiDing/OPPO-Pad-Mini-macOS-Release（BSD-2-Clause-Patent）
//   OPDTouchControl 的“底部悬浮胶囊大按钮条”交互思路：常用动作做成
//   一排大按钮贴在屏幕底部，手指点得到、不用找菜单。OPPO 的键盘/旋屏/
//   锁屏实现与 SM8845P 驱动强耦合，不能移植；本文件只借鉴交互形态
//   重新实现，动作全部走 sheng 已有工具和 macOS 公开命令
//   （pmset / CGSession / 系统设置），不依赖任何私有驱动接口。
//
// 防御性设计（与 tools/virtual-keyboard 同一套路子）：
//   1. 非激活 NSPanel（canBecomeKey=false）：永不抢焦点，点按钮不会把
//      你正在打字的窗口挤掉；不装任何事件拦截，崩了不影响系统输入。
//   2. 每个按钮只做一件事；找不到对应工具时在胶囊上方用大字体说明
//      “没找到什么、该放到哪里”，绝不静默失败、绝不乱执行别的程序。
//   3. 锁屏要点两次确认（第一次只提示），防误触；切安卓只打开
//      「切到安卓」工具，由它自己的二次确认决定是否重启，本程序
//      永远不直接重启/关机。
//   4. 收起后屏幕左下角有大按钮、菜单栏有「胶囊」入口，随时能找回
//      （虚拟键盘的小按钮在右下角，两者永不重叠）。
//   5. 单实例；窗口位置每次显示都夹回屏幕内，拖到哪记住哪，
//      「回位」按钮/菜单可恢复默认位置（底部居中）。
//   7. 拖动修复：命中测试只让按钮吃自己的点击，其余空白/提示区
//      全部归拖动底板；按钮 mouseDown 不再用事件循环吞掉拖动/抬手
//      事件，拖动中实时夹屏、松手存位置。
//   8. swap 桌面可见：胶囊上常显 swap 状态条（未启用/已启用/用量），
//      点一下未启用就开启、已启用就诊断；菜单也有开启/诊断入口。
//   9. 诊断内置：结论按卡顿/swap/PD 充电/刷新率/远程五项逐项判断，
//      大字体摘要单独成窗，完整报告一键导出桌面并显示路径。
//   6. 与虚拟键盘互通显隐（DistributedNotificationCenter，通知名见下
//      常量）：键盘显示时胶囊自动收起为左下角小按钮，键盘收起后
//      恢复展开（若是被自动收起的；手动收起的不自作主张展开）。
//      「⌨ 键盘开关」只发 toggle 通知切换键盘显隐，不再杀键盘进程；
//      键盘没在跑时才启动它，且不抢前台（activates=false）。
//
// 工具查找顺序：~/sheng-tools/ → ~/Applications/ → /Applications/ →
// 本程序所在文件夹（工具并排放在一起时也能找到）。

import AppKit
import Foundation

private let kBundleID = "local.sheng.control-capsule"
private let kVirtualKeyboardBundleID = "org.unixnu.sheng-virtual-keyboard"

// 与虚拟键盘互通的分布式通知（与 tools/virtual-keyboard 同一套名字）：
// keyboard.shown/hidden=键盘状态（本程序监听），keyboard.toggle/show/
// hide/query=给键盘的命令（本程序发出）；capsule.* 同理反向。
// 双方都是 accessory 程序、几乎从不成为 active，NSApplication 会自动
// 挂起分布式通知投递，所以监听用 .deliverImmediately、发送也带
// deliverImmediately: true，否则通知会被攒着不送。
private let kKeyboardShownNotification =
    Notification.Name("org.unixnu.sheng.keyboard.shown")
private let kKeyboardHiddenNotification =
    Notification.Name("org.unixnu.sheng.keyboard.hidden")
private let kKeyboardToggleNotification =
    Notification.Name("org.unixnu.sheng.keyboard.toggle")
private let kKeyboardQueryNotification =
    Notification.Name("org.unixnu.sheng.keyboard.query")
private let kCapsuleShownNotification =
    Notification.Name("org.unixnu.sheng.capsule.shown")
private let kCapsuleHiddenNotification =
    Notification.Name("org.unixnu.sheng.capsule.hidden")
private let kCapsuleShowNotification =
    Notification.Name("org.unixnu.sheng.capsule.show")
private let kCapsuleQueryNotification =
    Notification.Name("org.unixnu.sheng.capsule.query")

private func postDistributed(_ name: Notification.Name) {
    DistributedNotificationCenter.default().postNotificationName(
        name, object: kBundleID, userInfo: nil, deliverImmediately: true)
}

// MARK: - 永不抢焦点的悬浮面板（借鉴 OPPO OPDNonActivatingPanel 的思路重写）

final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

func makePanel(size: NSSize) -> NonActivatingPanel {
    let panel = NonActivatingPanel(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    return panel
}

// MARK: - 大按钮（按下立刻触发，触控跟手）

final class CapsuleButton: NSButton {
    var onPress: (() -> Void)?

    func style(background: NSColor, foreground: NSColor, fontSize: CGFloat) {
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        layer?.cornerRadius = 16
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 0, alpha: 0.25).cgColor
        let buttonFont = NSFont.boldSystemFont(ofSize: fontSize)
        font = buttonFont
        contentTintColor = foreground
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: buttonFont,
            .foregroundColor: foreground,
            .paragraphStyle: paragraph,
        ])
        setButtonType(.momentaryPushIn)
    }

    // 按下立刻触发（触控跟手），但绝不用 nextEvent 循环吞事件：
    // 旧写法会把后续 leftMouseDragged/leftMouseUp 全部 dequeue 掉，
    // 拖动和抬手都到不了底板，看起来像“拖不动/卡住”。现在只做
    // 高亮+触发，拖动事件正常分发：按钮区拖动不移动窗口（见
    // mouseDragged），空白区拖动由 DragView 处理。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        isHighlighted = true
        onPress?()
    }

    override func mouseDragged(with event: NSEvent) {
        // 按钮区不拖窗口，也不把事件转发给底板，防按住按钮滑动误拖。
    }

    override func mouseUp(with event: NSEvent) {
        isHighlighted = false
    }
}

// MARK: - 可拖拽底板（拖空白处移动胶囊，按钮不会被拖动误触）

final class DragView: NSView {
    private var dragOffset: NSPoint = .zero
    private var dragging = false
    /// 松手后回调（控制器存位置记忆）。
    var onDragEnded: ((NSPoint) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 命中测试是拖动修复的核心：只有按钮子视图吃自己的点击，
    /// 其余一切（毛玻璃底板、提示文字、空白）都归本底板拖动。
    /// 旧写法里底板是根视图、毛玻璃盖在上面，mouseDown 落在
    /// NSVisualEffectView 上到不了 DragView，所以拖不动。
    override func hitTest(_ point: NSPoint) -> NSView? {
        // point 是父视图坐标；本底板是根视图，先转到自身坐标。
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for sub in subviews.reversed() {
            if sub is CapsuleButton, sub.frame.contains(local), !sub.isHidden {
                return sub
            }
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let mouse = NSEvent.mouseLocation
        dragOffset = NSPoint(x: mouse.x - window.frame.origin.x,
                             y: mouse.y - window.frame.origin.y)
        dragging = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let window else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: mouse.x - dragOffset.x,
                                      y: mouse.y - dragOffset.y))
        Self.clamp(window) // 拖动中实时夹回可见区，拖不出屏幕
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging, let window else { return }
        dragging = false
        Self.clamp(window)
        onDragEnded?(window.frame.origin) // 记住位置，下次打开还在原处
    }

    /// 把窗口夹进所在屏幕可见区；窗口比可见区还大时贴左下。
    static func clamp(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let v = screen.visibleFrame
        var origin = window.frame.origin
        origin.x = min(max(origin.x, v.minX),
                       max(v.minX, v.maxX - window.frame.width))
        origin.y = min(max(origin.y, v.minY),
                       max(v.minY, v.maxY - window.frame.height))
        window.setFrameOrigin(origin)
    }
}

// MARK: - 主控制器

final class CapsuleController: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ n: Notification) { pollTimer?.invalidate() } // 退出停定时器降耗电
    private var panel: NonActivatingPanel!
    private var orbPanel: NonActivatingPanel!
    private var statusItem: NSStatusItem!
    private var messageLabel: NSTextField!
    private var shouldShowCapsule = true
    private var pollTimer: Timer?
    /// 两次确认状态（锁屏/亮度设置）：动作名 + 过期时间。
    private var pendingConfirm: (action: String, expiry: Date)?
    private var doctorRunning = false
    private var swapButton: CapsuleButton?
    private var swapBusy = false
    private var swapIsOn = false
    /// 诊断大字体摘要窗（单独成窗，胶囊本体保持小巧）。
    private var summaryPanel: NonActivatingPanel?
    /// 上次诊断的完整报告与导出路径（菜单可再次导出/查看路径）。
    private var lastReportText: String?
    private var lastReportPath: String?
    /// 胶囊是被键盘显示自动收起的（键盘收起后要恢复展开）。
    /// 手动收起/手动展开都会清掉它，不自作主张。
    private var autoCollapsedByKeyboard = false
    /// 上次启动键盘的时间：启动后 2 秒内再点开关不发 toggle，
    /// 免得键盘还没开始监听、通知丢了还误以为已切换。
    private var lastKeyboardLaunch: Date?
    /// 胶囊基准宽 384（旧 769 的一半以内）；两档 0.90/1.00，
    /// 最大档也不超过 384，记住选择。旧版存的 1.00~1.08 是旧
    /// 大尺寸倍率，一次性迁移回默认 1.00（384 宽），不沿用。
    static let capsuleBaseWidth: CGFloat = 384
    static let capsuleScaleSteps: [CGFloat] = [0.90, 1.00]
    private var capsuleScale: CGFloat {
        get {
            let v = CGFloat(UserDefaults.standard.double(forKey: "capsuleScale"))
            guard v > 0 else { return 1.0 }
            let clamped = min(max(v, 0.90), 1.00)
            return Self.capsuleScaleSteps.min(
                by: { abs($0 - clamped) < abs($1 - clamped) }) ?? 1.0
        }
        set {
            let clamped = min(max(newValue, 0.90), 1.00)
            UserDefaults.standard.set(Double(clamped), forKey: "capsuleScale")
        }
    }

    private func migrateCapsuleScaleIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "capsuleScaleV2Migrated") else { return }
        defaults.set(1.0, forKey: "capsuleScale")
        defaults.set(true, forKey: "capsuleScaleV2Migrated")
    }

    // MARK: 位置记忆（拖到哪记住哪，可一键回默认位置）

    private func saveCapsuleOrigin(_ origin: NSPoint) {
        let defaults = UserDefaults.standard
        defaults.set(Double(origin.x), forKey: "capsuleOriginX")
        defaults.set(Double(origin.y), forKey: "capsuleOriginY")
        defaults.set(true, forKey: "capsuleHasSavedOrigin")
    }

    private func savedCapsuleOrigin() -> NSPoint? {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "capsuleHasSavedOrigin") else { return nil }
        return NSPoint(x: defaults.double(forKey: "capsuleOriginX"),
                       y: defaults.double(forKey: "capsuleOriginY"))
    }

    /// 默认位置：可见区底部居中、下边距 16。
    private func defaultCapsuleOrigin(width: CGFloat) -> NSPoint? {
        guard let screen = NSScreen.main else { return nil }
        let v = screen.visibleFrame
        return NSPoint(x: v.midX - width / 2, y: v.minY + 16)
    }

    /// 恢复默认位置（「回位」按钮和菜单共用）：清掉位置记忆，
    /// 放回底部居中并夹回屏内。
    private func resetCapsulePosition() {
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: "capsuleHasSavedOrigin")
        if let origin = defaultCapsuleOrigin(width: panel.frame.width) {
            panel.setFrameOrigin(origin)
        }
        clampToScreen(panel)
        say("已回到默认位置（屏幕底部中间）。拖空白处可以再挪，位置会记住。")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        migrateCapsuleScaleIfNeeded() // 旧大尺寸倍率迁移回 384 宽默认
        buildStatusItem()
        buildOrb()
        buildCapsule()
        registerDistributedObservers() // 先监听再显示/询问，回复不漏接
        showCapsule()
        // 键盘若已在显示，问一声，它回 shown 后胶囊自动收起。
        postDistributed(kKeyboardQueryNotification)
        // 健康检查（2 秒一次）：想显示却被系统收走就放回来，不抢焦点。
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) {
            [weak self] _ in
            guard let self else { return }
            if self.shouldShowCapsule && !self.panel.isVisible {
                self.panel.orderFrontRegardless()
            }
            self.refreshSwapStrip() // swap 状态条常显更新（只读 sysctl）
        }
        pollTimer?.tolerance = 2 // 降待机唤醒
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screenChanged() {
        clampToScreen(panel)
        positionOrb() // 旋转/改分辨率后小按钮回到左下角，不与键盘（右下）重叠
    }

    // MARK: 菜单栏入口（收起后永远能从这里找回）

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 固定 autosaveName：菜单栏位置被系统记住，重复启动不堆重复图标。
        statusItem.autosaveName = "local.sheng.control-capsule.statusItem"
        statusItem.button?.title = "胶囊"
        statusItem.button?.font = NSFont.boldSystemFont(ofSize: 14)
        let menu = NSMenu()
        menu.addItem(withTitle: "显示控制胶囊", action: #selector(menuShow), keyEquivalent: "")
        menu.addItem(withTitle: "收起控制胶囊", action: #selector(menuHide), keyEquivalent: "")
        menu.addItem(withTitle: "恢复默认位置", action: #selector(menuResetPosition),
                     keyEquivalent: "")
        menu.addItem(withTitle: "胶囊变小 / 变大", action: #selector(menuToggleSize),
                     keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "开启 swap（硬盘当内存）", action: #selector(menuSwapEnable),
                     keyEquivalent: "")
        menu.addItem(withTitle: "swap 诊断", action: #selector(menuSwapDiagnose),
                     keyEquivalent: "")
        menu.addItem(withTitle: "运行诊断并导出到桌面", action: #selector(menuRunDoctor),
                     keyEquivalent: "")
        menu.addItem(withTitle: "再次导出上次诊断报告", action: #selector(menuExportLast),
                     keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出控制胶囊", action: #selector(menuQuit), keyEquivalent: "")
        for item in menu.items { item.target = self }
        statusItem.menu = menu
    }

    @objc private func menuShow() { showCapsule() }
    @objc private func menuHide() { minimizeCapsule() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
    @objc private func menuResetPosition() {
        showCapsule()
        resetCapsulePosition()
    }
    @objc private func menuToggleSize() { toggleCapsuleSize() }
    @objc private func menuSwapEnable() { showCapsule(); swapEnable() }
    @objc private func menuSwapDiagnose() { showCapsule(); swapDiagnose() }
    @objc private func menuRunDoctor() {
        showCapsule()
        runDoctor()
    }
    @objc private func menuExportLast() {
        showCapsule()
        exportLastReport()
    }

    /// 胶囊大小两档切换（0.90↔1.00，最大 384 宽）。
    /// 重建延到下一个 runloop，避免在按钮 mouseDown 里销毁按钮自身。
    private func toggleCapsuleSize() {
        capsuleScale = capsuleScale > 0.95 ? 0.90 : 1.00
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.buildCapsule()
            if self.shouldShowCapsule { self.showCapsule() }
        }
    }

    // MARK: 收起后的小按钮

    private func buildOrb() {
        // 收起小按钮同步缩小：113×55→88×44，字号 16 可读、高度够点。
        orbPanel = makePanel(size: NSSize(width: 88, height: 44))
        let button = CapsuleButton(frame: NSRect(x: 0, y: 0, width: 88, height: 44))
        button.title = "胶囊"
        button.setAccessibilityLabel("打开控制胶囊")
        button.style(background: NSColor.systemIndigo, foreground: .white, fontSize: 16)
        button.onPress = { [weak self] in self?.showCapsule() }
        orbPanel.contentView = button
        positionOrb()
    }

    /// 收起小按钮的固定位置：可见区左下角（88x44，左边距/下边距 16）。
    /// 虚拟键盘的小按钮固定在右下角（x = v.maxX - 129），永不重叠。
    /// 小按钮不可拖动，每次收起/屏幕变化都回到这里，保证错开不漂移。
    private func positionOrb() {
        guard let orbPanel, let screen = NSScreen.main else { return }
        let v = screen.visibleFrame
        orbPanel.setFrameOrigin(NSPoint(x: v.minX + 16, y: v.minY + 16))
    }

    // MARK: 胶囊本体（上方大字体提示 + 下方一排大按钮）

    private func buildCapsule() {
        let screenWidth = NSScreen.main?.visibleFrame.width ?? 1200
        let cs = capsuleScale
        // 宽 769→384（至少小一倍），小档 0.90 约 346；窄屏再按屏宽收。
        let width = min(Self.capsuleBaseWidth * cs, screenWidth - 16)
        let gap: CGFloat = 7
        let messageHeight: CGFloat = 68 * cs
        let buttonHeight: CGFloat = 46 * cs
        // 六个按钮改 3 列×2 行：单排六个在 384 宽下每颗只有约 55 宽，
        // 字必然挤没；3×2 每颗约 118×46，17 号字读得清、也点得准。
        // 高度因此不跟着减半（约 172），面积约为旧版一半。
        let swapHeight: CGFloat = 44 * cs // swap 状态条（桌面可见，点击开启/诊断）
        let height = gap + messageHeight + gap + swapHeight + gap
            + buttonHeight + gap + buttonHeight + gap

        let oldOrigin = panel?.frame.origin
        let oldMessage = messageLabel?.stringValue
        panel?.orderOut(nil)
        panel = makePanel(size: NSSize(width: width, height: height))
        let root = DragView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.onDragEnded = { [weak self] origin in
            self?.saveCapsuleOrigin(origin)
        }
        let backdrop = NSVisualEffectView(frame: root.bounds)
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 18
        backdrop.layer?.masksToBounds = true
        root.addSubview(backdrop)

        // 右上三个小按钮：变小/变大、回位、收起。字号下限 13。
        let smallW: CGFloat = 54 * cs
        let smallH: CGFloat = 40 * cs
        let smallFont = max(13, 14 * cs)
        func smallButton(_ title: String, _ indexFromRight: Int,
                         _ action: @escaping () -> Void) {
            let x = width - gap - smallW
                - CGFloat(indexFromRight) * (smallW + 6)
            let btn = CapsuleButton(frame: NSRect(
                x: x, y: height - gap - smallH, width: smallW, height: smallH))
            btn.title = title
            btn.setAccessibilityLabel(title == "回位" ? "恢复默认位置" : title)
            btn.style(background: NSColor(white: 0.85, alpha: 1),
                      foreground: .black, fontSize: smallFont)
            btn.onPress = action
            root.addSubview(btn)
        }
        smallButton("收起", 0) { [weak self] in self?.minimizeCapsule() }
        smallButton("回位", 1) { [weak self] in self?.resetCapsulePosition() }
        smallButton(cs > 0.95 ? "变小" : "变大", 2) { [weak self] in
            self?.toggleCapsuleSize()
        }

        // 提示区在小按钮左侧；提示区本身也是拖动区（命中归底板）。
        let messageWidth = width - gap * 2 - (smallW + 6) * 3
        messageLabel = NSTextField(wrappingLabelWithString:
            "点下面的按钮就行。拖空白处挪位置。")
        messageLabel.frame = NSRect(x: gap + 4, y: height - gap - messageHeight,
                                    width: messageWidth, height: messageHeight)
        messageLabel.font = NSFont.boldSystemFont(ofSize: max(14, 15 * cs))
        messageLabel.textColor = .labelColor
        messageLabel.maximumNumberOfLines = 4
        messageLabel.setAccessibilityLabel("控制胶囊提示")
        messageLabel.lineBreakMode = .byWordWrapping
        root.addSubview(messageLabel)

        // (标题, 底色, 字色, 动作)；标题缩短适配 118 宽格子，
        // 黄色按钮配黑字，其余白字；字号下限 14，保证可读。
        let defs: [(String, NSColor, NSColor, () -> Void)] = [
            ("⌨ 键盘", .systemBlue, .white,
             { [weak self] in self?.toggleVirtualKeyboard() }),
            ("切安卓", .systemGreen, .white,
             { [weak self] in self?.openSwitchToAndroid() }),
            ("🩺 诊断", .systemTeal, .white,
             { [weak self] in self?.runDoctor() }),
            ("状态", .systemPurple, .white,
             { [weak self] in self?.openStatusMonitor() }),
            ("🔒 锁屏", .systemOrange, .white,
             { [weak self] in self?.lockScreen() }),
            ("☀ 亮度", .systemYellow, .black,
             { [weak self] in self?.brightnessHint() }),
        ]
        // swap 状态条：整宽一颗，显示开关状态+用量；未启用点它开启，
        // 已启用点它诊断。颜色：未启用橙、已启用绿、读不到灰。
        let swapBtn = CapsuleButton(frame: NSRect(
            x: gap, y: gap + (buttonHeight + gap) * 2, width: width - gap * 2,
            height: swapHeight))
        swapBtn.title = "swap 硬盘内存：--（点我开启/诊断）"
        swapBtn.setAccessibilityLabel("swap 硬盘内存状态，点击开启或诊断")
        swapBtn.style(background: .systemGray, foreground: .white,
                      fontSize: max(14, 15 * cs))
        swapBtn.onPress = { [weak self] in self?.swapStripTapped() }
        root.addSubview(swapBtn)
        swapButton = swapBtn
        refreshSwapStrip()

        let columns = 3
        let cell = (width - gap * CGFloat(columns + 1)) / CGFloat(columns)
        for (index, def) in defs.enumerated() {
            let column = index % columns
            let row = index / columns // 0=上行，1=下行
            let x = gap + CGFloat(column) * (cell + gap)
            let y = gap + CGFloat(1 - row) * (buttonHeight + gap)
            let btn = CapsuleButton(frame: NSRect(x: x, y: y, width: cell,
                                                  height: buttonHeight))
            btn.title = def.0
            // VoiceOver 朗读去掉 emoji 的纯中文名，不念表情符号名
            btn.setAccessibilityLabel(def.0.filter { $0.isLetter || $0.isNumber })
            btn.style(background: def.1, foreground: def.2,
                      fontSize: max(14, 17 * cs))
            let action = def.3
            btn.onPress = { action() }
            root.addSubview(btn)
        }

        panel.contentView = root
        // 位置优先级：记住的位置 > 重建前的位置 > 默认底部居中。
        // 旧写法最后无条件重置到底部居中，拖到哪都会弹回去——已修。
        if let saved = savedCapsuleOrigin() {
            panel.setFrameOrigin(saved)
        } else if let oldOrigin {
            panel.setFrameOrigin(oldOrigin)
        } else if let origin = defaultCapsuleOrigin(width: width) {
            panel.setFrameOrigin(origin)
        }
        clampToScreen(panel)
        if let oldMessage { messageLabel.stringValue = oldMessage }
    }

    /// 展开胶囊。autoRestore=true 是键盘收起后的自动恢复；
    /// 手动展开（点小按钮/菜单）清掉自动收起标记，之后键盘
    /// 显隐不再替用户做主（除非键盘再次显示时胶囊正展开着）。
    private func showCapsule(autoRestore: Bool = false) {
        if !autoRestore { autoCollapsedByKeyboard = false }
        shouldShowCapsule = true
        orbPanel.orderOut(nil)
        clampToScreen(panel)
        panel.orderFrontRegardless() // 只放到前面，不激活、不抢焦点
        postDistributed(kCapsuleShownNotification)
    }

    /// 收起为左下角小按钮。autoByKeyboard=true 是键盘显示时的
    /// 自动收起（键盘收起后恢复）；手动收起清掉标记，不自动恢复。
    private func minimizeCapsule(autoByKeyboard: Bool = false) {
        autoCollapsedByKeyboard = autoByKeyboard
        shouldShowCapsule = false
        pendingConfirm = nil
        panel.orderOut(nil)
        positionOrb() // 回到左下角，与键盘小按钮（右下）错开
        orbPanel.orderFrontRegardless()
        postDistributed(kCapsuleHiddenNotification)
    }

    // MARK: 分布式通知（与虚拟键盘显隐互通）

    private var lastNotificationAt: [String: Date] = [:]
    /// 校验通知来源 object 是对方/自己 bundle ID 且限频（防伪造刷屏；
    /// object 可伪造，只能挡误触与刷屏，显隐本身无害）。
    private func accept(_ note: Notification, expected: String) -> Bool {
        guard (note.object as? String) == expected else { return false }
        let now = Date()
        if let last = lastNotificationAt[note.name.rawValue],
           now.timeIntervalSince(last) < 0.25 {
            return false
        }
        lastNotificationAt[note.name.rawValue] = now
        return true
    }

    private func registerDistributedObservers() {
        let center = DistributedNotificationCenter.default()
        let pairs: [(Notification.Name, Selector)] = [
            (kKeyboardShownNotification, #selector(keyboardShown(_:))),
            (kKeyboardHiddenNotification, #selector(keyboardHidden(_:))),
            (kCapsuleShowNotification, #selector(capsuleShowRequested(_:))),
            (kCapsuleQueryNotification, #selector(capsuleQueryRequested(_:))),
        ]
        for (name, selector) in pairs {
            center.addObserver(self, selector: selector, name: name,
                               object: nil, suspensionBehavior: .deliverImmediately)
        }
    }

    /// 键盘显示了：胶囊正展开就自动收起为左下角小按钮，
    /// 不和键盘抢底部空间；本来就是小按钮（手动收起）则不动，
    /// 键盘收起后也不会自作主张展开。
    @objc private func keyboardShown(_ note: Notification) {
        guard accept(note, expected: kVirtualKeyboardBundleID) else { return }
        if shouldShowCapsule && panel.isVisible {
            minimizeCapsule(autoByKeyboard: true)
        }
    }

    /// 键盘收起了：只有被键盘自动收起的胶囊才恢复展开。
    @objc private func keyboardHidden(_ note: Notification) {
        guard accept(note, expected: kVirtualKeyboardBundleID) else { return }
        if autoCollapsedByKeyboard {
            autoCollapsedByKeyboard = false
            showCapsule(autoRestore: true)
        }
    }

    /// 重复打开胶囊 app 时新实例发来的：把胶囊展开找回。
    @objc private func capsuleShowRequested(_ note: Notification) {
        guard accept(note, expected: kBundleID) else { return }
        showCapsule()
    }

    /// 键盘启动时问胶囊在不在显示：如实回 shown/hidden。
    @objc private func capsuleQueryRequested(_ note: Notification) {
        guard accept(note, expected: kVirtualKeyboardBundleID) else { return }
        postDistributed(shouldShowCapsule && panel.isVisible
            ? kCapsuleShownNotification : kCapsuleHiddenNotification)
    }

    private func clampToScreen(_ window: NSWindow?) {
        guard let window else { return }
        DragView.clamp(window)
    }

    private func say(_ text: String) {
        messageLabel?.stringValue = text
    }

    /// 两次确认：第一次点只提示并记下，5 秒内再点同一个按钮才真正执行。
    private func confirmOrArm(_ action: String, hint: String) -> Bool {
        if let pending = pendingConfirm, pending.action == action,
           pending.expiry > Date() {
            pendingConfirm = nil
            return true
        }
        pendingConfirm = (action: action, expiry: Date(timeIntervalSinceNow: 5))
        say(hint)
        return false
    }

    // MARK: 工具查找（~/sheng-tools 优先，找不到大字体说明）

    private func searchRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = [
            home.appendingPathComponent("sheng-tools"),
            home.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/Applications"),
        ]
        // 和本程序并排放在同一文件夹的工具也能找到。
        roots.append(Bundle.main.bundleURL.deletingLastPathComponent())
        return roots
    }

    private func findTool(_ relativeNames: [String]) -> URL? {
        for root in searchRoots() {
            for name in relativeNames {
                let url = root.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
        }
        return nil
    }

    private func notFound(_ displayName: String) {
        say("没找到「\(displayName)」。请把工具放到 ~/sheng-tools 文件夹里，再点一次。")
    }

    /// 打开一个 .app（或裸可执行文件）；失败时大字体说明，不静默。
    /// activates=false 给虚拟键盘用：启动它不抢前台、不打断打字
    /// （它自己是非激活面板，显示靠它启动后发 shown 通知）。
    private func launch(_ url: URL, displayName: String, doneMessage: String,
                        activates: Bool = true) {
        if url.pathExtension == "app" {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = activates
            NSWorkspace.shared.openApplication(at: url, configuration: config) {
                [weak self] _, error in
                DispatchQueue.main.async {
                    if error != nil {
                        self?.say("「\(displayName)」打开失败。请到访达里双击它试试，"
                                  + "或重新构建一次这个工具。")
                    } else {
                        self?.say(doneMessage)
                    }
                }
            }
        } else {
            let process = Process()
            process.executableURL = url
            do {
                try process.run()
                say(doneMessage)
            } catch {
                say("「\(displayName)」启动失败。请确认它在 ~/sheng-tools 里且能双击打开。")
            }
        }
    }

    /// 跑一个系统命令并拿回输出（后台跑，不卡界面）。
    /// 带超时：命令卡住（例如 system_profiler 慢）到时终止，
    /// 诊断不会无限转圈，界面也不会被拖死。
    private func runCommand(_ executable: String, _ arguments: [String],
                            timeout: TimeInterval = 30,
                            completion: @escaping (String, Int32) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async { completion("", -1) }
                return
            }
            let killer = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout,
                                              execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            killer.cancel()
            let text = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async { completion(text, process.terminationStatus) }
        }
    }

    // MARK: 六个按钮的动作

    /// 虚拟键盘开关：只切换显隐，绝不杀键盘进程。
    /// 键盘在跑就发 toggle 通知（显示中→收起为右下角小按钮，
    /// 收起/关闭中→显示；显示后胶囊会自动收起为左下角小按钮）。
    /// 键盘没在跑才启动它，且 activates=false 不抢前台。
    private func toggleVirtualKeyboard() {
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: kVirtualKeyboardBundleID)
        if !running.isEmpty {
            if let launched = lastKeyboardLaunch,
               Date().timeIntervalSince(launched) < 2 {
                say("虚拟键盘正在打开，请等一下再点。")
                return
            }
            postDistributed(kKeyboardToggleNotification)
            say("已切换键盘显示/隐藏。键盘显示时胶囊收成左下小按钮。")
            return
        }
        guard let url = findTool(["ShengVirtualKeyboard.app", "虚拟键盘.app",
                                  "virtual-keyboard/build/ShengVirtualKeyboard.app",
                                  "ShengVirtualKeyboard"]) else {
            notFound("虚拟键盘")
            return
        }
        lastKeyboardLaunch = Date()
        launch(url, displayName: "虚拟键盘",
               doneMessage: "虚拟键盘已打开。如果打不了字，检查它的辅助功能授权。",
               activates: false)
    }

    /// 切安卓：只打开已有工具，由它自己的二次确认决定是否重启。
    private func openSwitchToAndroid() {
        guard let url = findTool(["切到安卓.app", "SwitchToAndroid.app",
                                  "switch-to-android/切到安卓.app"]) else {
            notFound("切到安卓")
            return
        }
        launch(url, displayName: "切到安卓",
               doneMessage: "已打开「切到安卓」。看它的提示确认，取消也不会重启。")
    }

    // MARK: swap 状态条（桌面可见，点击开启/诊断）

    /// 读 vm.swapusage（sysctl 只读，失败返回 nil 不编数）
    private func readSwapUsage() -> (used: UInt64, total: UInt64)? {
        var buf = [UInt64](repeating: 0, count: 4)
        var size = buf.count * MemoryLayout<UInt64>.size
        let ok = buf.withUnsafeMutableBufferPointer { ptr -> Bool in
            sysctlbyname("vm.swapusage", ptr.baseAddress, &size, nil, 0) == 0
        }
        guard ok, size >= 24 else { return nil }
        return (used: buf[2], total: buf[0])
    }
    private func refreshSwapStrip() {
        guard let btn = swapButton, !swapBusy else { return }
        let cs = capsuleScale
        func setStrip(_ title: String, _ bg: NSColor, _ fg: NSColor = .white) {
            btn.title = title
            btn.style(background: bg, foreground: fg, fontSize: max(14, 15 * cs))
        }
        guard let s = readSwapUsage() else {
            swapIsOn = false
            setStrip("swap 硬盘内存：读不到（点我诊断）", .systemGray)
            return
        }
        let gb = { (b: UInt64) in String(format: "%.1fGB", Double(b) / 1_073_741_824.0) }
        if s.total == 0 {
            // total=0 可能是未启用或已启用空闲；胶囊不假装，点诊断分清，
            // 但按钮动作按开启走（enable 对已启用空闲也是安全的读回确认）。
            swapIsOn = false
            setStrip("swap 硬盘内存：未启用/空闲（点我开启）", .systemOrange, .black)
        } else if s.used == 0 {
            swapIsOn = true
            setStrip("swap 硬盘内存：已启用·空闲（点我诊断）", .systemGreen)
        } else {
            swapIsOn = true
            setStrip("swap 已启用：已用 \(gb(s.used))/\(gb(s.total))（点我诊断）",
                     s.used >= 2 * 1_073_741_824 ? .systemOrange : .systemGreen,
                     s.used >= 2 * 1_073_741_824 ? .black : .white)
        }
    }
    private func swapStripTapped() {
        if swapIsOn { swapDiagnose() } else { swapEnable() }
    }
    private func findSwapScript() -> URL? {
        findTool(["oppo-adapt/swap.sh", "swap.sh", "scripts/oppo-adapt/swap.sh"])
    }
    private func swapEnable() {
        if swapBusy { say("swap 正在处理，请等几秒，不要重复点。"); return }
        guard let url = findSwapScript() else { notFound("swap.sh"); return }
        swapBusy = true
        say("正在开启 swap（硬盘当内存），请等几秒……")
        runCommand("/bin/sh", [url.path, "enable"], timeout: 90) { [weak self] out, status in
            guard let self else { return }
            self.swapBusy = false
            self.refreshSwapStrip()
            if status == 0 {
                self.say("swap 已开启。内存不够时自动借硬盘，上限约 32GiB。")
            } else {
                let code = out.components(separatedBy: "\n")
                    .first(where: { $0.contains("SWAP_DIAG_CODE=") }) ?? "无诊断码"
                self.say("swap 没开起来（\(code)）。点「🩺 诊断」导出报告发给帮你的人。")
                self.showSummary("swap 没开起来\n\n\(out)")
            }
        }
    }
    private func swapDiagnose() {
        if swapBusy { say("swap 正在处理，请等几秒，不要重复点。"); return }
        guard let url = findSwapScript() else { notFound("swap.sh"); return }
        swapBusy = true
        say("正在诊断 swap，请等几秒……")
        runCommand("/bin/sh", [url.path, "status"], timeout: 60) { [weak self] out, _ in
            guard let self else { return }
            self.swapBusy = false
            self.refreshSwapStrip()
            self.say("swap 诊断完成，看大字摘要窗。")
            self.showSummary("swap 诊断\n\n\(out)")
        }
    }

    /// 诊断内置胶囊：优先跑已有的 sheng-doctor.sh（采集最全）；
    /// 找不到脚本也不罢工，改用本程序内置的只读采集。两种来源
    /// 都在本机按规则判断五项（卡顿/swap/PD/刷新/远程）给出
    /// 优化结论，大字体摘要单独成窗，完整报告导出桌面并显示路径。
    /// 判断是本机规则判断，不联网、不上传任何数据。
    private func runDoctor() {
        if doctorRunning {
            say("正在诊断，请等几秒，不要重复点。")
            return
        }
        doctorRunning = true
        say("正在诊断，请等几秒……")
        if let url = findTool(["sheng-doctor.sh", "scripts/sheng-doctor.sh"]) {
            runCommand("/bin/sh", [url.path], timeout: 60) { [weak self] output, status in
                guard let self else { return }
                if output.isEmpty {
                    // 脚本没跑出任何输出：退回内置采集，不让诊断落空。
                    self.collectBuiltInDoctor { raw in
                        self.finishDoctor(raw: raw,
                                          source: "胶囊内置采集（脚本无输出）")
                    }
                    return
                }
                _ = status // 脚本非 0 但有输出时仍按输出判断，不丢信息
                self.finishDoctor(raw: output, source: "sheng-doctor.sh")
            }
        } else {
            collectBuiltInDoctor { [weak self] raw in
                self?.finishDoctor(raw: raw, source: "胶囊内置采集")
            }
        }
    }

    /// 内置只读采集：全部是系统公开只读命令，不改任何设置。
    /// 输出格式尽量和 sheng-doctor.sh 的原始数据行对齐，
    /// 这样同一套判断规则两种来源都能用。
    private func collectBuiltInDoctor(_ done: @escaping (String) -> Void) {
        let jobs: [(String, String, [String])] = [
            ("swap", "/usr/sbin/sysctl", ["-n", "vm.swapusage"]),
            ("memPressure", "/usr/sbin/sysctl",
             ["-n", "kern.memorystatus_vm_pressure_level"]),
            ("loadavg", "/usr/sbin/sysctl", ["-n", "vm.loadavg"]),
            ("charger", "/usr/sbin/sysctl", ["-n", "kern.unixnu_charger_diag"]),
            ("batt", "/usr/bin/pmset", ["-g", "batt"]),
            ("powermode", "/usr/bin/pmset", ["-g", "custom"]),
            ("refresh", "/usr/bin/defaults",
             ["read", "org.unixnu.sheng.refresh", "rate"]),
            ("remote", "/usr/bin/defaults", ["read", "org.openremote", "enabled"]),
            ("swapPref", "/usr/bin/defaults",
             ["read", "org.unixnu.sheng.swap", "enabled"]),
            ("topcpu", "/bin/ps", ["-Ao", "%cpu,comm", "-r"]),
        ]
        var results: [String: String] = [:]
        func next(_ index: Int) {
            guard index < jobs.count else {
                let top = (results["topcpu"] ?? "")
                    .components(separatedBy: "\n").prefix(8)
                    .joined(separator: "\n")
                let refresh = (results["refresh"] ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let refreshRate = Int(refresh) ?? 120 // 没设置按默认 120
                let raw = """
                === 胶囊内置诊断原始数据 ===
                swap: \(results["swap"] ?? "读不到")
                swap_pref: enabled=\((results["swapPref"] ?? "unset").trimmingCharacters(in: .whitespacesAndNewlines))
                内存压力等级: \((results["memPressure"] ?? "未知").trimmingCharacters(in: .whitespacesAndNewlines))
                loadavg: \((results["loadavg"] ?? "未知").trimmingCharacters(in: .whitespacesAndNewlines))
                charger_diag: \(results["charger"] ?? "无此字段")
                电量与电源: \(results["batt"] ?? "读不到")
                powermode: \(results["powermode"] ?? "读不到")
                刷新率偏好: \(refreshRate)Hz（面板上限120）
                一键远程: enabled=\((results["remote"] ?? "unset").trimmingCharacters(in: .whitespacesAndNewlines))（密码不进诊断）
                占用最高的进程:
                \(top)
                """
                done(raw)
                return
            }
            let job = jobs[index]
            runCommand(job.1, job.2, timeout: 15) { output, _ in
                results[job.0] = output
                next(index + 1)
            }
        }
        next(0)
    }

    /// 诊断收尾：五项判断 + 导出桌面 + 大字体摘要 + 胶囊短提示。
    private func finishDoctor(raw: String, source: String) {
        doctorRunning = false
        let judgments = Self.aiJudgment(from: raw)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let report = """
        sheng 诊断报告（胶囊内置诊断）
        时间：\(formatter.string(from: Date()))
        来源：\(source)；判断为本机规则判断，不联网、不上传。
        里面不含密码；含进程名和充电信息，介意的话先自己看一遍再发。

        ===== 优化结论（卡顿 / swap / PD 充电 / 刷新率 / 远程）=====
        \(judgments.joined(separator: "\n"))

        ===== 原始诊断输出 =====
        \(raw)
        """
        lastReportText = report
        let path = exportReport(report)
        lastReportPath = path
        let pathLine = path.map { "报告已导出到桌面：\($0)" }
            ?? "⚠️ 报告没能导出到桌面（桌面和主目录都写不进去），结论先看上面，腾点空间再诊断一次。"
        say(path != nil ? "诊断完成，报告已导出到桌面。看大字摘要窗。"
                        : "诊断完成，但报告没导出成功。看大字摘要窗。")
        showSummary(judgments.joined(separator: "\n\n") + "\n\n" + pathLine)
    }

    /// 一键再次导出上次报告到桌面并显示路径；还没诊断过就先提示。
    private func exportLastReport() {
        guard let report = lastReportText else {
            say("还没有诊断报告。先点「🩺 诊断」，跑完会自动导出到桌面。")
            return
        }
        if let path = exportReport(report) {
            lastReportPath = path
            say("已导出到桌面：\((path as NSString).lastPathComponent)")
            showSummary("报告已导出到桌面：\n\(path)\n\n"
                        + Self.aiJudgment(from: report).joined(separator: "\n\n"))
        } else {
            say("⚠️ 导出失败：桌面和主目录都写不进去，腾点空间再试。")
        }
    }

    /// 导出报告到桌面（带时间戳文件名，不覆盖旧报告）。
    /// 桌面是符号链接时不往那里写（和 sheng-doctor.sh 同一安全线），
    /// 改存主目录；桌面写失败也退回主目录。返回实际路径。
    private func exportReport(_ text: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let desktop = home.appendingPathComponent("Desktop")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "sheng-诊断报告-\(formatter.string(from: Date())).txt"
        var candidates: [URL] = []
        let desktopType = (try? FileManager.default.attributesOfItem(
            atPath: desktop.path))?[.type] as? FileAttributeType
        if desktopType != .typeSymbolicLink {
            try? FileManager.default.createDirectory(
                at: desktop, withIntermediateDirectories: true)
            candidates.append(desktop)
        }
        candidates.append(home)
        for dir in candidates {
            let url = dir.appendingPathComponent(name)
            if (try? text.write(to: url, atomically: true,
                                encoding: .utf8)) != nil {
                return url.path
            }
        }
        return nil
    }

    /// 大字体摘要窗：20 号字、单独成窗，胶囊本体保持小巧。
    /// 窗口可拖空白处移动（同 DragView），按钮区不拖。
    private func showSummary(_ text: String) {
        let visible = NSScreen.main?.visibleFrame
        let width = min(540, (visible?.width ?? 800) - 16)
        let height = min(470, (visible?.height ?? 700) - 16)
        summaryPanel?.orderOut(nil)
        let panel = makePanel(size: NSSize(width: width, height: height))
        summaryPanel = panel
        let root = DragView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let backdrop = NSVisualEffectView(frame: root.bounds)
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 18
        backdrop.layer?.masksToBounds = true
        root.addSubview(backdrop)

        let title = NSTextField(labelWithString: "🩺 诊断结论（拖空白处可挪）")
        title.frame = NSRect(x: 16, y: height - 44, width: width - 32, height: 32)
        title.font = NSFont.boldSystemFont(ofSize: 22)
        title.textColor = .labelColor
        root.addSubview(title)

        let body = NSTextField(wrappingLabelWithString: text)
        body.frame = NSRect(x: 16, y: 64, width: width - 32,
                            height: height - 44 - 64)
        body.font = NSFont.systemFont(ofSize: 19)
        body.textColor = .labelColor
        body.maximumNumberOfLines = 0
        body.lineBreakMode = .byWordWrapping
        body.setAccessibilityLabel("诊断结论摘要")
        root.addSubview(body)

        func summaryButton(_ title: String, _ x: CGFloat, _ w: CGFloat,
                           _ bg: NSColor, _ action: @escaping () -> Void) {
            let btn = CapsuleButton(frame: NSRect(x: x, y: 12, width: w, height: 44))
            btn.title = title
            btn.style(background: bg, foreground: .white, fontSize: 17)
            btn.onPress = action
            root.addSubview(btn)
        }
        // 三颗按钮按窗宽均分，窄屏/竖屏也不会溢出窗外。
        let btnW = (width - 32 - 24) / 3
        summaryButton("关闭摘要", 16, btnW, .systemGray) { [weak self] in
            self?.summaryPanel?.orderOut(nil)
        }
        summaryButton("再导出一份", 16 + btnW + 12, btnW, .systemTeal) { [weak self] in
            self?.exportLastReport()
        }
        if let path = lastReportPath {
            summaryButton("打开报告位置", 16 + (btnW + 12) * 2, btnW, .systemBlue) {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: path)])
            }
        }
        panel.contentView = root
        if let visible {
            panel.setFrameOrigin(NSPoint(x: visible.midX - width / 2,
                                         y: visible.midY - height / 2))
        }
        clampToScreen(panel)
        panel.orderFrontRegardless()
    }

    // MARK: 本机规则判断（五项逐项给结论和优化建议）

    private static func firstNumber(pattern: String, in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[range])
    }

    private static func cpuPercent(of keyword: String, in text: String) -> Double {
        for line in text.components(separatedBy: "\n")
        where line.contains(keyword) {
            if let value = firstNumber(pattern: "^\\s*([0-9.]+)",
                                       in: line) {
                return value
            }
        }
        return 0
    }

    /// 从诊断原始输出判断五项。读不到证据就明说读不到，
    /// 绝不凭空下结论；充电/刷新只给排查建议，不乱改参数。
    private static func aiJudgment(from raw: String) -> [String] {
        var items: [String] = []

        // 1) 卡顿
        let installd = cpuPercent(of: "system_installd", in: raw)
        let mds = max(cpuPercent(of: "mdworker", in: raw),
                      cpuPercent(of: "mds", in: raw))
        let pressure = firstNumber(pattern: "内存压力等级[:：]\\s*([0-9.]+)",
                                   in: raw) ?? 0
        let load = firstNumber(pattern: "loadavg[^0-9]*([0-9.]+)", in: raw) ?? 0
        let lowPower = raw.contains("powermode: 1")
            || raw.contains("powermode 1")
        if installd >= 50 {
            items.append("卡顿：系统正在首次安装/校验（system_installd "
                         + "\(Int(installd))%），这是新装后常见的卡。优化：插电放 "
                         + "30-60 分钟等它跑完，不要杀进程、不要关机。")
        } else if mds >= 50 {
            items.append("卡顿：系统在后台建搜索索引（Spotlight \(Int(mds))%），"
                         + "新装/更新后常见。优化：插上充电器放着别关机，跑完自己会好。")
        } else if pressure >= 2 {
            items.append("卡顿：内存压力大（等级 \(Int(pressure))）。"
                         + "优化：关掉几个不用了的应用再试，仍卡重启一次。")
        } else if load > 8 {
            items.append("卡顿：系统负载很高（load 约 \(load)）。"
                         + "优化：看报告里占用最高的进程，关掉不用了的；刚开机先等几分钟。")
        } else if lowPower {
            items.append("卡顿：低电量模式开着，会限性能、可能降刷新率。"
                         + "优化：感觉卡先关低电量模式再试。")
        } else {
            items.append("卡顿：没看到明显卡顿源（安装校验/索引/内存压力/负载都正常）。"
                         + "若仍卡：先重启一次，还卡把本报告发给帮你的人。")
        }

        // 2) swap（硬盘当内存）
        let swapTotal = firstNumber(pattern: "total = ([0-9.]+)M", in: raw)
        let swapUsed = firstNumber(pattern: "used = ([0-9.]+)M", in: raw) ?? 0
        if let total = swapTotal, total <= 0 {
            items.append("swap：还没启用（total=0），内存满时应用可能被杀。"
                         + "优化：开启动态 swap（上限 32GiB 按需增长），"
                         + "跑 sheng-tools 里的 swap 开启项。")
        } else if swapUsed >= 1024 {
            items.append("swap：已用约 \(Int(swapUsed))MB，内存不够在用硬盘当内存，"
                         + "所以卡。优化：关掉不用了的应用，或重启一次。")
        } else if swapTotal != nil {
            items.append("swap：已启用、已用约 \(Int(swapUsed))MB，动态管理正常，不用动。")
        } else {
            items.append("swap：读不到 swap 数据，无法判断。把本报告发给帮你的人看。")
        }

        // 3) PD 充电
        let mv = firstNumber(pattern: "mv=([0-9.]+)", in: raw)
        let ma = firstNumber(pattern: "ma=([0-9.]+)", in: raw)
        let charging = raw.contains("AC Power") || raw.contains("on=1")
            || raw.contains("charging")
        if let mv, mv >= 9000 {
            items.append("PD 充电：快充已谈上（\(Int(mv))mV"
                         + (ma.map { "/\(Int($0))mA" } ?? "") + "），充电正常。")
        } else if let mv, mv >= 4000, charging {
            items.append("PD 充电：⚠️ 没谈上快充，现在约 \(Int(mv))mV 慢充。"
                         + "优化排查：拔线等 10 秒翻面重插，原装 120W 头+原装线直连；"
                         + "还不行带本报告和 log-power=1 日志报上游，不要乱改充电参数。")
        } else if mv != nil, !charging {
            items.append("PD 充电：当前没在充电，判断不了 PD。"
                         + "插上原装 PD 充电头再点一次诊断。")
        } else {
            items.append("PD 充电：读不到充电遥测，无法判断是否谈上 PD。"
                         + "充电慢的话先换原装头+原装线直连试，不要乱改充电参数。")
        }

        // 4) 刷新率
        let rate = firstNumber(pattern: "刷新率偏好[:：]\\s*([0-9.]+)Hz",
                               in: raw)
        if let rate, rate >= 120 {
            items.append("刷新率：120Hz 已是本机最高档（面板上限 120），不用动。"
                         + "144Hz 是别的平板规格，本机硬超会花屏，不做。")
        } else if let rate {
            items.append("刷新率：现在 \(Int(rate))Hz 是省电档。"
                         + "优化：想最流畅切回 120Hz（平板助手点「刷新率」）。")
        } else {
            items.append("刷新率：读不到偏好，按默认 120Hz 锁定理解；"
                         + "觉得不流畅先关低电量模式。")
        }

        // 5) 远程
        if raw.contains("一键远程: enabled=1")
            || raw.contains("一键远程: enabled=true")
            || raw.contains("一键远程: enabled=yes") {
            items.append("远程：一键远程开着。确认只用自己的 Tailscale/账号连接，"
                         + "用完记得关；USB 串口是另一种连接，只看状态不暴露网络。")
        } else if raw.contains("一键远程") {
            items.append("远程：一键远程没开（默认关是安全的）。"
                         + "需要远程时再开，用完关掉；也可以用 USB 串口连接。")
        } else {
            items.append("远程：读不到一键远程状态。默认应为关闭，"
                         + "不确定就到平板助手里看一眼开关。")
        }
        return items
    }

    /// 状态：优先打开状态小助手；没装就先用大字体报电量。
    private func openStatusMonitor() {
        if let url = findTool(["状态小助手.app", "StatusMonitor.app",
                               "status-monitor/状态小助手.app"]) {
            launch(url, displayName: "状态小助手",
                   doneMessage: "状态小助手在菜单栏右上角，点它看电量和温度。")
            return
        }
        runCommand("/usr/bin/pmset", ["-g", "batt"]) { [weak self] output, _ in
            let percent = Self.firstPercent(in: output)
            if let percent {
                self?.say("电量 \(percent)%。（没找到状态小助手，"
                          + "把它放到 ~/sheng-tools 后这里能打开它）")
            } else {
                self?.say("没找到状态小助手，电量也读不到。"
                          + "请把状态小助手放到 ~/sheng-tools 文件夹里。")
            }
        }
    }

    private static func firstPercent(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "([0-9]+)%"),
              let match = regex.firstMatch(in: text,
                                           range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    /// 锁屏：点两次确认。优先 CGSession 真正锁到登录界面；
    /// 它不存在或退出码非 0（没锁成）就退回 pmset displaysleepnow
    /// 熄屏。结果按退出码如实报告：没锁成绝不说「已锁屏」，
    /// 熄屏也明说只是熄屏、是否要输密码看系统设置。
    private func lockScreen() {
        guard confirmOrArm("lock", hint: "再点一次「🔒 锁屏」确认锁屏（5 秒内）。") else {
            return
        }
        say("正在锁屏…")
        let cgSession = "/System/Library/CoreServices/Menu Extras/User.menu"
            + "/Contents/Resources/CGSession"
        let fallbackToSleep: () -> Void = { [weak self] in
            guard let self else { return }
            self.runCommand("/usr/bin/pmset", ["displaysleepnow"]) { _, status in
                if status == 0 {
                    self.say("已熄屏（这不一定是锁屏：唤醒后要不要输密码，"
                             + "看系统设置里「需要密码」的设置）。")
                } else {
                    self.say("锁屏失败，屏幕也没熄。请用苹果菜单 →「锁定屏幕」。")
                }
            }
        }
        if FileManager.default.isExecutableFile(atPath: cgSession) {
            runCommand(cgSession, ["-suspend"]) { [weak self] _, status in
                guard let self else { return }
                if status == 0 {
                    self.say("已锁屏。")
                } else {
                    fallbackToSleep()
                }
            }
        } else {
            fallbackToSleep()
        }
    }

    /// 亮度：macOS 没有公开的调亮度接口给普通程序（OPPO 的做法依赖其
    /// 驱动，不能移植），所以先大字体提示，再点一次打开显示设置去拖滑杆。
    private func brightnessHint() {
        guard confirmOrArm("brightness",
                           hint: "调亮度：再点一次「☀ 亮度」打开显示设置，拖「亮度」滑杆。") else {
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.displays") {
            NSWorkspace.shared.open(url)
            say("已打开显示设置，拖「亮度」滑杆调亮度。")
        } else {
            say("请打开系统设置 → 显示器，拖「亮度」滑杆调亮度。")
        }
    }
}

// MARK: - 入口

// 单实例：已经有一个在跑就退出，避免两个胶囊叠在一起。
// 竞态处理：两个实例几乎同时启动时都会看到对方，旧写法 count>1
// 会双双退出。这里以 pid 最小者为准：有比自己 pid 更小的实例就
// 退出（它留下），自己最小就留下（对方会退出），不会双双退出。
// 退出前若已有实例不是刚启动的竞态双胞胎（启动超过 2 秒），
// 发 show 通知让它把胶囊展开——重复双击打开 = 找回胶囊。
// 不激活已有实例：accessory 胶囊抢前台会打断正在打字的窗口。
let myPID = ProcessInfo.processInfo.processIdentifier
let others = NSRunningApplication.runningApplications(withBundleIdentifier: kBundleID)
    .filter { $0.processIdentifier != myPID }
if let existing = others.min(by: { $0.processIdentifier < $1.processIdentifier }),
   existing.processIdentifier < myPID {
    if let launched = existing.launchDate, Date().timeIntervalSince(launched) > 2 {
        postDistributed(kCapsuleShowNotification)
    }
    exit(0)
}

NSSetUncaughtExceptionHandler { exception in
    NSLog("ControlCapsule uncaught exception: \(exception)")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // 不占 Dock、不抢前台
let controller = CapsuleController()
app.delegate = controller
app.run()
