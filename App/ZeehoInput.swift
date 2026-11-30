// 极核（ZEEHO）仪表输入事件：车把/仪表实体按键与仪表屏触摸/反控。
// 6.2 寸旧栈（Zeeho62Legacy）与共用 PXC 栈（TailingConnection：SE+/AE2/AE4i Pro+）
// 都通过这里解析同一套 ECSDK 载荷，再交给 NativeReceiver 映射为 CarPlay HID。
import Foundation

/// 仪表在投屏期间上报的输入事件。
/// - button：控制通道 `0x10350`，载荷为 `EC_BTN_*` 按键码。
/// - touch：媒体控制通道 `0x20`，载荷为 `type/x/y/slot` 四字段（仪表屏触摸回传）。
enum ZeehoInputEvent {
    case button(code: Int, type: Int)
    case touch(x: Int, y: Int, slot: Int, down: Bool)
    /// 媒体控制通道 `0x20` 的系统键事件（`eventType == 4`），载荷低 16 位是事件类型、
    /// 第 8–9 字节是小端 `keyValue`（ZYNPG_JH 实车抓包：0x0412 = 主页，0x0414 = 返回）。
    case systemKey(keyValue: Int)
    /// 控制通道 `0x10490`：车机把焦点切回前台，等同 CarPlay 主页。
    case switchFront
}

/// ECSDK `ECBtnCode` 常量，与极核车机固件一致。
enum ZeehoButtonCode {
    static let talkie = 0x1010
    static let navigation = 0x1020
    static let voiceAssistant = 0x1030
    static let musicPlay = 0x1040
    static let musicNext = 0x1041
    static let musicPrevious = 0x1042
    static let musicPause = 0x1043
    static let musicStop = 0x1044
    static let musicPlayPause = 0x1047
    static let volumeUp = 0x1050
    static let volumeDown = 0x1051
    static let topLeft = 0x1060
    static let topRight = 0x1061
    static let bottomLeft = 0x1062
    static let bottomRight = 0x1063
    static let mode = 0x1070
    static let appFront = 0x1080
    static let appBack = 0x1090
    static let focusBackward = 0x1101
    static let focusForward = 0x1102
    static let focusLeft = 0x1103
    static let focusRight = 0x1104
    static let focusUp = 0x1105
    static let focusDown = 0x1106
    static let focusEnter = 0x1107
    static let parallelWorldMenu = 0x1200
    static let parallelWorldHome = 0x1201
    static let parallelWorldBack = 0x1202
    static let telephonyAnswer = 0x1300
    static let telephonyHangup = 0x1301
    static let telephonyMute = 0x1302
    static let systemHome = 0x2010
    static let systemBack = 0x2012
    // 实车把件（ZYNPG_JH 抓包）
    static let keyReturn = 0x0414
    static let knobUp = 0x1050
    static let knobDown = 0x1051

    /// `EC_BTN_TYPE_*`：0 = 抬起，其余为按下/重复。
    static let typeUp = 0
}

enum ZeehoInputParsing {
    /// 按键载荷：多数固件是 JSON `{"code": EC_BTN_*, "type": EC_BTN_TYPE_*}`，
    /// 个别固件把 `code/type` 作为两个小端 16 位字段直接放在前 4 字节。
    static func parseButton(_ payload: Data) -> (code: Int, type: Int)? {
        if let object = try? TailingProtocol.object(payload) {
            let code = (object["code"] as? Int) ?? (object["key"] as? Int) ?? (object["btnCode"] as? Int)
            let type = (object["type"] as? Int) ?? 2
            if let code { return (code, type) }
        }
        if payload.count >= 4 {
            return (Int(payload.uint16LE(0)), Int(payload.uint16LE(2)))
        }
        return nil
    }

    /// 触摸载荷：ECSDK 为 `type, x, y, slot` 四个小端字段；部分构建会在前面加
    /// 8 字节 CmdBase 头，所以两个偏移都试。
    static func parseTouch(_ payload: Data) -> (x: Int, y: Int, slot: Int, down: Bool)? {
        for base in [0, 8] where payload.count >= base + 8 {
            let type = Int(payload.uint16LE(base))
            let x = Int(payload.uint16LE(base + 2))
            let y = Int(payload.uint16LE(base + 4))
            let slot = Int(payload.uint16LE(base + 6))
            guard (0...4).contains(type), x <= 2_048, y <= 1_024 else { continue }
            switch type {
            case 0, 3: return (x, y, slot, false) // EC_TOUCH_UP / PXC up
            case 1, 2: return (x, y, slot, true)  // EC_TOUCH_DOWN / MOVE
            default: return nil
            }
        }
        return nil
    }

    /// 媒体控制通道 `0x20` 的屏幕事件头：`eventType` 在偏移 0（小端 16 位），
    /// `keyValue` 在偏移 8（小端 16 位）。`eventType == 4` 表示系统键而非触摸。
    static func parseScreenEvent(_ payload: Data) -> (eventType: Int, keyValue: Int)? {
        guard payload.count >= 10 else { return nil }
        let type = Int(Int16(bitPattern: payload.uint16LE(0)))
        let key = Int(Int16(bitPattern: payload.uint16LE(8)))
        return (type, key)
    }

    /// 诊断用：把载荷渲染成 JSON 文本（失败时退化为十六进制），限长以便读日志。
    static func describe(_ payload: Data, limit: Int = 400) -> String {
        if let text = String(data: payload, encoding: .utf8) {
            let compact = text.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            return String(compact.prefix(limit))
        }
        let hex = payload.prefix(96).map { String(format: "%02x", $0) }.joined(separator: " ")
        return hex + (payload.count > 96 ? " …" : "")
    }
}

/// 极核按键码 → CarPlay HID 动作。
/// 音量键（0x1050/0x1051）在 CarPlay HID 里没有独立通道，保持不映射。
enum ZeehoButtonMapping {
    /// `0x20` 系统键的 `keyValue` 映射（ZYNPG_JH 实车码表）。
    static func control(forSystemKey keyValue: Int) -> CarPlayControl? {
        switch keyValue {
        case 0x0412: return .home
        case 0x0414: return .back
        default: return nil
        }
    }

    static func control(for code: Int) -> CarPlayControl? {
        switch code {
        // ZYNPG_JH 在真机 6.2 吋上抓到的把件码：上=0x1050、下=0x1051、SET=0x1070、
        // 返回=0x0414（另有 0x1030 为 * 键）。早期 0x1070 被当成「模式/主页」，
        // 在四键把件上其实是 SET，按一下会直接跳回首页、在导航中很危险。
        case ZeehoButtonCode.keyReturn:
            return .back
        case ZeehoButtonCode.knobUp:
            return .knobPrevious
        case ZeehoButtonCode.knobDown:
            return .knobNext
        case ZeehoButtonCode.mode:
            return .select
        case ZeehoButtonCode.navigation, ZeehoButtonCode.appFront,
             ZeehoButtonCode.parallelWorldHome, ZeehoButtonCode.systemHome:
            return .home
        case ZeehoButtonCode.appBack, ZeehoButtonCode.parallelWorldBack, ZeehoButtonCode.systemBack:
            return .back
        case ZeehoButtonCode.voiceAssistant, ZeehoButtonCode.talkie:
            return .siri
        case ZeehoButtonCode.musicPlay, ZeehoButtonCode.musicPause, ZeehoButtonCode.musicStop,
             ZeehoButtonCode.musicPlayPause:
            return .playPause
        case ZeehoButtonCode.musicNext:
            return .next
        case ZeehoButtonCode.musicPrevious:
            return .previous
        case ZeehoButtonCode.topLeft, ZeehoButtonCode.bottomLeft, ZeehoButtonCode.focusBackward,
             ZeehoButtonCode.focusLeft, ZeehoButtonCode.focusUp:
            return .knobPrevious
        case ZeehoButtonCode.topRight, ZeehoButtonCode.bottomRight, ZeehoButtonCode.focusForward,
             ZeehoButtonCode.focusRight, ZeehoButtonCode.focusDown:
            return .knobNext
        case ZeehoButtonCode.focusEnter:
            return .select
        case ZeehoButtonCode.telephonyAnswer:
            return .hookSwitch
        default:
            return nil
        }
    }
}
