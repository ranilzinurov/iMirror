// Adapted from xhoantran/iphone-use bc0fe36 (MIT, NewWave AI). See Resources/iPhoneUse-LICENSE.txt.
import CoreBluetooth
import Foundation

/// The Mac as a BLE pointer (HID over GATT). Classic Bluetooth HID is out:
/// bluetoothd owns L2CAP PSM 17 and 19 on current macOS.
final class HIDPeripheral: NSObject, CBPeripheralManagerDelegate {


    let localName = "iMirror"

    private var manager: CBPeripheralManager!
    private var servicesToAdd: [CBMutableService] = []
    private var published = false

    private var inputs: [ReportID: CBMutableCharacteristic] = [:]

    private var controlPoint: CBMutableCharacteristic!
    private var protocolMode: CBMutableCharacteristic!
    private var batteryLevel: CBMutableCharacteristic!
    private var serviceChanged: CBMutableCharacteristic!

    private var centrals: [UUID: CBCentral] = [:]
    private var subscriptions: [UUID: Set<ObjectIdentifier>] = [:]
    private var serviceChangedSent = Set<UUID>()
    private var outbox: [(CBMutableCharacteristic, Data, [CBCentral]?)] = []

    private(set) var state = "Запуск" { didSet { changed?(state) } }
    var changed: ((String) -> Void)?
    private(set) var target: UUID?
    var connected: Bool { target != nil }
    private var lastPoint: [UInt8]?
    private var wheel = WheelTicks()

    private var reports = MouseReports()
    private var timer: DispatchWorkItem?

    func begin(_ point: [UInt8]) -> Bool {
        guard target != nil else { return false }
        // Discard stale wheel reports before positioning for a click.
        outbox.removeAll { $0.0 === inputs[.absolutePointer] || $0.0 === inputs[.relativeMouse] }
        lastPoint = nil
        reports.begin(point)
        pumpMouse()
        return true
    }

    func move(_ point: [UInt8]) {
        reports.move(point)
        pumpMouse()
    }

    func finish() {
        reports.finish()
        pumpMouse()
    }

    func cancelMouse() {
        timer?.cancel()
        timer = nil
        reports.cancel()
        pumpMouse()
    }

    private func pumpMouse() {
        guard timer == nil, let event = reports.pending.first,
              let target, let host = centrals[target] else { return }
        let bytes = event.bytes
        guard let input = inputs[bytes.count == 5 ? .absolutePointer : .relativeMouse],
              manager.updateValue(Data(bytes), for: input, onSubscribedCentrals: [host]) else { return }
        reports.sent()
        let next = DispatchWorkItem { [weak self] in
            self?.timer = nil
            self?.pumpMouse()
        }
        timer = next
        DispatchQueue.main.asyncAfter(deadline: .now() + event.delay, execute: next)
    }

    private var retry: DispatchWorkItem?
    private var recovery = HIDRecovery()

    private func cancelRetry() {
        retry?.cancel()
        retry = nil
        recovery = HIDRecovery()
    }

    private func scheduleRetry() {
        guard retry == nil, published, hostsWithInput.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.manager.state == .poweredOn, self.hostsWithInput.isEmpty else { return }
            self.retry = nil
            let candidate = self.centrals.values.first {
                self.canRediscover($0)
            }
            let partial = self.subscriptions.values.contains { !$0.isEmpty }
            switch self.recovery.next(activeHosts: self.hostsWithInput.count,
                                      canIndicate: candidate != nil, partial: partial) {
            case .refresh:
                self.manager.stopAdvertising()
                // isAdvertising can still be true until bluetoothd processes the stop.
                self.advertise(restarting: true)
            case .rediscover:
                if let candidate { self.recoverStaleCacheIfNeeded(candidate) }
            case .pause: break
            case .prompt:
                self.state = "На iPhone выбери Mac в AssistiveTouch → Устройства"
                return
            }
            self.scheduleRetry()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    func start() {
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func stop() {
        cancelMouse()
        manager.delegate = nil
        if manager.state == .poweredOn {
            manager.stopAdvertising()
            manager.removeAllServices()
        }
        resetHosts()
    }

    private func resetHosts() {
        cancelRetry()
        published = false
        timer?.cancel()
        timer = nil
        reports = MouseReports()
        target = nil
        subscriptions.removeAll()
        centrals.removeAll()
        serviceChangedSent.removeAll()
        outbox.removeAll()
        lastPoint = nil
        wheel = WheelTicks()
    }

    private var hostsWithInput: [UUID] {
        let ids = Set([inputs[.absolutePointer], inputs[.relativeMouse]].compactMap { $0 }.map(ObjectIdentifier.init))
        guard ids.count == 2 else { return [] }
        return subscriptions.filter { ids.isSubset(of: $0.value) }.map(\.key)
    }

    var keyboardReady: Bool {
        guard let target, let keyboard = inputs[.keyboard] else { return false }
        return subscriptions[target]?.contains(ObjectIdentifier(keyboard)) == true
    }

    func home() { sendButton { $0.home() } }
    func appSwitcher() { sendButton { $0.appSwitcher() } }

    private func sendButton(_ enqueue: (inout MouseReports) -> Void) {
        guard connected, !reports.tracking else { return }
        outbox.removeAll { $0.0 === inputs[.absolutePointer] || $0.0 === inputs[.relativeMouse] }
        enqueue(&reports)
        pumpMouse()
    }

    @discardableResult func typeKey(_ stroke: BluetoothKeys.Stroke) -> Bool {
        guard keyboardReady, let target, let host = centrals[target], let keyboard = inputs[.keyboard] else { return false }
        let press = Data([stroke.modifiers, 0, stroke.code, 0, 0, 0, 0, 0])
        outbox.append((keyboard, press, [host]))
        outbox.append((keyboard, Data(count: 8), [host]))
        drain()
        return true
    }

    func scroll(point: CGPoint, size: CGSize, dy: CGFloat, precise: Bool, began: Bool) -> Bool {
        guard let target, let central = centrals[target], let pointer = inputs[.absolutePointer],
              let mouse = inputs[.relativeMouse], size.width > 0, size.height > 0 else { return false }
        guard !reports.tracking, reports.pending.isEmpty else { return true }
        let ticks = wheel.consume(dy, precise: precise, began: began, now: ProcessInfo.processInfo.systemUptime)
        guard ticks != 0 else { return true }
        let position = WheelTicks.position(point, size: size)
        // Coalesce unsent motion if the radio cannot keep up.
        outbox.removeAll { $0.0 === mouse || $0.0 === pointer }
        if began || lastPoint != position {
            outbox.append((pointer, Data(position), [central]))
        }
        outbox.append((mouse, Data([0, 0, 0, UInt8(bitPattern: ticks)]), [central]))
        drain()
        return true
    }

    // MARK: GATT database

    private static func sig(_ short: String) -> CBUUID {
        CBUUID(string: "0000\(short)-0000-1000-8000-00805F9B34FB")
    }

    private func buildServices() -> [CBMutableService] {
        serviceChanged = CBMutableCharacteristic(
            type: CBUUID(string: "2A05"), properties: [.indicate], value: nil, permissions: [.readable])
        let gatt = CBMutableService(type: Self.sig("1801"), primary: true)
        gatt.characteristics = [serviceChanged]

        let info = CBMutableCharacteristic(
            type: CBUUID(string: "2A4A"), properties: [.read],
            value: Data([0x11, 0x01, 0x00, 0x02]), permissions: [.readable])
        let reportMap = CBMutableCharacteristic(
            type: CBUUID(string: "2A4B"), properties: [.read],
            value: Data(HIDReportMap.descriptor), permissions: [.readEncryptionRequired])
        controlPoint = CBMutableCharacteristic(
            type: CBUUID(string: "2A4C"), properties: [.writeWithoutResponse],
            value: nil, permissions: [.writeEncryptionRequired])
        protocolMode = CBMutableCharacteristic(
            type: CBUUID(string: "2A4E"), properties: [.read, .writeWithoutResponse],
            value: nil, permissions: [.readable, .writeable])

        var characteristics: [CBMutableCharacteristic] = [info, reportMap, controlPoint, protocolMode]
        func appendInput(_ id: ReportID) {
            let report = CBMutableCharacteristic(
                type: CBUUID(string: "2A4D"), properties: [.read, .notify],
                value: nil, permissions: [.readEncryptionRequired])
            report.descriptors = [CBMutableDescriptor(type: CBUUID(string: "2908"), value: Data([id.rawValue, 1]))]
            inputs[id] = report
            characteristics.append(report)
        }
        appendInput(.absolutePointer)
        appendInput(.relativeMouse)
        appendInput(.keyboard)
        let leds = CBMutableCharacteristic(type: CBUUID(string: "2A4D"),
            properties: [.read, .write, .writeWithoutResponse], value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired])
        leds.descriptors = [CBMutableDescriptor(type: CBUUID(string: "2908"),
                                               value: Data([ReportID.keyboard.rawValue, 2]))]
        characteristics.append(leds)
        // Keep the previous GATT layout for already paired phones.
        appendInput(.consumer)
        let hid = CBMutableService(type: Self.sig("1812"), primary: true)
        hid.characteristics = characteristics

        let device = CBMutableService(type: Self.sig("180A"), primary: true)
        device.characteristics = [
            CBMutableCharacteristic(
                type: CBUUID(string: "2A29"), properties: [.read],
                value: Data("iMirror".utf8), permissions: [.readable]),
            CBMutableCharacteristic(
                type: CBUUID(string: "2A50"), properties: [.read],
                value: Data([0x02, 0xFF, 0xFF, 0x00, 0x01, 0x00, 0x01]), permissions: [.readable]),
        ]

        batteryLevel = CBMutableCharacteristic(
            type: CBUUID(string: "2A19"), properties: [.read, .notify], value: nil, permissions: [.readable])
        let battery = CBMutableService(type: Self.sig("180F"), primary: true)
        battery.characteristics = [batteryLevel]

        return [gatt, hid, device, battery]
    }

    private func addNextService() {
        guard !servicesToAdd.isEmpty else {
            published = true
            advertise()
            return
        }
        manager.add(servicesToAdd.removeFirst())
    }

    private func advertise(restarting: Bool = false) {
        guard published, restarting || !manager.isAdvertising else { return }
        manager.startAdvertising([
            CBAdvertisementDataLocalNameKey: localName,
            CBAdvertisementDataServiceUUIDsKey: [CBUUID(string: "1812")],
        ])
    }

    // MARK: CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        resetHosts()
        switch peripheral.state {
        case .poweredOn:
            state = "Регистрация"
            peripheral.removeAllServices()
            inputs = [:]
            published = false
            servicesToAdd = buildServices()
            addNextService()
        case .unauthorized:
            state = "Нет доступа к Bluetooth"
        case .poweredOff:
            state = "Bluetooth выключен"
        default:
            state = "bluetooth unavailable (\(peripheral.state.rawValue))"
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            state = "failed to add \(service.uuid): \(error.localizedDescription)"
            return
        }
        addNextService()
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error, (error as? CBError)?.code != .alreadyAdvertising {
            state = "advertising failed: \(error.localizedDescription)"
        } else {
            if hostsWithInput.isEmpty {
                state = "Ожидание iPhone"
                scheduleRetry()
            }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        let value: Data
        switch request.characteristic.uuid {
        case CBUUID(string: "2A4E"): value = Data([0x01])
        case CBUUID(string: "2A19"): value = Data([100])
        case CBUUID(string: "2A4D"): value = Data(count: reportLength(request.characteristic))
        default:
            peripheral.respond(to: request, withResult: .attributeNotFound)
            return
        }
        guard request.offset <= value.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = value.subdata(in: request.offset..<value.count)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            remember(request.central)
            if request.characteristic.uuid == controlPoint.uuid,
               (subscriptions[request.central.identifier] ?? []).isDisjoint(with: inputs.values.map(ObjectIdentifier.init)) {
                recoverStaleCacheIfNeeded(request.central)
            }
        }
        if let first = requests.first {
            peripheral.respond(to: first, withResult: .success)
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic
    ) {
        remember(central)
        subscriptions[central.identifier, default: []].insert(ObjectIdentifier(characteristic))
        if inputs.values.contains(where: { $0 === characteristic }) {
            hostsChanged()
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        if characteristic === inputs[.keyboard] {
            outbox.removeAll { $0.0 === characteristic }
        }
        subscriptions[central.identifier]?.remove(ObjectIdentifier(characteristic))
        if characteristic === serviceChanged { serviceChangedSent.remove(central.identifier) }
        hostsChanged()
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        pumpMouse()
        drain()
    }

    // MARK: Helpers

    private func hostsChanged() {
        let hosts = hostsWithInput
        let next = hosts.count == 1 ? hosts.first : nil
        let changedHost = target != next
        if changedHost {
            cancelMouse()
            timer?.cancel()
            timer = nil
            reports = MouseReports()
            outbox.removeAll()
            wheel = WheelTicks()
            lastPoint = nil
        }
        if !hosts.isEmpty { cancelRetry() }
        target = next
        if let next {
            if changedHost, let central = centrals[next], let input = inputs[.relativeMouse] {
                outbox.append((input, Data(count: 4), [central]))
                drain()
            }
            manager.stopAdvertising()
            state = keyboardReady ? "Мышь и клавиатура подключены" : "Мышь подключена"
        } else {
            state = hosts.isEmpty ? "Ожидание iPhone" : "Несколько устройств, ввод отключён"
            if hosts.isEmpty { advertise(); scheduleRetry() }
        }
    }

    private func drain() {
        while let (characteristic, data, targets) = outbox.first {
            guard manager.updateValue(data, for: characteristic, onSubscribedCentrals: targets) else { return }
            if characteristic === inputs[.absolutePointer] { lastPoint = Array(data) }
            outbox.removeFirst()
        }
    }

    private func remember(_ central: CBCentral) {
        centrals[central.identifier] = central
    }

    /// A bonded host that trusts a stale cache writes the Control Point but never subscribes.
    /// Service Changed makes it rediscover.
    private func canRediscover(_ central: CBCentral) -> Bool {
        let id = central.identifier
        return subscriptions[id]?.contains(ObjectIdentifier(serviceChanged)) == true
            && !serviceChangedSent.contains(id) && !hostsWithInput.contains(id)
    }

    private func recoverStaleCacheIfNeeded(_ central: CBCentral) {
        guard canRediscover(central) else { return }
        serviceChangedSent.insert(central.identifier)
        outbox.insert((serviceChanged, Data([0x10, 0x00, 0xFF, 0xFF]), [central]), at: 0)
        drain()
    }

    private func reportLength(_ characteristic: CBCharacteristic) -> Int {
        if let id = inputs.first(where: { $0.value === characteristic })?.key { return Self.length(id) }
        return 1 // keyboard LEDs
    }

    private static func length(_ id: ReportID) -> Int {
        switch id {
        case .consumer: 1
        case .keyboard: 8
        case .absolutePointer: 5
        case .relativeMouse: 4
        }
    }

}
