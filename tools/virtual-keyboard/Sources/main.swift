// SPDX-License-Identifier: BSD-2-Clause-Patent
//
// ShengVirtualKeyboard — 大按钮悬浮虚拟键盘（sheng / 小米平板 6S Pro，macOS）
//
// 设计来源与借鉴（见 ../LICENSE-NOTICE.md）：
//   GuangYiDing/OPPO-Pad-Mini-macOS-Release（BSD-2-Clause-Patent）的
//   OPDTouchControl 虚拟键盘是“用户层 App”方案：非激活 NSPanel 悬浮窗 +
//   CGEvent postToPid 发键（TouchEnhancements/KeySender.swift）、
//   canBecomeKey=false 永不抢焦点（Keyboard/OPDKeyboardPanel.swift 的
//   OPDNonActivatingPanel）。本文件借鉴这两个思路重新实现一个极简版，
//   不复制其代码，不依赖其 HID 桥 / 焦点监控 / IPC / 私有 API。
//
// 防御性设计（针对“OPPO 方案有 bug、具体未知”）：
//   1. 不装任何事件拦截（无 CGEventTap / 全局监听）：物理键盘完全不受影响，
//      本程序崩了也不会把系统输入带崩。
//   2. 面板永不成为 key/main window：不抢焦点，也就不会和目标 App 抢焦点死循环。
//   3. “收起/关闭”按钮永远在顶栏最右、最大、最显眼；关闭后菜单栏还有
//      “键盘”入口可以重新打开；收起后屏幕角落有大按钮可点回来。
//   4. 修饰键（Shift/Ctrl/Cmd/Alt）都是一次性的：按完一个键自动松开，
//      10 秒不用也自动松开，不会卡住修饰键。
//   5. 长按重复（退格）有次数上限，松手/收起/关闭立即停。
//   6. 只往“当前最前面的 App”发键；目标不明确时宁可不发并在状态栏说明，
//      绝不往后台 App 乱打字。密码框（安全输入）时不发键并说明。
//   7. 崩溃自恢复靠 LaunchAgent KeepAlive(SuccessfulExit=false)+节流
//      （见 ../install-launch-agent.sh）；手动退出（正常退出）不会被拉起。
//   8. 单实例：重复打开不会出现两个键盘打架。
//   9. 窗口位置每次显示都夹回屏幕内，换分辨率/旋转后不会丢到屏幕外。
//  10. 终端快捷键栏（^C/^D/^L/^R/Home/End/Tab/Esc）与编辑快捷键栏
//      （复制/粘贴/剪切/全选/撤销）：借鉴 OPPO OPDTouchControl 悬浮
//      迷你键盘“常用组合键做成大按钮、不用先按修饰键”的交互思路重写，
//      不用其 SM8845P 驱动耦合的键盘/旋屏/锁屏实现。快捷栏按键带固定
//      修饰键（Ctrl/Cmd），不吃掉用户已点亮的一次性修饰键。
//  11. 停靠/悬浮两形态（借鉴 iPadOS 键盘停靠底部与悬浮小键盘两种形态）：
//      停靠 = 贴屏幕底部、占满可见宽度、不可拖动；悬浮 = 可拖动小窗。
//      两种形态下“✕ 关闭”都在顶栏最右、永远可用，面板永不抢焦点。
//  13. 继续缩小（fix2）：最大档就是旧最小档 785 宽，默认约 650 宽，
//      「变小」在 1.00/0.90/0.83/0.80/0.70 五档循环，字号有 13 下限
//      保证可读；旧版存的大小倍率一次性迁移到新默认，不再回到旧大尺寸。
//  12. 与控制胶囊互通显隐（DistributedNotificationCenter，通知名见下
//      常量）：收起小按钮固定在屏幕右下角，胶囊的小按钮在左下角，
//      两者永不重叠；键盘显示时胶囊自动收起为小按钮，键盘收起后
//      胶囊恢复到被自动收起前的样子。胶囊的「键盘开关」只发
//      toggle 通知切换显隐，不再杀本进程。
//
// 中文输入不在本程序里做：按键发给当前 App，由系统拼音或鼠须管（Rime）
// 组合出候选词，候选条出现在光标附近；键盘上的“选1…选5/翻页”大按钮
// 只是替你按数字键/翻页键。详见 ../README.md。

import AppKit
import Carbon

// MARK: - 常量

private let kBundleID = "org.unixnu.sheng-virtual-keyboard"

// MARK: - 与控制胶囊互通的分布式通知
// 状态通知（本程序发出，胶囊监听）：shown=键盘本体显示，hidden=收起/关闭。
// 命令通知（胶囊发出，本程序监听）：toggle=切换显隐，show/hide=显式显/隐，
// query=询问当前状态（本程序回 shown/hidden）。capsule.* 同理反向。
// 双方都是 accessory 程序、几乎从不成为 active，NSApplication 会自动
// 挂起分布式通知投递，所以监听必须用 .deliverImmediately、发送也带
// deliverImmediately: true，否则通知会被攒着不送。
private let kKeyboardShownNotification =
    Notification.Name("org.unixnu.sheng.keyboard.shown")
private let kKeyboardHiddenNotification =
    Notification.Name("org.unixnu.sheng.keyboard.hidden")
private let kKeyboardToggleNotification =
    Notification.Name("org.unixnu.sheng.keyboard.toggle")
private let kKeyboardShowNotification =
    Notification.Name("org.unixnu.sheng.keyboard.show")
private let kKeyboardHideNotification =
    Notification.Name("org.unixnu.sheng.keyboard.hide")
private let kKeyboardQueryNotification =
    Notification.Name("org.unixnu.sheng.keyboard.query")
private let kCapsuleShownNotification =
    Notification.Name("org.unixnu.sheng.capsule.shown")
private let kCapsuleHiddenNotification =
    Notification.Name("org.unixnu.sheng.capsule.hidden")
private let kCapsuleQueryNotification =
    Notification.Name("org.unixnu.sheng.capsule.query")

private func postDistributed(_ name: Notification.Name) {
    DistributedNotificationCenter.default().postNotificationName(
        name, object: kBundleID, userInfo: nil, deliverImmediately: true)
}

/// 合成事件标记（借鉴 OPPO KeySender 的 eventSourceUserData 打标做法），
/// 方便将来排查“这个按键是不是虚拟键盘发的”。
private let kSyntheticEventTag: Int64 = 0x53484B42 // "SHKB"

// MARK: - 永不抢焦点的悬浮面板（借鉴 OPDNonActivatingPanel 的思路）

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
    // 所有桌面空间 + 全屏 App 上都能显示；不参与窗口循环，避免抢焦点。
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    return panel
}

// MARK: - 大按钮

final class BigKeyButton: NSButton {
    var onPress: (() -> Void)?
    /// 是否支持长按重复（只有退格开）。
    var repeatable = false
    private var repeatTimer: Timer?
    private var repeatCount = 0
    /// 长按重复硬上限：防止触控卡住时无限删字。
    private let maxRepeats = 120

    func style(background: NSColor, foreground: NSColor, fontSize: CGFloat) {
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 0, alpha: 0.25).cgColor
        let buttonFont = NSFont.boldSystemFont(ofSize: fontSize)
        font = buttonFont
        contentTintColor = foreground
        // 用 attributedTitle 锁定字色/字号/居中，避免深浅色模式下字看不清。
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: buttonFont,
            .foregroundColor: foreground,
            .paragraphStyle: paragraph,
        ])
        setButtonType(.momentaryPushIn)
    }

    func setBackground(_ color: NSColor) {
        layer?.backgroundColor = color.cgColor
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        repeatCount = 0
    }

    override func mouseDown(with event: NSEvent) {
        // 按下立刻发键（触控打字要跟手），不走 NSButton 的抬起触发。
        isHighlighted = true
        onPress?()
        if repeatable {
            stopRepeat()
            // 先等 0.45 秒再开始重复，之后每 0.09 秒一次；common 模式保证
            // 在下面的事件跟踪循环里也能触发。
            let timer = Timer(timeInterval: 0.09, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.repeatCount += 1
                if self.repeatCount > self.maxRepeats {
                    self.stopRepeat()
                    return
                }
                self.onPress?()
            }
            timer.fireDate = Date(timeIntervalSinceNow: 0.45)
            RunLoop.main.add(timer, forMode: .common)
            repeatTimer = timer
        }
        // 跟踪到抬手为止；手指滑出按钮再抬手也能正确结束，不会卡住。
        let deadline = Date(timeIntervalSinceNow: 3)
        while Date() < deadline, NSEvent.pressedMouseButtons != 0,
              let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged],
                                           until: deadline, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp { break }
        }
        stopRepeat()
        isHighlighted = false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopRepeat() }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// 把窗口钳制到可见区内。窗口比可见区还大时优先保住右上角
/// （「✕ 关闭」在顶栏最右）：右边缘和上边缘贴齐可见区，
/// 关闭按钮永远点得到。拖拽、旋转、改分辨率后都走这里。
func clampWindowToVisible(_ window: NSWindow) {
    guard let screen = window.screen ?? NSScreen.main else { return }
    let v = screen.visibleFrame
    let f = window.frame
    var origin = f.origin
    if f.width <= v.width {
        origin.x = min(max(origin.x, v.minX), v.maxX - f.width)
    } else {
        origin.x = v.maxX - f.width   // 太宽：保右边缘（关闭按钮）
    }
    if f.height <= v.height {
        origin.y = min(max(origin.y, v.minY), v.maxY - f.height)
    } else {
        origin.y = v.maxY - f.height  // 太高：保上边缘（顶栏）
    }
    window.setFrameOrigin(origin)
}

// MARK: - 可拖拽顶栏（只有顶栏空白处能拖，键不会被拖动误触）

final class DragBarView: NSView {
    var titleText: String = ""
    /// 停靠形态下关掉拖动（键盘贴死底部，拖不动也不会被误拖走）。
    var draggable = true
    private var dragOffset: NSPoint = .zero

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 15),
            .foregroundColor: NSColor.labelColor,
        ]
        let text = titleText as NSString
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: 14, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        guard draggable, let window else { return }
        let mouse = NSEvent.mouseLocation
        dragOffset = NSPoint(x: mouse.x - window.frame.origin.x,
                             y: mouse.y - window.frame.origin.y)
    }

    override func mouseDragged(with event: NSEvent) {
        guard draggable, let window else { return }
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: mouse.x - dragOffset.x,
                                      y: mouse.y - dragOffset.y))
        // 拖的过程中就钳制，键盘（含右上角关闭按钮）拖不出屏幕。
        clampWindowToVisible(window)
    }

    override func mouseUp(with event: NSEvent) {
        // 松手再钳一次，兜底任何拖拽中的位置漂移。
        if draggable, let window { clampWindowToVisible(window) }
        super.mouseUp(with: event)
    }
}

// MARK: - 键位定义（ANSI 键码）

private struct KeyDef {
    let label: String
    let code: CGKeyCode?      // nil = 功能键，看 action
    var units: Double = 1     // 宽度（1 = 一个标准键宽）
    var action: String? = nil // shift/ctrl/cmd/alt/ime/minimize/close/size/ax
    var repeatable = false
    var extraFlags: CGEventFlags = []
}

private let keyRows: [[KeyDef]] = [
    // 数字行（拼音选词也用这排数字）
    [KeyDef(label: "1", code: 18), KeyDef(label: "2", code: 19),
     KeyDef(label: "3", code: 20), KeyDef(label: "4", code: 21),
     KeyDef(label: "5", code: 23), KeyDef(label: "6", code: 22),
     KeyDef(label: "7", code: 26), KeyDef(label: "8", code: 28),
     KeyDef(label: "9", code: 25), KeyDef(label: "0", code: 29),
     KeyDef(label: "-", code: 27), KeyDef(label: "=", code: 24),
     KeyDef(label: "⌫ 删除", code: 51, units: 2, repeatable: true)],
    [KeyDef(label: "Q", code: 12), KeyDef(label: "W", code: 13),
     KeyDef(label: "E", code: 14), KeyDef(label: "R", code: 15),
     KeyDef(label: "T", code: 17), KeyDef(label: "Y", code: 16),
     KeyDef(label: "U", code: 32), KeyDef(label: "I", code: 34),
     KeyDef(label: "O", code: 31), KeyDef(label: "P", code: 35),
     KeyDef(label: "[", code: 33), KeyDef(label: "]", code: 30),
     KeyDef(label: "\\", code: 42)],
    [KeyDef(label: "A", code: 0), KeyDef(label: "S", code: 1),
     KeyDef(label: "D", code: 2), KeyDef(label: "F", code: 3),
     KeyDef(label: "G", code: 5), KeyDef(label: "H", code: 4),
     KeyDef(label: "J", code: 38), KeyDef(label: "K", code: 40),
     KeyDef(label: "L", code: 37), KeyDef(label: ";", code: 41),
     KeyDef(label: "'", code: 39),
     KeyDef(label: "⏎ 回车", code: 36, units: 2)],
    [KeyDef(label: "⇧ 大写/符号", code: nil, units: 2, action: "shift"),
     KeyDef(label: "Z", code: 6), KeyDef(label: "X", code: 7),
     KeyDef(label: "C", code: 8), KeyDef(label: "V", code: 9),
     KeyDef(label: "B", code: 11), KeyDef(label: "N", code: 45),
     KeyDef(label: "M", code: 46), KeyDef(label: ",", code: 43),
     KeyDef(label: ".", code: 47), KeyDef(label: "/", code: 44),
     KeyDef(label: "⇧", code: nil, units: 1, action: "shift")],
    [KeyDef(label: "中 / 英", code: nil, units: 1.6, action: "ime"),
     KeyDef(label: "⌘", code: nil, units: 1.1, action: "cmd"),
     KeyDef(label: "⌥", code: nil, units: 1.1, action: "alt"),
     KeyDef(label: "⌃", code: nil, units: 1.1, action: "ctrl"),
     KeyDef(label: "空格（选第一个词）", code: 49, units: 5.1),
     KeyDef(label: "←", code: 123), KeyDef(label: "→", code: 124),
     KeyDef(label: "↑", code: 126), KeyDef(label: "↓", code: 125)],
]

/// 快捷键栏的一颗键：键码 + 固定修饰键（不依赖一次性修饰键状态）。
private struct ShortcutDef {
    let label: String
    let code: CGKeyCode
    let flags: CGEventFlags
}

/// 编辑快捷键栏：复制/粘贴/剪切/全选/撤销，都是 Cmd+字母，一点到位。
private let editShortcuts: [ShortcutDef] = [
    ShortcutDef(label: "复制 ⌘C", code: 8, flags: .maskCommand),
    ShortcutDef(label: "粘贴 ⌘V", code: 9, flags: .maskCommand),
    ShortcutDef(label: "剪切 ⌘X", code: 7, flags: .maskCommand),
    ShortcutDef(label: "全选 ⌘A", code: 0, flags: .maskCommand),
    ShortcutDef(label: "撤销 ⌘Z", code: 6, flags: .maskCommand),
]

/// 终端快捷键栏（借鉴 OPPO 悬浮迷你键盘的终端键思路）：标签带大白话用途。
/// ^C 停下正在跑的命令、^D 结束输入、^L 清屏、^R 找以前敲过的命令。
private let terminalShortcuts: [ShortcutDef] = [
    ShortcutDef(label: "^C 停下", code: 8, flags: .maskControl),
    ShortcutDef(label: "^D 结束", code: 2, flags: .maskControl),
    ShortcutDef(label: "^L 清屏", code: 37, flags: .maskControl),
    ShortcutDef(label: "^R 找历史", code: 15, flags: .maskControl),
    ShortcutDef(label: "Home 行首", code: 115, flags: []),
    ShortcutDef(label: "End 行尾", code: 119, flags: []),
    ShortcutDef(label: "Tab 补全", code: 48, flags: []),
    ShortcutDef(label: "Esc 取消", code: 53, flags: []),
]

// MARK: - 输入法切换（公开 Carbon TIS API，不模拟快捷键）

private func tisString(_ source: TISInputSource, _ key: CFString) -> String? {
    guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
}

private func currentInputSourceName() -> String {
    guard let unmanaged = TISCopyCurrentKeyboardInputSource() else { return "未知" }
    let source = unmanaged.takeRetainedValue()
    return tisString(source, kTISPropertyLocalizedName) ?? "未知"
}

private func isChineseSource(_ source: TISInputSource) -> Bool {
    let id = (tisString(source, kTISPropertyInputSourceID) ?? "").lowercased()
    let name = (tisString(source, kTISPropertyLocalizedName) ?? "").lowercased()
    let hints = ["scim", "pinyin", "rime", "squirrel", "shuangpin", "wubi",
                 "拼音", "鼠须管", "双拼", "五笔", "简体"]
    return hints.contains { id.contains($0) || name.contains($0) }
}

/// 在“中文输入法”和“英文键盘”之间切换。找不到中文输入法时返回 false，
/// 由调用方在状态栏用大白话提示去系统设置里添加。
private func toggleChineseEnglish() -> Bool {
    guard let unmanaged = TISCreateInputSourceList(nil, false) else { return false }
    let list = (unmanaged.takeRetainedValue() as? [TISInputSource]) ?? []
    let selectable = list.filter { source in
        guard tisString(source, kTISPropertyInputSourceCategory)
                == (kTISCategoryKeyboardInputSource as String) else { return false }
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsSelectCapable)
        else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue())
    }
    guard let currentUnmanaged = TISCopyCurrentKeyboardInputSource() else { return false }
    let current = currentUnmanaged.takeRetainedValue()
    let currentIsChinese = isChineseSource(current)
    // 当前是中文 -> 切到第一个英文键盘；当前是英文 -> 切到第一个中文输入法。
    let target = selectable.first { isChineseSource($0) != currentIsChinese }
    guard let target else { return false }
    return TISSelectInputSource(target) == noErr
}

// MARK: - 主控制器

final class KeyboardController: NSObject, NSApplicationDelegate {
    private var panel: NonActivatingPanel!
    private var orbPanel: NonActivatingPanel!
    private var statusItem: NSStatusItem!
    private var statusLabel: NSTextField!
    private var modifierButtons: [String: [BigKeyButton]] = [:]  // 一个修饰键可有多个按钮（左右 Shift）

    /// 用户意图：键盘应该显示吗。健康检查只按这个恢复显示，绝不自己抢焦点。
    private var shouldShowKeyboard = true
    /// 一次性修饰键状态。
    private var oneShot: Set<String> = []
    private var oneShotExpiry: Timer?
    /// 一次性修饰键的截止时间。定时器之外，2 秒健康检查也会按
    /// 它兜底清理：定时器在事件跟踪/系统休眠等情况下没准时
    /// 触发时，修饰键也不会一直卡着。
    private var oneShotDeadline: Date?
    /// 键盘大小档位（fix2 继续缩小）：最大档 = 旧最小档 785 宽，
    /// 默认 0.83 档约 650 宽（785×0.83≈652）。点「变小」按
    /// 1.00→0.90→0.83→0.80→0.70→1.00 循环，记住上次选择。
    static let scaleSteps: [CGFloat] = [0.70, 0.80, 0.83, 0.90, 1.00]
    static let defaultScale: CGFloat = 0.83
    static let maxKeyboardWidth: CGFloat = 785
    private var scale: CGFloat {
        get {
            let v = CGFloat(UserDefaults.standard.double(forKey: "scale"))
            guard v > 0 else { return Self.defaultScale }
            return Self.snapScale(v)
        }
        set { UserDefaults.standard.set(Double(Self.snapScale(newValue)), forKey: "scale") }
    }

    /// 旧存值钳制 + 吸附：旧版 1.00~1.08（更早还有 1.18）一律钳到
    /// 新上限 1.00（即 785 宽），低于下限钳到 0.70，非档位值吸附到
    /// 最近一档。任何路径都不会再回到旧大尺寸。
    static func snapScale(_ v: CGFloat) -> CGFloat {
        let clamped = min(max(v, scaleSteps.first ?? 0.70),
                          scaleSteps.last ?? 1.00)
        return scaleSteps.min(by: { abs($0 - clamped) < abs($1 - clamped) })
            ?? defaultScale
    }

    /// 一次性迁移：旧版存的 1.00 是旧默认/旧最小，若直接沿用会变成
    /// 新最大档常驻，和「默认更小」相悖。没迁移过就落到新默认
    /// 约 650 宽并写标记；迁移后尊重用户自己选的档位，不再重置。
    private func migrateScaleIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "scaleV2Migrated") else { return }
        defaults.set(Double(Self.defaultScale), forKey: "scale")
        defaults.set(true, forKey: "scaleV2Migrated")
    }
    /// 停靠（true，贴底部占满宽度）/ 悬浮（false，可拖动），记住上次选择。
    private var docked: Bool {
        get { UserDefaults.standard.bool(forKey: "docked") }
        set { UserDefaults.standard.set(newValue, forKey: "docked") }
    }
    /// 切到停靠前悬浮窗的位置，切回来时放回原处。
    private var floatingOrigin: NSPoint?
    private var pollTimer: Timer?
    private var lastStatusText = ""
    /// 最近一次“最前面”的非本程序 App，仅用于状态显示；发键时重新确认。
    private var lastTargetName = ""
    /// 胶囊当前是否展开（听 capsule.shown/hidden 更新）。小按钮位置已
    /// 左右错开，这里只记录状态、不据此收起键盘：胶囊展开时用户可能
    /// 正要按它的「键盘开关」，把键盘收掉反而碍事。
    private var capsuleExpanded = false

    // MARK: 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        migrateScaleIfNeeded() // 旧大小倍率迁移到新默认约 650 宽（只做一次）
        buildStatusItem()
        buildOrb()
        buildKeyboard()
        registerDistributedObservers() // 先监听再显示，shown 通知不漏发
        // 双键盘都开时 setup 写 startMinimized：开机先收成右下角小按钮，
        // 不与系统键盘同时展开叠屏；点小按钮/胶囊开关展开。
        if UserDefaults.standard.bool(forKey: "startMinimized") {
            minimizeKeyboard()
        } else {
            showKeyboard()
        }
        postDistributed(kCapsuleQueryNotification) // 问胶囊当前显隐
        startPolling()
        // 屏幕变化（旋转/改分辨率）后把窗口夹回屏幕内。
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // 没授权时先说清楚，并弹一次系统授权框（只在启动时弹，不循环弹）。
        if !AXIsProcessTrusted() {
            requestAccessibility()
        }
        refreshStatus(force: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
        oneShotExpiry?.invalidate()
    }

    @objc private func screenChanged() {
        if docked {
            // 停靠宽度跟着屏幕走（旋转/改分辨率后重新贴满底部）。
            buildKeyboard()
            if shouldShowKeyboard { showKeyboard() }
        } else if let v = NSScreen.main?.visibleFrame,
                  panel.frame.width > v.width || panel.frame.height > v.height {
            // 旋转/改分辨率后键盘比屏幕还大（关闭按钮会出屏）：
            // 按新屏幕尺寸重建缩小，再钳制到可见区。
            buildKeyboard()
            if shouldShowKeyboard { showKeyboard() }
        } else {
            clampToScreen(panel)
        }
        positionOrb() // 旋转/改分辨率后小按钮回到右下角，不与胶囊（左下）重叠
    }

    // MARK: 菜单栏入口（关闭键盘后永远能从这里找回）

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 固定 autosaveName：菜单栏位置被系统记住，重复启动不堆重复图标。
        statusItem.autosaveName = "org.unixnu.sheng-virtual-keyboard.statusItem"
        statusItem.button?.title = "键盘"
        statusItem.button?.font = NSFont.boldSystemFont(ofSize: 14)
        let menu = NSMenu()
        menu.addItem(withTitle: "显示键盘", action: #selector(menuShow), keyEquivalent: "")
        menu.addItem(withTitle: "收起键盘", action: #selector(menuHide), keyEquivalent: "")
        menu.addItem(withTitle: "切换停靠 / 悬浮", action: #selector(menuToggleDock),
                     keyEquivalent: "")
        menu.addItem(withTitle: "键盘变小一档（最小后再点回最大）",
                     action: #selector(menuCycleSize), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "打开辅助功能设置（授权）",
                     action: #selector(menuOpenAccessibility), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出虚拟键盘", action: #selector(menuQuit), keyEquivalent: "")
        for item in menu.items { item.target = self }
        statusItem.menu = menu
    }

    @objc private func menuShow() { showKeyboard() }
    @objc private func menuHide() { minimizeKeyboard() }
    @objc private func menuToggleDock() { toggleDock() }
    @objc private func menuCycleSize() { toggleSize() }
    @objc private func menuOpenAccessibility() { openAccessibilitySettings() }
    @objc private func menuQuit() { NSApp.terminate(nil) } // 正常退出，LaunchAgent 不会拉起

    // MARK: 收起后的小按钮（屏幕右下角大按钮，点它键盘回来）

    // 尺寸一路等比缩小：物理系数 294/344≈0.855 后又调小约 10% 到
    // 785 宽；fix2 再继续缩小，785 成为最大档、默认约 650 宽。
    // 收起小按钮同步缩小到 88×44，字号 16 仍可读、高度够点。
    private func buildOrb() {
        orbPanel = makePanel(size: NSSize(width: 88, height: 44))
        let button = BigKeyButton(frame: NSRect(x: 0, y: 0, width: 88, height: 44))
        button.title = "⌨ 键盘"
        button.style(background: NSColor.systemBlue, foreground: .white, fontSize: 16)
        button.onPress = { [weak self] in self?.showKeyboard() }
        orbPanel.contentView = button
        positionOrb()
    }

    /// 收起小按钮的固定位置：可见区右下角（88x44，右边距/下边距 16）。
    /// 胶囊的小按钮固定在左下角（x = v.minX + 16），两者永不重叠。
    /// 小按钮不可拖动，每次收起/屏幕变化都回到这里，保证错开不漂移。
    private func positionOrb() {
        guard let orbPanel, let screen = NSScreen.main else { return }
        let v = screen.visibleFrame
        orbPanel.setFrameOrigin(NSPoint(x: v.maxX - 104, y: v.minY + 16))
    }

    // MARK: 键盘本体

    private func buildKeyboard() {
        let s = scale
        // 宽度上限就是旧最小档 785（新最大档），默认 0.83 档约 652 宽；
        // 窄屏/竖屏时再按屏幕宽度缩小，保证关闭按钮在屏内。
        // 停靠形态同样受 785 上限约束：贴底部居中，不再占满整屏宽度，
        // 否则停靠一下就回到旧大尺寸，和继续缩小相悖。
        let visible = NSScreen.main?.visibleFrame
        let screenWidth = visible?.width ?? 1200
        let width = min(Self.maxKeyboardWidth * s, screenWidth - 16)
        // 字号随档位缩小但有 13 下限：最小档（约 550 宽）也读得清。
        let keyFont = max(13, min(20, 20 * s + 2))
        let longKeyFont = max(13, min(15, 15 * s + 2))
        let barFont = max(13, min(16, 16 * s + 1))
        let unit = width / 14.0            // 每行约 14 个键宽
        let gap: CGFloat = 5
        let topBarHeight: CGFloat = 45
        let statusHeight: CGFloat = 31
        // 高度先按倍率算；超过可见高度（横屏矮屏/大倍率）就等比
        // 缩小可变部分，保证顶栏和关闭按钮一定在屏幕内。
        func layoutHeight(_ scale: CGFloat) -> CGFloat {
            let keyH: CGFloat = 48 * scale
            let candH: CGFloat = 43 * scale
            let shortH: CGFloat = 41 * scale
            return topBarHeight + statusHeight + candH
                + (shortH + gap) * 2
                + CGFloat(keyRows.count) * (keyH + gap) + gap * 3
        }
        // 高度跟随缩小，但不低于 0.78 档的高度：最小档键高仍约 37，
        // 手指点得准，不会为了变小把键压成一条缝。
        var fitScale = max(s, 0.78)
        if let visibleHeight = visible?.height {
            var guardCount = 0
            while layoutHeight(fitScale) > visibleHeight, guardCount < 4 {
                fitScale *= visibleHeight / layoutHeight(fitScale)
                guardCount += 1
            }
        }
        let keyHeight: CGFloat = 48 * fitScale
        let candidateHeight: CGFloat = 43 * fitScale
        let shortcutHeight: CGFloat = 41 * fitScale   // 编辑栏、终端栏各一行
        let height = layoutHeight(fitScale)

        let oldOrigin = panel?.frame.origin
        panel?.orderOut(nil)
        panel = makePanel(size: NSSize(width: width, height: height))
        modifierButtons = [:]

        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let backdrop = NSVisualEffectView(frame: root.bounds)
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = docked ? 0 : 18
        backdrop.layer?.masksToBounds = true
        root.addSubview(backdrop)

        // —— 顶栏：左边拖拽区，右边永远是 停靠/悬浮、大/小、收起、关闭 ——
        // 关闭按钮在最右、最大、红色，两种形态下位置不变、永远可用。
        let topY = height - topBarHeight
        let dragBar = DragBarView(frame: NSRect(x: 0, y: topY, width: width, height: topBarHeight))
        dragBar.titleText = docked ? "虚拟键盘（已停靠底部）"
            : (width < 620 ? "键盘（拖这里）" : "虚拟键盘（按住这里拖动）")
        dragBar.draggable = !docked
        root.addSubview(dragBar)

        // 顶栏按钮随档位收窄（下限 0.82 倍），最小档也给拖动标题留位置；
        // 高度保持 44 好点，字号走 barFont（下限 13）。
        let topFactor = max(0.82, s)
        let closeW: CGFloat = 113 * topFactor, minW: CGFloat = 113 * topFactor
        let sizeW: CGFloat = 96 * topFactor, dockW: CGFloat = 113 * topFactor
        let btnH: CGFloat = 44 // 高44好点防误触（顶栏45内）
        let btnY = topY + (topBarHeight - btnH) / 2
        var rightEdge = width - 10
        func topButton(_ title: String, _ w: CGFloat, _ bg: NSColor, _ fg: NSColor,
                       _ fontSize: CGFloat) -> BigKeyButton {
            rightEdge -= w
            let btn = makeButton(title: title,
                                 frame: NSRect(x: rightEdge, y: btnY, width: w, height: btnH),
                                 background: bg, foreground: fg, fontSize: fontSize)
            rightEdge -= 10
            root.addSubview(btn)
            return btn
        }
        let closeBtn = topButton("✕ 关闭", closeW, .systemRed, .white, max(15, barFont + 2))
        closeBtn.onPress = { [weak self] in self?.closeKeyboard() }
        let minBtn = topButton("— 收起", minW, NSColor(white: 0.85, alpha: 1), .black, max(15, barFont + 2))
        minBtn.onPress = { [weak self] in self?.minimizeKeyboard() }
        // 按钮写明当前档位百分比；到最小档后标题变「变大」，点它回最大档。
        let sizeBtn = topButton(
            (s <= (Self.scaleSteps.first ?? 0.70) ? "变大 " : "变小 ")
                + "\(Int((s * 100).rounded()))%",
            sizeW, NSColor(white: 0.85, alpha: 1), .black, barFont)
        sizeBtn.onPress = { [weak self] in self?.toggleSize() }
        let dockBtn = topButton(docked ? "悬浮" : "停靠底部", dockW,
                                NSColor(white: 0.85, alpha: 1), .black, barFont)
        dockBtn.onPress = { [weak self] in self?.toggleDock() }

        // —— 状态栏：一行大白话（授权/输入法/目标 App）——
        statusLabel = NSTextField(labelWithString: "")
        statusLabel.frame = NSRect(x: 14, y: topY - statusHeight,
                                   width: width - 28, height: statusHeight)
        statusLabel.font = NSFont.systemFont(ofSize: barFont) // 下限 13
        statusLabel.textColor = .labelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(statusLabel)

        // —— 快捷键栏：编辑栏（紫）+ 终端栏（深灰），一点到位不用先按修饰键 ——
        // 快捷键带固定修饰键发送，不吃掉已点亮的一次性修饰键（见 sendKey）。
        var y = topY - statusHeight
        func shortcutRow(_ defs: [ShortcutDef], background: NSColor, fontSize: CGFloat) {
            y -= (shortcutHeight + gap)
            let cell = (width - gap * CGFloat(defs.count + 1)) / CGFloat(defs.count)
            for (index, def) in defs.enumerated() {
                let x = gap + CGFloat(index) * (cell + gap)
                let btn = makeButton(title: def.label,
                                     frame: NSRect(x: x, y: y, width: cell,
                                                   height: shortcutHeight),
                                     background: background, foreground: .white,
                                     fontSize: fontSize)
                let captured = def
                btn.onPress = { [weak self] in
                    self?.sendKey(captured.code, extraFlags: captured.flags,
                                  ignoreOneShot: true)
                }
                root.addSubview(btn)
            }
        }
        shortcutRow(editShortcuts, background: .systemIndigo, fontSize: barFont)
        shortcutRow(terminalShortcuts, background: NSColor(white: 0.25, alpha: 1),
                    fontSize: barFont)

        // —— 候选条：替你按选词数字键/翻页键（候选词本身在光标附近）——
        y -= candidateHeight
        let candidateDefs: [(String, CGKeyCode)] = [
            ("选 1", 18), ("选 2", 19), ("选 3", 20), ("选 4", 21), ("选 5", 23),
            ("◀ 上一页", 27), ("下一页 ▶", 24),
        ]
        let candUnit = (width - gap * CGFloat(candidateDefs.count + 1)) / CGFloat(candidateDefs.count)
        for (index, def) in candidateDefs.enumerated() {
            let x = gap + CGFloat(index) * (candUnit + gap)
            let btn = makeButton(title: def.0,
                                 frame: NSRect(x: x, y: y, width: candUnit, height: candidateHeight - gap),
                                 background: NSColor.systemTeal, foreground: .white, fontSize: barFont)
            let code = def.1
            btn.onPress = { [weak self] in self?.sendKey(code) }
            root.addSubview(btn)
        }

        // —— 按键行 ——
        for row in keyRows {
            y -= (keyHeight + gap)
            var x = gap
            for def in row {
                let w = unit * CGFloat(def.units) - gap
                let isModifier = ["shift", "ctrl", "cmd", "alt"].contains(def.action ?? "")
                let btn = makeButton(
                    title: def.label,
                    frame: NSRect(x: x, y: y, width: w, height: keyHeight),
                    background: isModifier || def.action == "ime"
                        ? NSColor(white: 0.82, alpha: 1) : .white,
                    foreground: .black,
                    fontSize: def.label.count > 3 ? longKeyFont : keyFont)
                btn.repeatable = def.repeatable
                let captured = def
                btn.onPress = { [weak self] in self?.handleKey(captured) }
                if let action = def.action, isModifier {
                    modifierButtons[action, default: []].append(btn)
                }
                root.addSubview(btn)
                x += unit * CGFloat(def.units)
            }
        }

        panel.contentView = root
        if docked, let screen = NSScreen.main {
            // 停靠：贴可见区域底部居中（宽度受 785 上限约束，不占满整屏）。
            let v = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: v.midX - width / 2, y: v.minY))
        } else if let floatingOrigin {
            panel.setFrameOrigin(floatingOrigin)
        } else if let oldOrigin {
            panel.setFrameOrigin(oldOrigin)
        } else if let screen = NSScreen.main {
            let v = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: v.midX - width / 2, y: v.minY + 12))
        }
        clampToScreen(panel)
        refreshModifierColors()   // 重建后已按下的修饰键继续亮着
        refreshStatus(force: true)
    }

    private func makeButton(title: String, frame: NSRect, background: NSColor,
                            foreground: NSColor, fontSize: CGFloat) -> BigKeyButton {
        let button = BigKeyButton(frame: frame)
        button.title = title
        // VoiceOver 朗读名：符号键换中文名，不念符号/emoji 名
        let spoken: [String: String] = [
            "⌫ 删除": "删除", "⏎ 回车": "回车", "⇧ 大写/符号": "大写或符号",
            "⇧": "大写或符号", "⌘": "Command", "⌥": "Option", "⌃": "Control",
            "←": "左方向键", "→": "右方向键", "↑": "上方向键", "↓": "下方向键",
            "✕ 关闭": "关闭键盘", "— 收起": "收起键盘",
            "◀ 上一页": "候选上一页", "下一页 ▶": "候选下一页",
        ]
        button.setAccessibilityLabel(spoken[title] ?? title)
        button.style(background: background, foreground: foreground, fontSize: fontSize)
        return button
    }

    // MARK: 显示 / 收起 / 关闭

    private func showKeyboard() {
        shouldShowKeyboard = true
        orbPanel.orderOut(nil)
        clampToScreen(panel)
        // orderFrontRegardless 只把窗口放到前面，不激活本程序、不抢焦点。
        panel.orderFrontRegardless()
        refreshStatus(force: true)
        // 通知胶囊自动收起为左下角小按钮，不和键盘抢底部空间。
        postDistributed(kKeyboardShownNotification)
    }

    private func minimizeKeyboard() {
        shouldShowKeyboard = false
        clearOneShot()
        panel.orderOut(nil)
        positionOrb() // 回到右下角，与胶囊小按钮（左下）错开
        orbPanel.orderFrontRegardless()
        postDistributed(kKeyboardHiddenNotification)
    }

    private func closeKeyboard() {
        // 真正关掉键盘窗口；菜单栏“键盘”还在，随时能重新打开。
        shouldShowKeyboard = false
        clearOneShot()
        panel.orderOut(nil)
        orbPanel.orderOut(nil)
        postDistributed(kKeyboardHiddenNotification)
    }

    // MARK: 分布式通知（胶囊的键盘开关 / 显隐互通）

    private var lastNotificationAt: [String: Date] = [:]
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
    private let kCapsuleBundleID = "local.sheng.control-capsule"

    private func registerDistributedObservers() {
        let center = DistributedNotificationCenter.default()
        let pairs: [(Notification.Name, Selector)] = [
            (kKeyboardToggleNotification, #selector(keyboardToggleRequested(_:))),
            (kKeyboardShowNotification, #selector(keyboardShowRequested(_:))),
            (kKeyboardHideNotification, #selector(keyboardHideRequested(_:))),
            (kKeyboardQueryNotification, #selector(keyboardQueryRequested(_:))),
            (kCapsuleShownNotification, #selector(capsuleShown(_:))),
            (kCapsuleHiddenNotification, #selector(capsuleHidden(_:))),
        ]
        for (name, selector) in pairs {
            center.addObserver(self, selector: selector, name: name,
                               object: nil, suspensionBehavior: .deliverImmediately)
        }
    }

    /// 胶囊「⌨ 键盘开关」：只切换显隐，绝不退出进程。收起形态是
    /// 右下角小按钮（不是全关），点它或再按胶囊开关都能回来。
    @objc private func keyboardToggleRequested(_ note: Notification) {
        guard accept(note, expected: kCapsuleBundleID) else { return }
        if shouldShowKeyboard && panel.isVisible {
            minimizeKeyboard()
        } else {
            showKeyboard()
        }
    }

    @objc private func keyboardShowRequested(_ note: Notification) {
        guard accept(note, expected: kBundleID) else { return }
        showKeyboard()
    }
    @objc private func keyboardHideRequested(_ note: Notification) {
        guard accept(note, expected: kCapsuleBundleID) else { return }
        minimizeKeyboard()
    }

    /// 胶囊启动时问键盘在不在显示：如实回 shown/hidden。
    @objc private func keyboardQueryRequested(_ note: Notification) {
        guard accept(note, expected: kCapsuleBundleID) else { return }
        postDistributed(shouldShowKeyboard && panel.isVisible
            ? kKeyboardShownNotification : kKeyboardHiddenNotification)
    }

    @objc private func capsuleShown(_ note: Notification) {
        guard accept(note, expected: kCapsuleBundleID) else { return }
        capsuleExpanded = true
        NSLog("ShengVirtualKeyboard: capsule expanded=%@",
              capsuleExpanded ? "yes" : "no")
    }

    @objc private func capsuleHidden(_ note: Notification) {
        guard accept(note, expected: kCapsuleBundleID) else { return }
        capsuleExpanded = false
        NSLog("ShengVirtualKeyboard: capsule collapsed")
    }

    /// 变小一档循环：1.00→0.90→0.83→0.80→0.70→回到 1.00。
    /// 最大档就是旧最小档 785 宽，永远不会再变回旧大尺寸。
    private func toggleSize() {
        let steps = Self.scaleSteps
        let current = steps.firstIndex(of: scale)
            ?? steps.firstIndex(of: Self.defaultScale) ?? 2
        scale = steps[(current - 1 + steps.count) % steps.count]
        buildKeyboard()
        if shouldShowKeyboard { showKeyboard() }
        let width = Int((Self.maxKeyboardWidth * scale).rounded())
        setStatus("键盘大小 \(Int((scale * 100).rounded()))%，宽约 \(width)。"
                  + (scale <= (steps.first ?? 0.70)
                     ? "已是最小档，再点「变大」回到最大 785 宽。"
                     : "再点「变小」继续缩小。"))
    }

    /// 停靠/悬浮切换：记住悬浮位置，两种形态下关闭按钮都在顶栏最右。
    private func toggleDock() {
        if !docked {
            floatingOrigin = panel.frame.origin
        }
        docked = !docked
        buildKeyboard()
        if shouldShowKeyboard { showKeyboard() }
    }

    private func clampToScreen(_ window: NSWindow?) {
        guard let window else { return }
        clampWindowToVisible(window)
    }

    // MARK: 按键处理

    private func handleKey(_ def: KeyDef) {
        switch def.action {
        case "shift", "ctrl", "cmd", "alt":
            toggleOneShot(def.action!)
        case "ime":
            if toggleChineseEnglish() {
                refreshStatus(force: true)
            } else {
                setStatus("没找到中文输入法：请先按 README 在系统设置里添加“简体拼音”或鼠须管")
            }
        default:
            if let code = def.code {
                sendKey(code, extraFlags: def.extraFlags)
            }
        }
    }

    private func toggleOneShot(_ name: String) {
        if oneShot.contains(name) {
            oneShot.remove(name)
        } else {
            oneShot.insert(name)
        }
        // 10 秒不用自动松开，防止修饰键卡住。定时器放 common
        // 模式，按键跟踪循环里也能触发；截止时间供轮询兜底。
        oneShotExpiry?.invalidate()
        oneShotExpiry = nil
        oneShotDeadline = oneShot.isEmpty ? nil : Date(timeIntervalSinceNow: 10)
        if !oneShot.isEmpty {
            let timer = Timer(timeInterval: 10, repeats: false) {
                [weak self] _ in self?.clearOneShot()
            }
            RunLoop.main.add(timer, forMode: .common)
            oneShotExpiry = timer
        }
        refreshModifierColors()
        refreshStatus(force: true)   // 状态栏同步显示已按下的修饰键
    }

    private func clearOneShot() {
        let hadAny = !oneShot.isEmpty
        oneShot.removeAll()
        oneShotExpiry?.invalidate()
        oneShotExpiry = nil
        oneShotDeadline = nil
        refreshModifierColors()
        if hadAny { refreshStatus(force: true) }
    }

    private func refreshModifierColors() {
        for (name, buttons) in modifierButtons {
            for button in buttons {
                button.setBackground(oneShot.contains(name)
                    ? NSColor.systemOrange : NSColor(white: 0.82, alpha: 1))
            }
        }
    }

    /// 发一个按键给当前最前面的 App。任何一步不确定就停下并说明，绝不乱发。
    /// ignoreOneShot=true 给快捷键栏用：只带它自己的固定修饰键（Ctrl/Cmd），
    /// 不合并、也不吃掉用户已点亮的一次性修饰键，避免 ^C 变成 ^⇧C 之类。
    private func sendKey(_ code: CGKeyCode, extraFlags: CGEventFlags = [],
                         ignoreOneShot: Bool = false) {
        // 发键失败也松开一次性修饰键，不让它悄悄留给下一个键
        // （快捷键栏 ignoreOneShot 时不动用户的修饰键状态）。
        func failSend(_ message: String) {
            if !ignoreOneShot { clearOneShot() }
            setStatus(message)
        }
        guard AXIsProcessTrusted() else {
            failSend("还没授权：点菜单栏“键盘”→“打开辅助功能设置”，把本程序的开关打开")
            return
        }
        guard !IsSecureEventInputEnabled() else {
            failSend("现在是密码输入框，系统不让虚拟键盘打字；请用物理键盘或先退出密码框")
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            failSend("先点一下要打字的窗口，再按键盘")
            return
        }
        var flags = extraFlags
        if !ignoreOneShot {
            if oneShot.contains("shift") { flags.insert(.maskShift) }
            if oneShot.contains("ctrl") { flags.insert(.maskControl) }
            if oneShot.contains("cmd") { flags.insert(.maskCommand) }
            if oneShot.contains("alt") { flags.insert(.maskAlternate) }
        }

        // privateState 事件源 + postToPid：借鉴 OPPO KeySender 的做法，
        // 事件只进目标 App，不经过全局拦截，物理键盘状态不受影响。
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else {
            failSend("按键发送失败，请再按一次；反复失败就重启虚拟键盘")
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: kSyntheticEventTag)
        down.postToPid(front.processIdentifier)
        up.postToPid(front.processIdentifier)
        lastTargetName = front.localizedName ?? ""
        if !ignoreOneShot {
            clearOneShot() // 一次性修饰键用完即松（快捷键栏不吃它）
        }
    }

    // MARK: 状态栏与健康检查（2 秒一次，不忙等、不抢焦点）

    private func startPolling() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) {
            [weak self] _ in
            guard let self else { return }
            // 健康检查：用户想让键盘显示、它却不见了（被系统收走等）就放回来。
            // 只 orderFrontRegardless，不激活、不抢焦点；2 秒一次不会死循环。
            if self.shouldShowKeyboard && !self.panel.isVisible {
                clampWindowToVisible(self.panel)
                self.panel.orderFrontRegardless()
            }
            // 修饰键超时兜底：定时器没触发（休眠唤醒等）时这里清。
            if let deadline = self.oneShotDeadline, deadline <= Date() {
                self.clearOneShot()
            }
            self.refreshStatus(force: false)
        }
        pollTimer?.tolerance = 2 // 降待机唤醒
    }

    private func refreshStatus(force: Bool) {
        let text: String
        if !AXIsProcessTrusted() {
            text = "⚠️ 还没授权：菜单栏“键盘”→“打开辅助功能设置”，打开本程序开关后就能打字"
        } else if IsSecureEventInputEnabled() {
            text = "🔒 密码输入中：系统不让虚拟键盘打字（正常现象）"
        } else {
            let ime = currentInputSourceName()
            let target = lastTargetName.isEmpty ? "" : " · 打字到：\(lastTargetName)"
            let modNames = ["shift": "⇧ 大写/符号", "ctrl": "⌃", "cmd": "⌘", "alt": "⌥"]
            let armed = ["shift", "ctrl", "cmd", "alt"]
                .filter { oneShot.contains($0) }
                .compactMap { modNames[$0] }
            let modText = armed.isEmpty ? ""
                : " · 已按下 \(armed.joined(separator: "+"))（只对下一个键有效）"
            text = "输入法：\(ime)\(target)\(modText) · 拼音候选词出现在光标附近，点“选1…选5”或空格选词"
        }
        if force || text != lastStatusText {
            setStatus(text)
        }
    }

    private func setStatus(_ text: String) {
        lastStatusText = text
        statusLabel?.stringValue = text
    }

    // MARK: 辅助功能授权

    private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func openAccessibilitySettings() {
        requestAccessibility()
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - 入口

// 单实例：已经有一个在跑就退出，避免两个键盘叠在一起。
// 竞态处理：两个实例几乎同时启动时都会看到对方，旧写法 count>1
// 会双双退出。这里以 pid 最小者为准：有比自己 pid 更小的实例就
// 退出（它留下），自己最小就留下（对方会退出），不会双双退出。
// 退出前若已有实例不是刚启动的竞态双胞胎（启动超过 2 秒），
// 发 show 通知让它把键盘显示出来——重复双击打开 = 找回键盘，
// 而不是毫无反应。不激活已有实例：accessory 键盘抢前台会打断打字。
let myPID = ProcessInfo.processInfo.processIdentifier
let others = NSRunningApplication.runningApplications(withBundleIdentifier: kBundleID)
    .filter { $0.processIdentifier != myPID }
if let existing = others.min(by: { $0.processIdentifier < $1.processIdentifier }),
   existing.processIdentifier < myPID {
    if let launched = existing.launchDate, Date().timeIntervalSince(launched) > 2 {
        postDistributed(kKeyboardShowNotification)
    }
    exit(0)
}

// 未捕获异常只记日志，不弹窗卡死；真正的崩溃恢复靠 LaunchAgent 节流重启。
NSSetUncaughtExceptionHandler { exception in
    NSLog("ShengVirtualKeyboard uncaught exception: \(exception)")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // 不占 Dock、不抢前台
let controller = KeyboardController()
app.delegate = controller
app.run()
