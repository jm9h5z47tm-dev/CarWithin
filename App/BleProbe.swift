import UIKit
import CoreBluetooth

/// 蓝牙探针：扫描车边 BLE 设备，读取所有可读特征值并订阅 notify，
/// 用于判断租电电池是否通过 BLE 暴露数据（诊断构建专用）。
final class BleProbeViewController: UIViewController, CBCentralManagerDelegate,
    CBPeripheralDelegate, UITableViewDataSource, UITableViewDelegate {

    private let onLog: (String) -> Void
    private var central: CBCentralManager?
    private var found: [(p: CBPeripheral, name: String, rssi: Int)] = []
    private var seen = Set<UUID>()
    private var connecting = Set<UUID>()
    private let table = UITableView()
    private let logView = UITextView()
    private let status = UILabel()
    private var scanTimer: Timer?
    private var scanning = false

    private static let uartService = CBUUID(string: "49535343-FE7D-4AE5-8FA9-9FAFD205E455")

    init(onLog: @escaping (String) -> Void) {
        self.onLog = onLog
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "BLE 探针"

        status.text = "初始化蓝牙…"
        status.font = .systemFont(ofSize: 12)
        status.numberOfLines = 2
        status.translatesAutoresizingMaskIntoConstraints = false

        let btnScan = UIButton(type: .system)
        btnScan.setTitle("扫描 30 秒", for: .normal)
        btnScan.addTarget(self, action: #selector(startScan), for: .touchUpInside)
        let btnConnect = UIButton(type: .system)
        btnConnect.setTitle("连接最强 6 台", for: .normal)
        btnConnect.addTarget(self, action: #selector(connectTop), for: .touchUpInside)
        let btnClear = UIButton(type: .system)
        btnClear.setTitle("清空", for: .normal)
        btnClear.addTarget(self, action: #selector(clearAll), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [btnScan, btnConnect, btnClear])
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false

        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "c")
        table.translatesAutoresizingMaskIntoConstraints = false
        table.rowHeight = 44

        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        logView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(status)
        view.addSubview(stack)
        view.addSubview(table)
        view.addSubview(logView)
        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            table.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.32),
            logView.topAnchor.constraint(equalTo: table.bottomAnchor, constant: 4),
            logView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            logView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            logView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .done,
                                                           target: self, action: #selector(close))
        central = CBCentralManager(delegate: self, queue: .main)
        log("BLE 探针已打开")
    }

    @objc private func close() {
        central?.stopScan()
        for (p, _, _) in found where p.state == .connected { central?.cancelPeripheralConnection(p) }
        dismiss(animated: true)
    }

    private func log(_ s: String) {
        let line = "\(Self.ts()) \(s)"
        onLog("[BLE探针] \(s)")
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.logView.text = (self.logView.text ?? "") + line + "\n"
            let bottom = NSRange(location: (self.logView.text as NSString).length, length: 0)
            self.logView.scrollRangeToVisible(bottom)
        }
    }

    private static func ts() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: Date())
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn:
            status.text = "蓝牙已开启，点「扫描 30 秒」"
            log("central poweredOn")
        case .unauthorized:
            status.text = "蓝牙权限被拒绝（检查 设置→隐私）"
            log("central unauthorized")
        default:
            status.text = "蓝牙状态：\(c.state.rawValue)"
        }
    }

    @objc private func startScan() {
        guard let central = central, central.state == .poweredOn else { return }
        found.removeAll(); seen.removeAll(); table.reloadData()
        scanning = true
        status.text = "扫描中… 已发现 0"
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        log("开始扫描 30 秒（不过滤服务）")
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            self?.stopScan()
        }
    }

    private func stopScan() {
        central?.stopScan()
        scanning = false
        status.text = "扫描结束，发现 \(found.count) 台（点「连接最强 6 台」）"
        log("扫描结束，共 \(found.count) 台")
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard !seen.contains(p.identifier) else { return }
        seen.insert(p.identifier)
        let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "(无名)"
        found.append((p, name, rssi.intValue))
        found.sort { $0.rssi > $1.rssi }
        table.reloadData()
        status.text = "扫描中… 已发现 \(found.count)"
        if rssi.intValue > -75 || name.uppercased().contains("HBB") || name.uppercased().contains("ZEEHO") {
            log("发现 \(name) rssi=\(rssi.intValue) id=\(p.identifier.uuidString.prefix(8))")
        }
    }

    @objc private func connectTop() {
        guard let central = central else { return }
        let targets = found.prefix(6)
        log("连接最强 \(targets.count) 台")
        for item in targets {
            if item.p.state == .connected { continue }
            connecting.insert(item.p.identifier)
            central.connect(item.p, options: nil)
        }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        connecting.remove(p.identifier)
        log("已连接 \(p.name ?? "(无名)") \(p.identifier.uuidString.prefix(8))")
        p.delegate = self
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("连接失败 \(p.name ?? "?"): \(error?.localizedDescription ?? "?")")
    }

    func centralManager(_ c: CBCentralManager, didDisconnect p: CBPeripheral, error: Error?) {
        log("断开 \(p.name ?? "?"): \(error?.localizedDescription ?? "正常")")
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else { log("discoverServices 错误: \(error!)"); return }
        for s in p.services ?? [] {
            log("服务 \(s.uuid.uuidString)")
            p.discoverCharacteristics(nil, for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard error == nil else { return }
        for ch in s.characteristics ?? [] {
            var props: [String] = []
            if ch.properties.contains(.read) { props.append("read") }
            if ch.properties.contains(.write) { props.append("write") }
            if ch.properties.contains(.writeWithoutResponse) { props.append("writeNR") }
            if ch.properties.contains(.notify) { props.append("notify") }
            if ch.properties.contains(.indicate) { props.append("indicate") }
            log("  特征 \(ch.uuid.uuidString) [\(props.joined(separator: ","))]")
            if ch.properties.contains(.read) { p.readValue(for: ch) }
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                p.setNotifyValue(true, for: ch)
            }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard error == nil, let d = ch.value else { return }
        let hex = d.prefix(48).map { String(format: "%02x", $0) }.joined()
        let txt = String(data: d, encoding: .utf8)?.replacingOccurrences(of: "\n", with: "\\n") ?? ""
        log("值 \(ch.uuid.uuidString.prefix(8)) \(d.count)B \(hex)\(txt.isEmpty ? "" : " | \(txt.prefix(60))")")
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        log("写入完成 \(ch.uuid.uuidString.prefix(8)) err=\(error?.localizedDescription ?? "nil")")
    }

    @objc private func clearAll() {
        found.removeAll(); seen.removeAll(); table.reloadData()
        logView.text = ""
        status.text = "已清空"
    }

    func tableView(_ t: UITableView, numberOfRowsInSection section: Int) -> Int { found.count }

    func tableView(_ t: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = t.dequeueReusableCell(withIdentifier: "c", for: indexPath)
        let item = found[indexPath.row]
        cell.textLabel?.text = String(format: "%@  %d dBm", item.name, item.rssi)
        cell.textLabel?.font = .systemFont(ofSize: 12)
        return cell
    }

    func tableView(_ t: UITableView, didSelectRowAt indexPath: IndexPath) {
        t.deselectRow(at: indexPath, animated: true)
        let p = found[indexPath.row].p
        log("手动连接 \(p.name ?? "?")")
        central?.connect(p, options: nil)
    }
}

enum BleProbePresenter {
    private static var presented = false

    static func presentIfNeeded(from host: UIViewController, onLog: @escaping (String) -> Void) {
        guard !presented else { return }
        guard let flag = Bundle.main.object(forInfoDictionaryKey: "BleProbeAutoStart") else { return }
        let enabled: Bool
        if let b = flag as? Bool { enabled = b } else if let n = flag as? NSNumber { enabled = n.boolValue } else { enabled = false }
        guard enabled else { return }
        presented = true
        let vc = BleProbeViewController(onLog: onLog)
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .fullScreen
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            host.present(nav, animated: true)
        }
    }
}
