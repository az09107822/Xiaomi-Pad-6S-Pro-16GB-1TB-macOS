// SPDX-License-Identifier: BSD-2-Clause-Patent
// 平板助手 — 小米平板 6S Pro (sheng, SM8550) 专用，全部参数按本机规格：
//   面板 NT36532E LCD 12.4" 3048x2032 物理像素 / 1524x1016pt 逻辑 (2x)
//   刷新率上限 120Hz（60/90/120 三档），294ppi，P3 广色域
//   6 扬声器，电源键侧边指纹 FPC1020
// 界面形态借鉴开源同类平板工具的设计思路（BSD-2-Clause-Patent 署名），
// 未复制其代码；尺寸按本机 1524pt 逻辑宽定：面板 769pt（约半屏宽，
// 手指好点），按钮高 62pt(>=44)，选区条高 60pt。
import AppKit
import Foundation
import LocalAuthentication

let kBundleID = "local.sheng.tablet-helper"

/// 小米平板 6S Pro 本机规格（唯一出处，改参数只改这里）
enum ShengSpec {
    static let pixelWidth = 3048          // 物理像素宽
    static let pixelHeight = 2032         // 物理像素高
    static let logicalWidth = 1524        // 2x 逻辑点宽
    static let logicalHeight = 1016       // 2x 逻辑点高
    static let maxRefreshHz = 120         // NT36532E 面板上限，绝不超
    static let refreshSteps = [120, 90, 60]
    static let panelName = "NT36532E LCD"
    static let speakerCount = 6
    static let fingerprintName = "FPC1020 电源键侧边指纹"
    static let summary = "小米平板 6S Pro · 3048x2032（逻辑 1524x1016）· " +
        "\(panelName) 最高 \(maxRefreshHz)Hz · P3 广色域 · \(speakerCount) 扬声器 · \(fingerprintName)"
}

func run(_ path: String, _ args: [String], timeout: Double = 10) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    var data = Data()
    let lock = NSLock()  // readabilityHandler 在后台队列回调，与主线程读 data 必须互斥防竞态崩溃
    pipe.fileHandleForReading.readabilityHandler = { h in
        let chunk = h.availableData
        lock.lock(); data.append(chunk); lock.unlock()
    }
    do { try p.run() } catch { return "运行失败: \(error)" }
    // 超时兜底：osascript/ioreg 挂住不能冻死主线程（焦点轮询每轮都走这里）
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    p.waitUntilExit()
    killer.cancel()
    pipe.fileHandleForReading.readabilityHandler = nil
    let rest = pipe.fileHandleForReading.readDataToEndOfFile()
    lock.lock(); data.append(rest); let out = data; lock.unlock()
    return String(data: out, encoding: .utf8) ?? ""
}
/// 脚本查找（路径兼容）：新装工具包把脚本放在 sheng-adapt/，
/// 旧装的还在旧目录名下，两个都认，免得升级后助手找不到脚本；
/// 再兜底助手自己所在文件夹旁边的同名目录（整包挪位置也能用）。
func scriptPath(_ name: String) -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var candidates = [
        "\(home)/sheng-tools/sheng-adapt/\(name)",
        "\(home)/sheng-tools/mi-adapt/\(name)",
        "\(home)/sheng-tools/oppo-adapt/\(name)", // 旧版工具包目录名，仅兼容查找
    ]
    // 助手 .app 在 ~/sheng-tools/平板助手.app 时，脚本在它旁边的目录里
    let bundleDir = Bundle.main.bundleURL.deletingLastPathComponent().path
    candidates.append("\(bundleDir)/sheng-adapt/\(name)")
    candidates.append("\(bundleDir)/mi-adapt/\(name)")
    candidates.append("\(bundleDir)/oppo-adapt/\(name)")
    return candidates.first { FileManager.default.fileExists(atPath: $0) }
}
func script(_ name: String, _ args: [String] = [], timeout: Double = 10) -> String {
    guard let p = scriptPath(name) else { return "没找到脚本 \(name)，请重装工具包" }
    return run("/bin/sh", [p] + args, timeout: timeout)
}
func notify(_ title: String, _ body: String) {
    let a = NSAlert(); a.messageText = title
    a.informativeText = String(body.prefix(1500)); a.runModal()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var status: NSStatusItem!
    var panel: NSPanel?
    var curtain: NSWindow?
    var curtainMonitor: Any? // 幕布点击监听，关幕布必须移除防泄漏累积
    var selectionPanel: NSPanel? // 选区工具条必须保留引用，否则一闪就没
    var focusTimer: Timer?
    var lastFocusOpen = Date.distantPast  // 焦点在输入框时不每轮重复 open 键盘
    var focusOn = UserDefaults.standard.bool(forKey: "focusKeyboard")

    func applicationDidFinishLaunching(_ n: Notification) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: kBundleID).count > 1 {
            NSApp.terminate(nil); return
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.title = "平板"
        let menu = NSMenu()
        for (t, sel) in [("打开平板助手", #selector(showPanel)),
                         ("旋转屏幕", #selector(rotate)),
                         ("显示缩放切换", #selector(displayScale)),
                         ("刷新率切换 120/90/60", #selector(cycleRefresh)),
                         ("音效预设切换", #selector(cycleAudio)),
                         ("音效引擎开/关", #selector(toggleAudioEngine)),
                         ("Dock优化开/关", #selector(toggleDock)),
                         ("无障碍大字开/关", #selector(toggleAccessibility)),
                         ("一键远程SSH开/关", #selector(toggleRemote)),
                         ("USB串口状态", #selector(serialStatus)),
                         ("Tailscale状态", #selector(tailscaleStatus)),
                         ("幕布遮屏开/关", #selector(toggleCurtain)),
                         ("充电提示音开/关", #selector(toggleChime)),
                         ("个人热点", #selector(hotspot)),
                         ("焦点自动弹键盘开/关", #selector(toggleFocus)),
                         ("选区工具条", #selector(selectionBar)),
                         ("笔状态", #selector(penStatus)),
                         ("指纹状态/录入", #selector(fingerprint)),
                         ("色彩空间检查", #selector(colorspace)),
                         ("息屏策略", #selector(sleepPolicy)),
                         ("诊断日志包", #selector(diagnostics)),
                         ("本机规格", #selector(specInfo)),
                         ("首次引导", #selector(onboarding)),
                         ("退出", #selector(quit))] {
            let item = NSMenuItem(title: t, action: sel, keyEquivalent: "")
            item.target = self; menu.addItem(item)
        }
        status.menu = menu
        if focusOn { startFocus() }
        if !UserDefaults.standard.bool(forKey: "onboarded") { onboarding() }
    }

    @objc func quit() { NSApp.terminate(nil) }
    @objc func specInfo() { notify("本机规格", ShengSpec.summary) }
    @objc func showPanel() {
        if panel == nil {
            let w: CGFloat = 769, h: CGFloat = 610 // 20按钮7行: 84+7*(62+12)=602,留边610
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
            p.title = "平板助手（小米平板 6S Pro）"; p.center()
            let titles: [(String, Selector)] = [
                ("旋转屏幕", #selector(rotate)), ("显示缩放", #selector(displayScale)),
                ("刷新率120/90/60", #selector(cycleRefresh)),
                ("音效预设", #selector(cycleAudio)), ("Dock优化", #selector(toggleDock)),
                ("无障碍大字", #selector(toggleAccessibility)),
                ("一键远程SSH", #selector(toggleRemote)),
                ("USB串口状态", #selector(serialStatus)),
                ("Tailscale状态", #selector(tailscaleStatus)),
                ("幕布遮屏", #selector(toggleCurtain)), ("充电提示音", #selector(toggleChime)),
                ("个人热点", #selector(hotspot)), ("指纹", #selector(fingerprint)),
                ("自动弹键盘", #selector(toggleFocus)),
                ("选区工具条", #selector(selectionBar)), ("笔状态", #selector(penStatus)),
                ("色彩检查", #selector(colorspace)), ("息屏策略", #selector(sleepPolicy)),
                ("诊断日志包", #selector(diagnostics)), ("首次引导", #selector(onboarding))]
            let bw = (w - 48) / 3, bh: CGFloat = 62
            for (i, (t, sel)) in titles.enumerated() {
                let b = NSButton(title: t, target: self, action: sel)
                b.font = NSFont.systemFont(ofSize: 20)
                b.setAccessibilityLabel(t) // VoiceOver 朗读纯中文名
                b.frame = NSRect(x: 16 + CGFloat(i % 3) * (bw + 8),
                                 y: h - 84 - CGFloat(i / 3) * (bh + 12),
                                 width: bw, height: bh)
                p.contentView?.addSubview(b)
            }
            panel = p
        }
        panel?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    /// 是不是本机原生模式：物理像素和逻辑点数必须同时对上。
    /// 只比逻辑点数会选到 1524x1016 点但 1x（物理也是 1524x1016）的
    /// 模式，分辨率直接减半变糊——真机踩过这个坑，所以四项全比。
    func isNativeMode(_ m: CGDisplayMode) -> Bool {
        m.pixelWidth == ShengSpec.pixelWidth &&
        m.pixelHeight == ShengSpec.pixelHeight &&
        m.width == ShengSpec.logicalWidth &&
        m.height == ShengSpec.logicalHeight
    }
    func modeDesc(_ m: CGDisplayMode) -> String {
        let hz = m.refreshRate > 0 ? "\(Int(m.refreshRate.rounded()))Hz" : "刷新率未知"
        return "\(m.pixelWidth)x\(m.pixelHeight) 物理 / \(m.width)x\(m.height) 逻辑 · \(hz)"
    }

    @objc func cycleRefresh() {
        // 面板上限120Hz锁定；循环120->90->60。只切「原生分辨率」的真实模式：
        // 物理 3048x2032 且逻辑 1524x1016，四项全对上才切，宁可不切
        // 也不能把分辨率切低。没有这种模式就如实报告、偏好也不改。
        let did = CGMainDisplayID()
        guard let prevMode = CGDisplayCopyDisplayMode(did) else {
            notify("刷新率", "读不到当前显示模式，这次没切，什么都没改。")
            return
        }
        // 下一档以屏幕实际刷新率为准（旧偏好可能和实际对不上），
        // 读不到实际值才退回上次保存的偏好。
        let actual = Int(prevMode.refreshRate.rounded())
        let stored = UserDefaults.standard.integer(forKey: "refreshRate")
        let cur = ShengSpec.refreshSteps.contains(actual) ? actual
            : (ShengSpec.refreshSteps.contains(stored) ? stored : ShengSpec.maxRefreshHz)
        let idx = ShengSpec.refreshSteps.firstIndex(of: cur) ?? 0
        let next = ShengSpec.refreshSteps[(idx + 1) % ShengSpec.refreshSteps.count]

        let modes = (CGDisplayCopyAllDisplayModes(did, nil) as? [CGDisplayMode]) ?? []
        let nativeModes = modes.filter { isNativeMode($0) }
        guard let target = nativeModes.first(where: {
            $0.refreshRate > 0 && abs($0.refreshRate - Double(next)) < 1.0
        }) else {
            // 没有原生分辨率的这一档：不切、不改偏好，如实说清现状
            let rates = Array(Set(nativeModes.map { Int($0.refreshRate.rounded()) }
                .filter { $0 > 0 })).sorted(by: >)
            let ratesText = rates.isEmpty ? "驱动没报任何原生分辨率模式"
                : "原生分辨率下驱动只报了 \(rates.map { "\($0)Hz" }.joined(separator: "/"))"
            notify("刷新率",
                   "没切到 \(next)Hz：\(ratesText)，没有 \(next)Hz 这一档。\n" +
                   "当前保持 \(modeDesc(prevMode))，分辨率没动，偏好也没改。\n" +
                   "面板上限 \(ShengSpec.maxRefreshHz)Hz（\(ShengSpec.panelName)），" +
                   "等驱动报出多档原生模式后再切，不拿降分辨率换刷新率。")
            return
        }
        guard CGDisplaySetDisplayMode(did, target, nil) == .success else {
            notify("刷新率", "系统拒绝切换到 \(next)Hz，这次没切成，当前仍是 \(modeDesc(prevMode))。")
            return
        }
        // 切后读回校验：分辨率必须还是原生、刷新率必须是目标档；
        // 对不上立刻切回原模式（回滚），并如实报告。
        let after = CGDisplayCopyDisplayMode(did)
        let ok = after.map {
            isNativeMode($0) && $0.refreshRate > 0 &&
            abs($0.refreshRate - Double(next)) < 1.0
        } ?? false
        if !ok {
            let rolledBack = CGDisplaySetDisplayMode(did, prevMode, nil) == .success
            let now = CGDisplayCopyDisplayMode(did)
            notify("刷新率",
                   "切到 \(next)Hz 后读回不对（\(after.map(modeDesc) ?? "读不到")），" +
                   (rolledBack ? "已切回原来的 \(modeDesc(prevMode))。"
                               : "切回原模式也失败了，当前是 \(now.map(modeDesc) ?? "读不到")，" +
                                 "请到系统设置→显示器里选回 \(ShengSpec.logicalWidth)x\(ShengSpec.logicalHeight)。") +
                   "\n偏好没改，不假装成功。")
            return
        }
        // 校验通过才存偏好、同步脚本侧记录
        UserDefaults.standard.set(next, forKey: "refreshRate")
        let sync = script("refresh.sh", ["\(next)"])
        notify("刷新率",
               "已切到 \(next)Hz，分辨率保持 \(ShengSpec.pixelWidth)x\(ShengSpec.pixelHeight)" +
               "（逻辑 \(ShengSpec.logicalWidth)x\(ShengSpec.logicalHeight)），读回校验通过。" +
               (sync.contains("没找到脚本") ? "\n（\(sync)，不影响这次切换。）" : ""))
    }
    @objc func cycleAudio() {
        let presets = ["movie", "music", "voice", "night", "flat"]
        let shared = UserDefaults(suiteName: "org.unixnu.sheng.audio")
        let cur = shared?.string(forKey: "preset") ?? "movie"
        let next = presets[((presets.firstIndex(of: cur) ?? 0) + 1) % presets.count]
        shared?.set(next, forKey: "preset")
        UserDefaults.standard.set(next, forKey: "audioPreset")
        notify("音效预设（\(ShengSpec.speakerCount) 扬声器）", script("audio.sh", [next]))
    }
    @objc func toggleAudioEngine() {
        let shared = UserDefaults(suiteName: "org.unixnu.sheng.audio")
        let on = shared?.object(forKey: "enabled") as? Bool ?? true
        shared?.set(!on, forKey: "enabled")
        notify("音效引擎", !on ? "已开：预设EQ生效（首次需允许系统音频录制）" : "已关：原声直通")
    }
    @objc func toggleDock() { notify("Dock优化", script("dock.sh", ["toggle"])) }
    @objc func toggleAccessibility() { notify("无障碍大字", script("accessibility.sh", ["toggle"])) }
    @objc func toggleRemote() {
        // 一键远程：先看状态再确认，防误触。开启生成的随机密码只显示一次，
        // 弹窗里抄好再关；日常账号不参与 SSH（防同 Wi-Fi 裸奔）。
        let st = script("remote.sh", ["status"])
        let on = st.contains("已开") || st.contains("警告")
        let a = NSAlert()
        a.messageText = on ? "关闭一键远程？" : "开启一键远程SSH？"
        a.informativeText = st + (on
            ? "\n\n关闭后 SSH 关、远程账号和密码一起作废。"
            : "\n\n开启会生成随机强密码，只显示一次，马上抄好。用完记得回来关闭。")
        a.addButton(withTitle: on ? "关闭远程" : "开启远程")
        a.addButton(withTitle: "取消") // 默认按钮是开启/关闭，取消在第二位防误触连点
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let out = script("remote.sh", [on ? "disable" : "enable"], timeout: 60)
        notify(on ? "一键远程已关" : "一键远程已开（密码只显示这一次）", out)
    }
    @objc func serialStatus() {
        // USB串口只看状态不开启；能不能通以电脑端COM口+输出为准，不假装已通。
        notify("USB串口状态", script("remote.sh", ["serial"])
               + "\n\n给电脑AI的完整指令在 docs/USB-SERIAL-FOR-AI.md，可整段转发。")
    }
    @objc func tailscaleStatus() {
        // Tailscale各自用自己的账号；只看状态，不替用户登录、不收集账号。
        notify("Tailscale状态", script("remote.sh", ["tailscale"])
               + "\n\n两种连接说明在 docs/BOTH-CONNECT.md。")
    }
    @objc func rotate() { notify("旋转屏幕", script("rotate.sh")) }
    @objc func displayScale() { notify("显示缩放", script("display-scale.sh")) }
    @objc func toggleChime() { notify("充电提示音", script("chime.sh", ["toggle"])) }
    @objc func hotspot() { notify("个人热点", script("hotspot.sh")) }
    @objc func colorspace() {
        // 色彩以系统实际挂载的色彩空间为准（NSScreen.colorSpace），
        // 不靠 system_profiler 文本猜（真机上那条路读不到）。
        var lines: [String] = []
        if let screen = NSScreen.main {
            let scaleText = String(format: "%.0fx", screen.backingScaleFactor)
            lines.append("屏幕：\(Int(screen.frame.width))x\(Int(screen.frame.height))pt 逻辑" +
                         "（\(scaleText)，物理约 \(ShengSpec.pixelWidth)x\(ShengSpec.pixelHeight)）")
            if let cs = screen.colorSpace {
                let name = cs.localizedName ?? (cs.cgColorSpace?.name as String?) ?? "未命名"
                lines.append("当前色彩空间：\(name)")
                if name.localizedCaseInsensitiveContains("P3") {
                    lines.append("已按 P3 广色域显示，和本机面板规格对得上。")
                } else if name.localizedCaseInsensitiveContains("sRGB") {
                    lines.append("当前按 sRGB 显示，颜色会比面板能显示的范围收一点，不偏色。" +
                                 "想用满广色域，到系统设置→显示器→颜色描述文件里选 Display P3。")
                }
            } else {
                lines.append("系统没报当前色彩空间（驱动还没挂载颜色描述文件）。")
                lines.append("本机面板（\(ShengSpec.panelName)）是小米 P3 广色域屏：" +
                             "等驱动挂上描述文件后这里会显示 Display P3；" +
                             "现在先按 sRGB 看也不会偏色，只是颜色范围小一点。" +
                             "不要硬套别家平板的色彩数据，会偏色。")
            }
        } else {
            lines.append("读不到主屏幕信息。")
            lines.append("本机面板（\(ShengSpec.panelName)）是小米 P3 广色域屏，" +
                         "驱动挂上颜色描述文件后应显示 Display P3。")
        }
        // 脚本侧信息只作补充：有实质内容才附上，「读不到」不往上堆
        let extra = script("colorspace-check.sh")
        if !extra.contains("没找到脚本") && !extra.contains("读不到") &&
           !extra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("\n系统报告补充：\n\(extra)")
        }
        notify("色彩空间", lines.joined(separator: "\n"))
    }
    @objc func sleepPolicy() { notify("息屏策略", script("sleep-policy.sh")) }
    @objc func diagnostics() { notify("诊断日志包", script("diagnostics.sh")) }
    @objc func penStatus() {
        // 笔帧由内核 touch 驱动处理；此处只报系统 HID 设备里有没有笔类设备
        let out = run("/usr/sbin/ioreg", ["-r", "-c", "IOHIDDevice", "-l"])
        let has = out.lowercased().contains("pen") || out.contains("0x1d")
        notify("笔状态", has ? "系统里能看到笔类设备。压感/倾斜需内核笔 HID 落地后才有。"
                             : "没看到笔设备。把笔贴近屏幕再试；压感需内核支持。")
    }
    @objc func toggleCurtain() {
        if let c = curtain {
            c.close(); curtain = nil
            if let m = curtainMonitor { NSEvent.removeMonitor(m); curtainMonitor = nil }
            return
        }
        guard let scr = NSScreen.main else { return }
        let w = NSWindow(contentRect: scr.frame, styleMask: [.borderless],
                         backing: .buffered, defer: false)
        w.backgroundColor = .black; w.level = .screenSaver
        let label = NSTextField(labelWithString: "幕布遮屏中 — 点任意处恢复")
        label.textColor = .white; label.font = NSFont.boldSystemFont(ofSize: 28)
        label.alignment = .center
        label.setAccessibilityLabel("幕布遮屏中，点任意处恢复")
        label.frame = NSRect(x: scr.frame.width/2 - 260, y: scr.frame.height/2, width: 520, height: 48)
        w.contentView?.addSubview(label)
        w.makeKeyAndOrderFront(nil); curtain = w
        curtainMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] e in
            self?.curtain?.close(); self?.curtain = nil
            if let m = self?.curtainMonitor { NSEvent.removeMonitor(m); self?.curtainMonitor = nil }
            return e
        }
    }
    @objc func toggleFocus() {
        focusOn.toggle()
        UserDefaults.standard.set(focusOn, forKey: "focusKeyboard")
        if focusOn { startFocus() } else { focusTimer?.invalidate() }
        notify("自动弹键盘", focusOn ? "已开：点到输入框自动打开虚拟键盘（需辅助功能权限）" : "已关")
    }
    func startFocus() {
        focusTimer?.invalidate()
        focusTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            // 用 System Events 查焦点元素角色；无权限时静默失败不弹窗刷屏
            let out = run("/usr/bin/osascript", ["-e",
                "tell application \"System Events\" to get role of focused UI element of (first process whose frontmost is true)"])
            if out.contains("AXTextField") || out.contains("AXTextArea"),
               Date().timeIntervalSince(self.lastFocusOpen) > 15 {
                self.lastFocusOpen = Date()
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                _ = run("/usr/bin/open", ["\(home)/sheng-tools/ShengVirtualKeyboard.app"])
            }
        }
        focusTimer?.tolerance = 1.0 // 降待机唤醒；osascript 起进程贵，3秒一轮足够
    }
    @objc func selectionBar() {
        // 选区工具条：复制/粘贴/全选三键，按本机逻辑宽定尺寸、手指好点
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 342, height: 60),
                        styleMask: [.utilityWindow], backing: .buffered, defer: false)
        p.level = .floating; p.center()
        for (i, (t, key)) in [("复制", "c"), ("粘贴", "v"), ("全选", "a")].enumerated() {
            let b = NSButton(title: t, target: self, action: #selector(selKey(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(key)
            b.font = NSFont.systemFont(ofSize: 19)
            b.setAccessibilityLabel(t)
            b.frame = NSRect(x: 8 + CGFloat(i) * 112, y: 6, width: 104, height: 48) // 高48>=44好点
            p.contentView?.addSubview(b)
        }
        selectionPanel = p // 保留引用防面板被释放消失
        p.makeKeyAndOrderFront(nil)
    }
    @objc func selKey(_ b: NSButton) {
        let key = b.identifier?.rawValue ?? "c"
        _ = run("/usr/bin/osascript", ["-e",
            "tell application \"System Events\" to keystroke \"\(key)\" using command down"])
    }

    @objc func fingerprint() {
        // FPC1020 电源键侧边指纹：状态走 fingerprint.sh，授权测试走 LAContext。
        // 只报可用性/成败，绝不接触模板数据。无 Secure Enclave：Apple Pay 不可用。
        let st = script("fingerprint.sh", ["status"])
        let ctx = LAContext()
        var err: NSError?
        let can = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        if !can {
            notify("指纹（\(ShengSpec.fingerprintName)）",
                   st + "\n系统生物识别暂不可用（多半还没录指纹）。点确定后打开录入页，轻触电源键录入。")
            _ = script("fingerprint.sh", ["enroll"])
            return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                           localizedReason: "测试指纹授权（轻触电源键）") { ok, e in
            DispatchQueue.main.async {
                notify("指纹（\(ShengSpec.fingerprintName)）",
                       st + (ok ? "\n✅ 指纹授权测试通过。" : "\n指纹测试没通过：\(e?.localizedDescription ?? "已取消")"))
            }
        }
    }
    @objc func onboarding() {
        UserDefaults.standard.set(true, forKey: "onboarded")
        notify("欢迎使用平板助手",
               ShengSpec.summary + "\n\n" +
               "菜单栏「平板」里有：旋转、显示缩放、刷新率120/90/60、音效预设、Dock优化、无障碍大字、一键远程SSH、USB串口状态、Tailscale状态、幕布、充电提示音、热点、自动弹键盘、选区工具条、笔状态、指纹、色彩检查、息屏策略、诊断日志包、本机规格。\n键盘和胶囊在桌面上；切系统用控制胶囊。")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
