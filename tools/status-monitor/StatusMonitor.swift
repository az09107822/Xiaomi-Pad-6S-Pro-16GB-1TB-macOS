// SPDX-License-Identifier: BSD-2-Clause-Patent
//
// 状态小助手 (Status Monitor) — 小米平板 6S Pro (sheng) macOS 菜单栏工具
//
// 菜单栏：电池图标 + 电量% + 热状态，一眼看清；点开菜单分组看细节：
//   电池与充电（电量条 / PD 电压电流 / 热不热）
//   性能（CPU 条 / 内存条 / swap 状态）
//   显示与系统（刷新率+分辨率 / 开机时长）
//   优化建议（按当前数据给一两句大白话建议，本地规则判断）
//   桌面小部件（默认桌面可见）：swap 开关状态+用量常显在桌面，
//   点「开启 swap」直接开启、点「诊断」看结论；菜单可隐藏/找回。
//   swap 未启用（total=0 且 dynamic_pager 没跑）明确显示未启用，
//   不再含糊成「没用上」；已启用空闲与使用中分开显示。
// 所有数据都防御性读取：拿不到就显示「--」，绝不崩溃、绝不编数。
//
// 数据来源：
//   电量   IOKit IOPowerSources（系统标准接口）
//   PD     sysctl kern.unixnu_charger_diag 的 charger: 行（on/type/real/mv/ma）
//          real 6/7/8 = PD/PD_DRP/PD_PPS；mv 是谈上的电压（毫伏）
//   热等级 sysctl kern.unixnu_cpufreq 文本里的 thermal_level 字段
//          （该接口目前不提供摄氏温度，只有 0-4 热等级，显示大白话；
//           若以后出现 temp_mc 之类字段会自动优先显示摄氏度）
//   CPU    host_statistics(HOST_CPU_LOAD_INFO) 两次采样的 tick 差
//   内存   host_statistics64(HOST_VM_INFO64) + hw.memsize
//   swap   sysctl vm.swapusage
//   刷新率 CGDisplayCopyDisplayMode 主显示模式（读不到显示 --）
//   时长   ProcessInfo.systemUptime
//
// 界面设计思路（菜单栏图标化、菜单分组、条形进度感文字）借鉴开源
// 同类小工具（BSD-2-Clause-Patent / MIT 署名），未复制其代码。

import AppKit
import Foundation
import IOKit.ps

/// 与 build.sh 里 CFBundleIdentifier 一致，单实例检查用。
private let kBundleID = "local.sheng.status-monitor"

// MARK: - sysctl 小工具（失败一律返回 nil）

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else {
        return nil
    }
    var buf = [CChar](repeating: 0, count: size + 1)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
    buf[buf.count - 1] = 0 // 强制 NUL 结尾，防越界读
    if size >= 0 && size < buf.count { buf[size] = 0 }
    let s = String(cString: buf)
    return s.isEmpty ? nil : s
}

func sysctlUInt64(_ name: String) -> UInt64? {
    var value: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    return value
}

/// 解析 "key=value key=value" 文本（多行也行）
func parseKeyValues(_ text: String) -> [String: String] {
    var out: [String: String] = [:]
    for token in text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }) {
        let parts = String(token).components(separatedBy: "=")
        if parts.count == 2 {
            out[String(parts[0])] = String(parts[1])
        }
    }
    return out
}

/// 进度条感文字：10 格，percent 夹在 0-100；拿不到百分比时整条空心
func bar(_ percent: Int?) -> String {
    guard let p = percent else { return String(repeating: "░", count: 10) }
    let filled = min(10, max(0, (min(100, max(0, p)) + 5) / 10))
    return String(repeating: "█", count: filled) +
           String(repeating: "░", count: 10 - filled)
}

// MARK: - 电量

struct Battery {
    let percent: Int
    let charging: Bool
    let onAC: Bool
}

func readBattery() -> Battery? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let rawList = IOPSCopyPowerSourcesList(info)?.takeRetainedValue()
    else {
        return nil
    }
    let list = rawList as [CFTypeRef]
    for ps in list {
        guard let desc = IOPSGetPowerSourceDescription(info, ps)?
                .takeUnretainedValue() as? [String: Any],
              let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
              let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
              maxCap > 0 else {
            continue
        }
        let charging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
        let state = desc[kIOPSPowerSourceStateKey as String] as? String
        let onAC = (state == (kIOPSACPowerValue as String))
        let pct = min(100, max(0, cur * 100 / maxCap))
        return Battery(percent: pct, charging: charging, onAC: onAC)
    }
    return nil
}

// MARK: - PD 充电（kern.unixnu_charger_diag）

struct Charger {
    let plugged: Bool      // on=1
    let realType: Int?     // 6=PD 7=PD_DRP 8=PD_PPS，其余多为慢充口
    let milliVolts: Int?
    let milliAmps: Int?
    var isPD: Bool { [6, 7, 8].contains(realType ?? -1) }
    /// 电压真谈上去才算快充（约 5V 是慢充口的水平）
    var fastCharging: Bool { plugged && isPD && (milliVolts ?? 0) > 9000 }
}

func readCharger() -> Charger? {
    guard let text = sysctlString("kern.unixnu_charger_diag") else { return nil }
    // 只认 charger: 那一行，免得 battery: 行的同名字段串进来
    guard let line = text.split(separator: "\n")
        .first(where: { $0.hasPrefix("charger:") }) else { return nil }
    let kv = parseKeyValues(String(line))
    guard let on = kv["on"], let onVal = Int(on) else { return nil }
    return Charger(plugged: onVal == 1,
                   realType: kv["real"].flatMap { Int($0) },
                   milliVolts: kv["mv"].flatMap { Int($0) },
                   milliAmps: kv["ma"].flatMap { Int($0) })
}

func chargerText(_ c: Charger?) -> String {
    guard let c else { return "PD 充电：--（读不到）" }
    guard c.plugged else { return "PD 充电：没插充电器" }
    let v = c.milliVolts.map { String(format: "%.1fV", Double($0) / 1000.0) }
    let a = c.milliAmps.map { String(format: "%.1fA", Double($0) / 1000.0) }
    let va = [v, a].compactMap { $0 }.joined(separator: " · ")
    if c.fastCharging {
        return "PD 充电：\(va.isEmpty ? "快充已谈上" : va)（快充已谈上 ✅）"
    }
    if c.isPD {
        return "PD 充电：\(va.isEmpty ? "--" : va)（协议像 PD 但电压没上去，按慢充看）"
    }
    return "充电：\(va.isEmpty ? "插着电" : va)（没谈上 PD，约 5V 慢充）"
}

// MARK: - 热等级 / 温度（kern.unixnu_cpufreq）

struct Heat {
    let text: String       // 「正常」「有点热」「52°C」
    let level: Int?        // 0-4 热等级（只有温度字段时为 nil）
}

func readHeat() -> Heat? {
    guard let text = sysctlString("kern.unixnu_cpufreq") else { return nil }
    let kv = parseKeyValues(text)
    // available=0 表示驱动还没采样，别把旧值当真
    if kv["available"] == "0" { return nil }

    let level = kv["thermal_level"].flatMap { Int($0) }
    // 若以后接口提供温度字段（毫摄氏度或摄氏度），优先显示温度
    for key in ["temp_mc", "cpu_temp_mc", "temperature_mc"] {
        if let v = kv[key], let mc = Int(v), mc > 0, mc < 200_000 {
            return Heat(text: "\(mc / 1000)°C", level: level)
        }
    }
    for key in ["temp_c", "cpu_temp_c", "temperature_c", "temp"] {
        if let v = kv[key], let c = Double(v), c > 0, c < 200 {
            return Heat(text: "\(Int(c.rounded()))°C", level: level)
        }
    }

    guard let level else { return nil }
    switch level {
    case 0: return Heat(text: "正常", level: level)
    case 1: return Heat(text: "有点热", level: level)
    case 2: return Heat(text: "很热", level: level)
    case 3: return Heat(text: "非常热", level: level)
    case 4: return Heat(text: "极热", level: level)
    default: return Heat(text: "等级\(level)", level: level)
    }
}

// MARK: - mach host port（用完必须 deallocate，否则每 5 秒漏一个）

/// mach_host_self() 返回一个 send right，用完不释放会一直泄漏
/// port 引用。所有 host_* 调用都走这里，defer 里统一释放。
func withHostPort<T>(_ body: (mach_port_t) -> T) -> T {
    let port = mach_host_self()
    defer { _ = mach_port_deallocate(mach_task_self_, port) }
    return body(port)
}

// MARK: - CPU 占用

final class CPUMeter {
    private var prev: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)?

    /// 返回 0-100 的占用率；第一次采样或失败返回 nil
    func sample() -> Int? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withHostPort { host in
            withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
                }
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        // cpu_ticks: (user, system, idle, nice)
        let cur = (user: UInt64(info.cpu_ticks.0),
                   sys: UInt64(info.cpu_ticks.1),
                   idle: UInt64(info.cpu_ticks.2),
                   nice: UInt64(info.cpu_ticks.3))
        defer { prev = cur }
        guard let p = prev else { return nil }
        // tick 是 32 位会回绕，用 &- 做无符号差
        let dUser = UInt64(UInt32(truncatingIfNeeded: cur.user) &-
                           UInt32(truncatingIfNeeded: p.user))
        let dSys = UInt64(UInt32(truncatingIfNeeded: cur.sys) &-
                          UInt32(truncatingIfNeeded: p.sys))
        let dIdle = UInt64(UInt32(truncatingIfNeeded: cur.idle) &-
                           UInt32(truncatingIfNeeded: p.idle))
        let dNice = UInt64(UInt32(truncatingIfNeeded: cur.nice) &-
                           UInt32(truncatingIfNeeded: p.nice))
        let total = dUser + dSys + dIdle + dNice
        guard total > 0 else { return nil }
        let busy = dUser + dSys + dNice
        return min(100, Int(busy * 100 / total))
    }
}

// MARK: - 内存 / swap

func fmtGB(_ bytes: UInt64) -> String {
    String(format: "%.1f GB", Double(bytes) / 1_073_741_824.0)
}

struct Usage {
    let used: UInt64
    let total: UInt64
    var percent: Int? {
        total > 0 ? min(100, Int(used * 100 / total)) : nil
    }
    var text: String { "\(fmtGB(used)) / \(fmtGB(total))" }
}

/// 内存已用/总共，拿不到返回 nil
func readMemory() -> Usage? {
    guard let total = sysctlUInt64("hw.memsize"), total > 0 else { return nil }
    var pageSize: vm_size_t = 0
    var info = vm_statistics64()
    var count = mach_msg_type_number_t(
        MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    // page size 和 VM 统计共用同一个 host port，一次拿、用完释放。
    let kr = withHostPort { host -> kern_return_t in
        let pageKr = host_page_size(host, &pageSize)
        guard pageKr == KERN_SUCCESS, pageSize > 0 else { return pageKr }
        return withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
    }
    guard pageSize > 0 else { return nil }
    guard kr == KERN_SUCCESS else { return nil }
    let pages = UInt64(info.active_count) + UInt64(info.wire_count) +
                UInt64(info.compressor_page_count)
    let used = min(pages * UInt64(pageSize), total)
    return Usage(used: used, total: total)
}

/// swap 已用/总共，拿不到返回 nil。vm.swapusage 是 struct xsw_usage：
/// { u_int64_t xsu_total, xsu_avail, xsu_used; u_int32_t xsu_pagesize;
///   boolean_t xsu_encrypted; }
func readSwap() -> Usage? {
    var buf = [UInt64](repeating: 0, count: 4)
    var size = buf.count * MemoryLayout<UInt64>.size
    let ok = buf.withUnsafeMutableBufferPointer { ptr -> Bool in
        sysctlbyname("vm.swapusage", ptr.baseAddress, &size, nil, 0) == 0
    }
    guard ok, size >= 24 else { return nil }
    return Usage(used: buf[2], total: buf[0])
}

/// swap 开关偏好（org.unixnu.sheng.swap enabled，读不到返回 nil 不编）
func swapPrefEnabled() -> Bool? {
    UserDefaults(suiteName: "org.unixnu.sheng.swap")?.object(forKey: "enabled") as? Bool
}
func swapCapGiB() -> Int {
    let v = UserDefaults(suiteName: "org.unixnu.sheng.swap")?.integer(forKey: "cap_gib") ?? 0
    return v > 0 ? v : 32
}
/// dynamic_pager 是否在跑（pgrep 只读检查，失败当读不到 nil）
func pagerRunning() -> Bool? {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    proc.arguments = ["-x", "dynamic_pager"]
    proc.standardOutput = Pipe(); proc.standardError = Pipe()
    do { try proc.run() } catch { return nil }
    proc.waitUntilExit()
    return proc.terminationStatus == 0
}
enum SwapState { case unknown, off, idle, active, heavy }
func swapState(_ s: Usage?, pager: Bool?) -> SwapState {
    guard let s else { return .unknown }
    if s.total == 0 { return pager == true ? .idle : .off }
    if s.used >= 2 * 1_073_741_824 { return .heavy }
    return s.used == 0 ? .idle : .active
}
func swapText(_ s: Usage?, pager: Bool? = nil) -> String {
    guard let s else { return "swap（硬盘当内存）：--（读不到）" }
    switch swapState(s, pager: pager) {
    case .unknown: return "swap（硬盘当内存）：--（读不到）"
    case .off:
        return "swap（硬盘当内存）：未启用（点桌面小部件「开启 swap」）"
    case .idle:
        return "swap：已启用、空闲（已用 0，上限约 \(swapCapGiB())GiB 按需增长）"
    case .active:
        return "swap：\(bar(s.percent)) \(s.text)（已启用，正常借用中）"
    case .heavy:
        return "swap：\(bar(s.percent)) \(s.text)（借得有点多，内存偏紧）"
    }
}
/// 桌面小部件一行大字（开关状态+用量，桌面一眼看清）
func swapWidgetText(_ s: Usage?, pager: Bool?) -> String {
    guard let s else { return "swap 硬盘内存：读不到\n点「诊断」看原因" }
    switch swapState(s, pager: pager) {
    case .unknown: return "swap 硬盘内存：读不到\n点「诊断」看原因"
    case .off: return "swap 硬盘内存：未启用\n点「开启 swap」打开（上限约 \(swapCapGiB())GiB）"
    case .idle: return "swap 硬盘内存：已启用 · 空闲\n已用 0，上限约 \(swapCapGiB())GiB 按需增长"
    case .active, .heavy:
        return "swap 硬盘内存：已启用\n已用 \(fmtGB(s.used)) / 已借 \(fmtGB(s.total))"
    }
}

// MARK: - 显示（刷新率 + 分辨率，只读）

func displayText() -> String {
    guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) else {
        return "刷新率：--（读不到显示模式）"
    }
    let hz = mode.refreshRate > 0
        ? "\(Int(mode.refreshRate.rounded()))Hz" : "刷新率未知"
    return "刷新率：\(hz) · \(mode.pixelWidth)x\(mode.pixelHeight)" +
           "（逻辑 \(mode.width)x\(mode.height)）"
}

/// 当前刷新率数值（读不到返回 nil），给建议行判断用
func displayHz() -> Int? {
    guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()),
          mode.refreshRate > 0 else { return nil }
    return Int(mode.refreshRate.rounded())
}

func readUptime() -> String {
    let s = Int(ProcessInfo.processInfo.systemUptime)
    if s < 60 { return "\(s) 秒" }
    let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
    if d > 0 { return "\(d) 天 \(h) 小时" }
    if h > 0 { return "\(h) 小时 \(m) 分钟" }
    return "\(m) 分钟"
}

// MARK: - 优化建议（本地规则，只根据读到的数据说话）

func suggestions(battery: Battery?, charger: Charger?, heat: Heat?,
                 cpu: Int?, memory: Usage?, swap: Usage?,
                 hz: Int?) -> [String] {
    var out: [String] = []
    if let level = heat?.level, level >= 2 {
        out.append("平板很热，先摘掉保护壳、别边充电边玩大游戏，凉下来就不卡了。")
    }
    if let c = cpu, c >= 85 {
        out.append("CPU 快忙满了（\(c)%），多半在后台安装/建索引，插电放一会儿等它忙完。")
    }
    if let s = swap, s.total == 0 {
        out.append("swap 还没启用，内存满时应用可能被杀。点桌面小部件「开启 swap」。")
    } else if let used = swap?.used, used >= 2 * 1_073_741_824 {
        out.append("swap 借得有点多，内存偏紧，关掉几个不用的应用会顺一些。")
    } else if let p = memory?.percent, p >= 90 {
        out.append("内存快用满了（\(p)%），关掉几个不用的应用。")
    }
    if let b = battery, b.percent < 20, !b.charging, !b.onAC {
        out.append("电量只剩 \(b.percent)% 还没插电，记得充电。")
    }
    if let c = charger, c.plugged, !c.fastCharging {
        out.append("充电没谈上快充（约 5V 慢充），拔线等 10 秒翻面重插，原装头+原装线直连。")
    }
    if let hz, hz < 120, hz >= 30 {
        out.append("刷新率现在 \(hz)Hz，想最流畅在平板助手里切回 120Hz（分辨率不会变）。")
    }
    if out.isEmpty {
        out.append("一切正常，不用做什么。")
    }
    return Array(out.prefix(2)) // 最多两句，不刷屏
}

// MARK: - 菜单栏 app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    func applicationWillTerminate(_ n: Notification) { timer?.invalidate() } // 退出停定时器降耗电
    var statusItem: NSStatusItem!
    var timer: Timer?
    let cpu = CPUMeter()

    var itemBattery: NSMenuItem!
    var itemCharger: NSMenuItem!
    var itemHeat: NSMenuItem!
    var itemCPU: NSMenuItem!
    var itemMemory: NSMenuItem!
    var itemSwap: NSMenuItem!
    var itemDisplay: NSMenuItem!
    var itemUptime: NSMenuItem!
    var itemSuggest1: NSMenuItem!
    var itemSuggest2: NSMenuItem!
    var itemSwapEnable: NSMenuItem!
    var itemSwapDiagnose: NSMenuItem!
    var itemSwapWidget: NSMenuItem!
    // 桌面小部件（默认桌面可见，可拖动，菜单可隐藏/找回）
    var widgetPanel: NSPanel!
    var widgetLabel: NSTextField!
    var widgetEnableButton: NSButton!
    var swapBusy = false
    var cachedPager: Bool?
    var pagerCheckedAt = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(
            withLength: NSStatusItem.variableLength)
        // 固定 autosaveName：菜单栏位置被系统记住，重复启动不堆重复图标。
        statusItem.autosaveName = "local.sheng.status-monitor.statusItem"
        statusItem.button?.font = .systemFont(ofSize: 13)
        statusItem.button?.imagePosition = .imageLeading

        let menu = NSMenu()
        menu.delegate = self
        func header(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: NSFont.boldSystemFont(ofSize: 12),
                             .foregroundColor: NSColor.secondaryLabelColor])
            menu.addItem(item)
        }
        func add(_ title: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return item
        }
        header("电池与充电")
        itemBattery = add("电量：--")
        itemCharger = add("PD 充电：--")
        itemHeat = add("热不热：--")
        menu.addItem(.separator())
        header("性能")
        itemCPU = add("CPU 占用：--")
        itemMemory = add("内存：--")
        itemSwap = add("swap（借用的硬盘空间）：--")
        menu.addItem(.separator())
        header("显示与系统")
        itemDisplay = add("刷新率：--")
        itemUptime = add("开机时长：--")
        menu.addItem(.separator())
        header("优化建议")
        itemSuggest1 = add("一切正常，不用做什么。")
        itemSuggest2 = add("")
        itemSuggest2.isHidden = true
        menu.addItem(.separator())
        header("swap（硬盘当内存）")
        itemSwapEnable = NSMenuItem(title: "开启 swap", action: #selector(swapEnableTapped), keyEquivalent: "")
        itemSwapEnable.target = self; menu.addItem(itemSwapEnable)
        itemSwapDiagnose = NSMenuItem(title: "swap 诊断", action: #selector(swapDiagnoseTapped), keyEquivalent: "")
        itemSwapDiagnose.target = self; menu.addItem(itemSwapDiagnose)
        itemSwapWidget = NSMenuItem(title: "隐藏桌面 swap 小部件", action: #selector(swapWidgetToggled), keyEquivalent: "")
        itemSwapWidget.target = self; menu.addItem(itemSwapWidget)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出状态小助手",
                              action: #selector(quitTapped),
                              keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu

        buildSwapWidget() // 桌面小部件默认可见（偏好关掉过才隐藏）
        _ = cpu.sample()  // 先采一次，之后才有差值
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) {
            [weak self] _ in self?.refresh()
        }
        timer?.tolerance = 2 // 降待机唤醒
    }

    // MARK: 桌面 swap 小部件（默认桌面可见）
    var swapWidgetVisible: Bool {
        get {
            let d = UserDefaults.standard
            return d.object(forKey: "swapWidgetVisible") == nil
                ? true : d.bool(forKey: "swapWidgetVisible") // 默认可见
        }
        set { UserDefaults.standard.set(newValue, forKey: "swapWidgetVisible") }
    }
    func buildSwapWidget() {
        let w: CGFloat = 300, h: CGFloat = 118
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = false
        panel.level = .normal // 桌面层：不盖住应用窗口，桌面上可见
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear; panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true // 拖空白处挪位置
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        root.material = .hudWindow; root.blendingMode = .behindWindow
        root.state = .active; root.wantsLayer = true
        root.layer?.cornerRadius = 18; root.layer?.masksToBounds = true
        widgetLabel = NSTextField(wrappingLabelWithString: "swap 硬盘内存：--")
        widgetLabel.frame = NSRect(x: 14, y: 58, width: w - 28, height: 52)
        widgetLabel.font = NSFont.boldSystemFont(ofSize: 17)
        widgetLabel.textColor = .labelColor
        widgetLabel.maximumNumberOfLines = 3
        widgetLabel.setAccessibilityLabel("swap 硬盘内存状态")
        root.addSubview(widgetLabel)
        func widgetButton(_ title: String, _ x: CGFloat, _ sel: Selector) -> NSButton {
            let b = NSButton(frame: NSRect(x: x, y: 12, width: (w - 36) / 2, height: 40))
            b.title = title; b.bezelStyle = .rounded
            b.font = NSFont.boldSystemFont(ofSize: 16)
            b.target = self; b.action = sel
            b.setAccessibilityLabel(title)
            root.addSubview(b); return b
        }
        widgetEnableButton = widgetButton("开启 swap", 12, #selector(swapEnableTapped))
        _ = widgetButton("诊断", 24 + (w - 36) / 2, #selector(swapDiagnoseTapped))
        panel.contentView = root
        widgetPanel = panel
        // 位置记忆：拖到哪记住哪；没有记忆放桌面右上（避开胶囊底部/键盘）
        let d = UserDefaults.standard
        if d.bool(forKey: "swapWidgetHasOrigin") {
            panel.setFrameOrigin(NSPoint(x: d.double(forKey: "swapWidgetX"),
                                         y: d.double(forKey: "swapWidgetY")))
        } else if let v = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: v.maxX - w - 16, y: v.maxY - h - 16))
        }
        clampWidget()
        NotificationCenter.default.addObserver(
            self, selector: #selector(widgetMoved),
            name: NSWindow.didMoveNotification, object: panel)
        updateSwapWidgetVisibility()
    }
    func clampWidget() {
        guard let panel = widgetPanel, let v = NSScreen.main?.visibleFrame else { return }
        var o = panel.frame.origin
        o.x = min(max(o.x, v.minX), max(v.minX, v.maxX - panel.frame.width))
        o.y = min(max(o.y, v.minY), max(v.minY, v.maxY - panel.frame.height))
        panel.setFrameOrigin(o)
    }
    @objc func widgetMoved() {
        clampWidget()
        let d = UserDefaults.standard
        d.set(Double(widgetPanel.frame.origin.x), forKey: "swapWidgetX")
        d.set(Double(widgetPanel.frame.origin.y), forKey: "swapWidgetY")
        d.set(true, forKey: "swapWidgetHasOrigin")
    }
    func updateSwapWidgetVisibility() {
        if swapWidgetVisible { widgetPanel?.orderFrontRegardless() }
        else { widgetPanel?.orderOut(nil) }
        itemSwapWidget?.title = swapWidgetVisible ? "隐藏桌面 swap 小部件" : "显示桌面 swap 小部件"
    }
    @objc func swapWidgetToggled() {
        swapWidgetVisible = !swapWidgetVisible
        updateSwapWidgetVisibility()
    }
    /// 找 swap.sh（与胶囊同一查找顺序，找不到如实提示不乱执行）
    func findSwapScript() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [home.appendingPathComponent("sheng-tools"),
                     home.appendingPathComponent("Applications"),
                     URL(fileURLWithPath: "/Applications"),
                     Bundle.main.bundleURL.deletingLastPathComponent()]
        for root in roots {
            for name in ["oppo-adapt/swap.sh", "swap.sh", "scripts/oppo-adapt/swap.sh"] {
                let u = root.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: u.path) { return u }
            }
        }
        return nil
    }
    /// 跑 swap.sh 子命令（后台+超时，不卡界面；输出回主线程）
    func runSwapScript(_ cmd: String, done: @escaping (String, Int32) -> Void) {
        guard let url = findSwapScript() else {
            done("没找到 swap.sh。请把工具放到 ~/sheng-tools 文件夹里再点。", -1); return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [url.path, cmd]
            let pipe = Pipe(); proc.standardOutput = pipe; proc.standardError = pipe
            do { try proc.run() } catch {
                DispatchQueue.main.async { done("swap.sh 启动失败。", -1) }; return
            }
            let killer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit(); killer.cancel()
            let text = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async { done(text, proc.terminationStatus) }
        }
    }
    @objc func swapEnableTapped() {
        if swapBusy { return }
        swapBusy = true
        widgetLabel?.stringValue = "swap 硬盘内存：正在开启，请等几秒……"
        widgetEnableButton?.isEnabled = false
        runSwapScript("enable") { [weak self] out, status in
            guard let self else { return }
            self.swapBusy = false
            self.widgetEnableButton?.isEnabled = true
            self.pagerCheckedAt = .distantPast // 强制重查 pager
            self.refresh()
            if status != 0 {
                self.showSwapSummary("swap 没开起来\n\n" + Self.swapConclusion(out))
            }
        }
    }
    @objc func swapDiagnoseTapped() {
        if swapBusy { return }
        swapBusy = true
        runSwapScript("status") { [weak self] out, _ in
            guard let self else { return }
            self.swapBusy = false
            self.pagerCheckedAt = .distantPast
            self.refresh()
            self.showSwapSummary("swap 诊断\n\n" + Self.swapConclusion(out)
                                 + "\n\n" + out)
        }
    }
    /// 从 swap.sh 输出提取结论行（SWAP_DIAG_CODE + 结论），AI/人都能判断
    static func swapConclusion(_ out: String) -> String {
        var lines: [String] = []
        for line in out.components(separatedBy: "\n") {
            if line.hasPrefix("结论：") || line.hasPrefix("SWAP_DIAG_CODE=")
                || line.hasPrefix("判断：") { lines.append(line) }
        }
        return lines.isEmpty ? "没有结论行，把下面完整输出发给帮你的人看。"
                             : lines.joined(separator: "\n")
    }
    func showSwapSummary(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "swap（硬盘当内存）"
        alert.informativeText = String(text.prefix(3000))
        alert.addButton(withTitle: "知道了")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    /// pager 状态缓存 30 秒，避免每轮刷新都起进程
    func currentPager() -> Bool? {
        if Date().timeIntervalSince(pagerCheckedAt) < 30 { return cachedPager }
        cachedPager = pagerRunning(); pagerCheckedAt = Date()
        return cachedPager
    }

    @objc func quitTapped() { NSApp.terminate(nil) }

    var menuOpen = false
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true; refresh() }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    /// 菜单栏电池图标：按电量分档，充电带闪电；系统没这个图标就退回纯文字
    func batteryIcon(_ b: Battery?) -> NSImage? {
        let name: String
        if let b, b.charging || b.onAC {
            name = "battery.100.bolt"
        } else if let b {
            switch b.percent {
            case 88...100: name = "battery.100"
            case 63...87: name = "battery.75"
            case 38...62: name = "battery.50"
            case 13...37: name = "battery.25"
            default: name = "battery.0"
            }
        } else {
            name = "battery.50"
        }
        let img = NSImage(systemSymbolName: name,
                          accessibilityDescription: "电量")
        img?.isTemplate = true // 跟随菜单栏深浅色
        return img
    }

    func refresh() {
        let battery = readBattery()
        let heat = readHeat()
        let charger = readCharger()

        // 菜单栏：图标 + 电量% + 热状态，紧凑一眼看清
        let battText = battery.map { "\($0.percent)%" } ?? "--"
        let heatText = heat?.text ?? "--"
        statusItem.button?.image = batteryIcon(battery)
        statusItem.button?.title = "\(battText) · \(heatText)"
        statusItem.button?.setAccessibilityLabel(
            "电量 \(battText)，热状态 \(heatText)")

        if let b = battery {
            var extra = ""
            if b.charging { extra = "（充电中）" }
            else if b.onAC { extra = "（插着电）" }
            itemBattery.title = "电量：\(bar(b.percent)) \(b.percent)%\(extra)"
        } else {
            itemBattery.title = "电量：\(bar(nil)) --（读不到）"
        }
        itemCharger.title = chargerText(charger)
        itemHeat.title = "热不热：\(heat?.text ?? "--（读不到）")"
        itemDisplay.title = displayText()
        // 桌面小部件常显：菜单没打开也更新 swap 状态（sysctl 便宜，
        // pager 检查有 30 秒缓存），桌面一眼看到开关状态和用量。
        let swapNow = readSwap()
        let pagerNow = currentPager()
        if !swapBusy {
            widgetLabel?.stringValue = swapWidgetText(swapNow, pager: pagerNow)
        }
        let swapOn = swapState(swapNow, pager: pagerNow) != .off
            && swapState(swapNow, pager: pagerNow) != .unknown
        widgetEnableButton?.title = swapOn ? "swap 已开启" : "开启 swap"
        widgetEnableButton?.isEnabled = !swapOn && !swapBusy
        itemSwapEnable?.title = swapOn ? "swap 已开启" : "开启 swap"
        itemSwapEnable?.isEnabled = !swapOn && !swapBusy
        // 菜单没打开时不采 CPU/内存/swap（没人看，省电）；打开瞬间 menuWillOpen 会补采。
        // cpu.sample 需连续差值：菜单打开期间每5秒采，关着时跳过不影响下次打开的差值口径（间隔变长仍是平均占用）。
        guard menuOpen else { return }
        let cpuPct = cpu.sample()
        itemCPU.title = cpuPct.map { "CPU 占用：\(bar($0)) \($0)%" }
            ?? "CPU 占用：\(bar(nil)) --"
        let memory = readMemory()
        itemMemory.title = memory.map {
            "内存：\(bar($0.percent)) \($0.text)" +
            ($0.percent.map { "（\($0)%）" } ?? "")
        } ?? "内存：\(bar(nil)) --"
        let swap = swapNow
        itemSwap.title = swapText(swap, pager: pagerNow)
        itemUptime.title = "开机时长：\(readUptime())"
        let tips = suggestions(battery: battery, charger: charger, heat: heat,
                               cpu: cpuPct, memory: memory, swap: swap,
                               hz: displayHz())
        itemSuggest1.title = "💡 " + (tips.first ?? "一切正常，不用做什么。")
        if tips.count > 1 {
            itemSuggest2.title = "💡 " + tips[1]
            itemSuggest2.isHidden = false
        } else {
            itemSuggest2.isHidden = true
        }
    }
}

// 单实例：已有实例在跑就激活它并退出，菜单栏不堆两个状态图标。
// 竞态处理：两个实例几乎同时启动时都会看到对方，若都退出就一个
// 都不剩；以 pid 最小者为准——有比自己 pid 更小的实例才退出
// （它留下），自己最小就留下（对方会退出），不会双双退出。
let myPID = ProcessInfo.processInfo.processIdentifier
let others = NSRunningApplication.runningApplications(withBundleIdentifier: kBundleID)
    .filter { $0.processIdentifier != myPID }
if let existing = others.min(by: { $0.processIdentifier < $1.processIdentifier }),
   existing.processIdentifier < myPID {
    _ = existing.activate(options: [.activateIgnoringOtherApps])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)  // 只在菜单栏，不占 Dock
app.run()
