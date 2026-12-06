import CoreBluetooth
import Darwin
import os
import SwiftUI
import UIKit
import UserNotifications

private let serviceUUID = CBUUID(string: "6F4E9A20-5D7B-4F0B-9A8C-3C2E1F8B7A10")
private let triggerUUID = CBUUID(string: "6F4E9A21-5D7B-4F0B-9A8C-3C2E1F8B7A10")
private let logger = Logger(subsystem: "com.example.ble-stage0-probe", category: "Stage0")

@main
struct Stage0ProbeApp: App {
    @UIApplicationDelegateAdaptor(ProbeAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ProbeView()
        }
    }
}

@MainActor
final class ProbeAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = ProbeNotificationDelegate.shared
        ProbePeripheral.shared.start()
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            logger.notice(
                "[STAGE0P] launch pid=\(getpid()) auth=\(settings.authorizationStatus.rawValue)"
            )
        }
        return true
    }

    func applicationWillResignActive(_ application: UIApplication) {
        logger.notice("[STAGE0P] will_resign_active pid=\(getpid())")
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        logger.notice("[STAGE0P] background pid=\(getpid())")
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        logger.notice("[STAGE0P] active pid=\(getpid())")
    }
}

@MainActor
final class ProbePeripheral: NSObject, ObservableObject, @preconcurrency CBPeripheralManagerDelegate {
    static let shared = ProbePeripheral()

    @Published private(set) var status = "Starting"
    private var manager: CBPeripheralManager?
    private var characteristic: CBMutableCharacteristic?
    private var started = false
    private let restoreIdentifier = "com.example.ble-stage0-probe.peripheral"

    func start() {
        guard !started else { return }
        started = true
        status = "Starting Bluetooth"
        manager = CBPeripheralManager(
            delegate: self,
            queue: nil,
            options: [CBPeripheralManagerOptionRestoreIdentifierKey: restoreIdentifier]
        )
        logger.notice("[STAGE0P] peripheral_start pid=\(getpid())")
    }

    func requestNotificationPermission() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
        }
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        logger.notice("[STAGE0P] state=\(peripheral.state.rawValue) pid=\(getpid())")
        guard peripheral.state == .poweredOn else {
            status = "Bluetooth unavailable"
            return
        }
        if characteristic != nil {
            advertiseIfNeeded(peripheral)
        } else {
            publish(peripheral)
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        willRestoreState dict: [String: Any]
    ) {
        let keys = dict.keys.sorted().joined(separator: ",")
        logger.notice(
            "[STAGE0P] will_restore keys=\(keys) pid=\(getpid())"
        )
        guard let services = dict[CBPeripheralManagerRestoredStateServicesKey] as? [CBMutableService] else {
            return
        }
        for service in services where service.uuid == serviceUUID {
            if let restored = service.characteristics?.first(where: { $0.uuid == triggerUUID }),
               let mutable = restored as? CBMutableCharacteristic {
                characteristic = mutable
                status = "Restored, waiting for trigger"
                logger.notice("[STAGE0P] restored_service pid=\(getpid())")
            }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            status = "Service error"
            logger.error("[STAGE0P] add_service_error=\(error.localizedDescription, privacy: .public)")
            return
        }
        advertiseIfNeeded(peripheral)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        let receivedAt = Date()
        for request in requests {
            if request.characteristic.properties.contains(.write) {
                peripheral.respond(to: request, withResult: .success)
            }
            guard request.characteristic.uuid == triggerUUID,
                  let data = request.value,
                  data.count == 5 else {
                continue
            }
            let bytes = [UInt8](data)
            guard bytes[0] == 0x01 else { continue }
            let sequence = UInt32(bytes[1])
                | (UInt32(bytes[2]) << 8)
                | (UInt32(bytes[3]) << 16)
                | (UInt32(bytes[4]) << 24)
            logger.notice(
                "[STAGE0P] write_received seq=\(sequence) at_ms=\(Int(receivedAt.timeIntervalSince1970 * 1000)) pid=\(getpid()) state=\(UIApplication.shared.applicationState.rawValue)"
            )
            status = "Received trigger #\(sequence)"
            Task {
                await ProbeNotificationDelegate.shared.schedule(
                    sequence: sequence,
                    receivedAt: receivedAt
                )
            }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        peripheral.respond(to: request, withResult: .requestNotSupported)
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didSubscribeTo characteristic: CBCharacteristic
    ) {
        status = "Connected"
        logger.notice("[STAGE0P] subscribed pid=\(getpid())")
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        status = "Waiting for connection"
        logger.notice("[STAGE0P] unsubscribed pid=\(getpid())")
        advertiseIfNeeded(peripheral)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, centralDidDisconnect central: CBCentral) {
        status = "Disconnected"
        logger.notice("[STAGE0P] central_disconnect pid=\(getpid())")
        advertiseIfNeeded(peripheral)
    }

    private func publish(_ peripheral: CBPeripheralManager) {
        let value = CBMutableCharacteristic(
            type: triggerUUID,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [value]
        characteristic = value
        peripheral.removeAllServices()
        peripheral.add(service)
        status = "Publishing service"
    }

    private func advertiseIfNeeded(_ peripheral: CBPeripheralManager) {
        guard !peripheral.isAdvertising else {
            status = "Advertising, waiting for trigger"
            return
        }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [serviceUUID],
            CBAdvertisementDataLocalNameKey: "S0P"
        ])
        status = "Advertising, waiting for trigger"
        logger.notice("[STAGE0P] advertising_start pid=\(getpid())")
    }
}

@MainActor
final class ProbeNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ProbeNotificationDelegate()

    func schedule(sequence: UInt32, receivedAt: Date) async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            break
        default:
            logger.error(
                "[STAGE0P] notification_blocked seq=\(sequence) auth=\(settings.authorizationStatus.rawValue)"
            )
            return
        }

        let content = UNMutableNotificationContent()
        content.title = "Stage 0 Wake Probe"
        content.body = "Trigger #\(sequence) received while backgrounded"
        content.sound = .default
        content.threadIdentifier = "stage0-probe"
        content.userInfo = [
            "sequence": Int(sequence),
            "receivedAtMs": Int(receivedAt.timeIntervalSince1970 * 1000)
        ]
        let request = UNNotificationRequest(
            identifier: "stage0-probe-\(sequence)-\(Int(receivedAt.timeIntervalSince1970 * 1000))",
            content: content,
            trigger: nil
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            let latencyMs = Int(Date().timeIntervalSince(receivedAt) * 1000)
            logger.notice(
                "[STAGE0P] notification_added seq=\(sequence) latency_ms=\(latencyMs) pid=\(getpid())"
            )
        } catch {
            logger.error(
                "[STAGE0P] notification_error seq=\(sequence) error=\(error.localizedDescription, privacy: .public)"
            )
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

struct ProbeView: View {
    @ObservedObject private var peripheral = ProbePeripheral.shared

    var body: some View {
        VStack(spacing: 20) {
            Text("BLE Stage 0 Probe")
                .font(.title.bold())
            Text(peripheral.status)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Service \(serviceUUID.uuidString)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Allow Notifications") {
                peripheral.requestNotificationPermission()
            }
            .buttonStyle(.borderedProminent)
            Text("Lock the iPhone, keep this app in background, then write 0x01 + little-endian sequence from BLELive.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }
}
