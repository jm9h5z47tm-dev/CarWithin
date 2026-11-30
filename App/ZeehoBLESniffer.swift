import Foundation
import CoreBluetooth

/// 极核把件按键诊断：投屏期间扫描 BLE，记录广播、服务、特征值与通知原始字节。
/// 只做被动观察（订阅通知），不向任何特征值写入，也不保存任何数据。
final class ZeehoBLESniffer: NSObject {
    static let shared = ZeehoBLESniffer()

    private let queue = DispatchQueue(label: "CarWithin.zeeho.ble")
    private var central: CBCentralManager?
    private var logHandler: ((String) -> Void)?
    private var active = false
    private var candidates: [UUID: (peripheral: CBPeripheral, name: String?, rssi: Int, connectable: Bool, zeeho: Bool)] = [:]
    private var connected: [UUID: CBPeripheral] = [:]
    private var lastPayload: [String: Data] = [:]
    private var repeatCount: [String: Int] = [:]
    private var connectWork: DispatchWorkItem?
    private var suppressed = 0

    private func emit(_ text: String) {
        logHandler?("极核BLE侦测：\(text)")
    }

    func start(reason: String, log: @escaping (String) -> Void) {
        queue.async { [weak self] in
            guard let self, !self.active else { return }
            self.active = true
            self.logHandler = log
            self.emit("开始扫描（\(reason)）")
            if let central = self.central {
                if central.state == .poweredOn { self.beginScan() }
            } else {
                self.central = CBCentralManager(delegate: self, queue: self.queue,
                                                options: [CBCentralManagerOptionShowPowerAlertKey: false])
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, self.active else { return }
            self.active = false
            self.connectWork?.cancel()
            self.connectWork = nil
            self.central?.stopScan()
            for (_, peripheral) in self.connected { self.central?.cancelPeripheralConnection(peripheral) }
            self.connected.removeAll()
            self.candidates.removeAll()
            self.lastPayload.removeAll()
            self.repeatCount.removeAll()
            self.emit("已停止")
        }
    }

    private func beginScan() {
        guard let central else { return }
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        let work = DispatchWorkItem { [weak self] in self?.connectStrongest() }
        connectWork = work
        queue.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func connectStrongest() {
        guard let central else { return }
        central.stopScan()
        // 疑似极核车身的广播（含 ZEEHO BLE 服务 UUID 家族）优先连接，其后再按信号强度。
        let sorted = candidates.values.sorted {
            if $0.zeeho != $1.zeeho { return $0.zeeho }
            return $0.rssi > $1.rssi
        }
        let targets = sorted.prefix(6).filter { $0.connectable && ($0.zeeho || $0.rssi > -95) }
        emit("3 秒窗口结束，共 \(candidates.count) 台设备；连接最强 \(targets.count) 台做特征值探测，并继续扫描 40 秒")
        for item in targets {
            guard connected[item.peripheral.identifier] == nil else { continue }
            connected[item.peripheral.identifier] = item.peripheral
            item.peripheral.delegate = self
            central.connect(item.peripheral, options: nil)
        }
    }

    /// 极核 App（反编译 `zeehowebnext`）使用的车身 BLE 服务 UUID 家族：
    /// 服务 `0000B354-D6D8-C7EC-BDF0-EAB1BFC6BCBC`，特征 `B356/B357`，另有 `B555`。
    /// 广播里只要出现同一后缀的 128 位 UUID，就判定为疑似极核车身。
    static let zeehoUUIDSuffix = "D6D8-C7EC-BDF0-EAB1BFC6BCBC"

    static func isZeehoService(_ value: String) -> Bool {
        value.uppercased().hasSuffix(zeehoUUIDSuffix)
    }

    static func hasZeehoService(_ data: [String: Any]) -> Bool {
        guard let services = data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] else { return false }
        return services.contains { isZeehoService($0.uuidString) }
    }

    private static func hex(_ data: Data, limit: Int = 48) -> String {
        data.prefix(limit).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func summarise(_ data: [String: Any]) -> String {
        var parts: [String] = []
        if let name = data[CBAdvertisementDataLocalNameKey] as? String { parts.append("name=\(name)") }
        if let services = data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            parts.append("services=" + services.map(\.uuidString).joined(separator: ","))
        }
        if let manufacturer = data[CBAdvertisementDataManufacturerDataKey] as? Data {
            parts.append("mfg=" + hex(manufacturer, limit: 16))
        }
        if let tx = data[CBAdvertisementDataTxPowerLevelKey] as? NSNumber { parts.append("tx=\(tx)") }
        if let connectable = data[CBAdvertisementDataIsConnectable] as? NSNumber {
            parts.append("connectable=\(connectable.boolValue)")
        }
        return parts.joined(separator: " ")
    }
}

extension ZeehoBLESniffer: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            emit("蓝牙已就绪")
            beginScan()
        case .unauthorized: emit("蓝牙未授权（设置 → 隐私 → 蓝牙 → Ae6play）")
        case .poweredOff: emit("蓝牙已关闭")
        case .unsupported: emit("本机不支持蓝牙")
        default: emit("蓝牙状态 \(central.state.rawValue)")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let identifier = peripheral.identifier
        let summary = Self.summarise(advertisementData)
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? true
        let zeehoLike = Self.hasZeehoService(advertisementData)
        let isNew = candidates[identifier] == nil
        candidates[identifier] = (peripheral, name, RSSI.intValue, connectable, zeehoLike)
        guard isNew else { return }
        let upper = (name ?? "").uppercased()
        if zeehoLike {
            emit("★ 疑似极核车身 BLE：\(name ?? "(无名)") rssi=\(RSSI.intValue) \(summary)")
            return
        }
        let interesting = RSSI.intValue > -85
            || upper.contains("ZEE") || upper.contains("AE6") || upper.contains("CFDL")
            || upper.contains("E6") || upper.contains("VIN") || upper.contains("CFMOTO")
        if interesting {
            emit("发现 \(name ?? "(无名)") rssi=\(RSSI.intValue) \(summary)")
        } else {
            suppressed += 1
            if suppressed % 40 == 0 { emit("（远处设备 \(suppressed) 台已略过，只列出 -85 dBm 内或名字可疑的）") }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        emit("已连接 \(peripheral.name ?? peripheral.identifier.uuidString)")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connected[peripheral.identifier] = nil
        emit("连接失败 \(peripheral.name ?? peripheral.identifier.uuidString)：\(error?.localizedDescription ?? "未知")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        connected[peripheral.identifier] = nil
        emit("连接断开 \(peripheral.name ?? peripheral.identifier.uuidString)")
    }
}

extension ZeehoBLESniffer: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            emit("查服务失败 \(peripheral.name ?? "?"): \(error.localizedDescription)")
            return
        }
        for service in peripheral.services ?? [] {
            let mark = Self.isZeehoService(service.uuid.uuidString) ? "★ 极核服务 " : "服务 "
            emit(mark + service.uuid.uuidString)
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            emit("查特征失败 \(service.uuid.uuidString): \(error.localizedDescription)")
            return
        }
        for characteristic in service.characteristics ?? [] {
            var flags: [String] = []
            let properties = characteristic.properties
            if properties.contains(.read) { flags.append("read") }
            if properties.contains(.write) { flags.append("write") }
            if properties.contains(.writeWithoutResponse) { flags.append("writeNR") }
            if properties.contains(.notify) {
                flags.append("notify")
                peripheral.setNotifyValue(true, for: characteristic)
            }
            if properties.contains(.indicate) {
                flags.append("indicate")
                peripheral.setNotifyValue(true, for: characteristic)
            }
            emit("特征 \(characteristic.uuid.uuidString) [\(flags.joined(separator: ","))]")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value, !value.isEmpty else { return }
        let key = peripheral.identifier.uuidString + "#" + characteristic.uuid.uuidString
        if lastPayload[key] == value {
            repeatCount[key, default: 0] += 1
            if repeatCount[key]! % 20 == 0 {
                emit("通知 \(characteristic.uuid.uuidString) 重复 \(repeatCount[key]!) 次（载荷不变）")
            }
            return
        }
        lastPayload[key] = value
        repeatCount[key] = 1
        emit("通知 \(characteristic.uuid.uuidString) \(value.count) 字节: \(Self.hex(value))")
    }
}
