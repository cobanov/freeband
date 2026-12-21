import CoreBluetooth
import UIKit

/// One user gesture, one known connected accessory, no BLE writes and no pairing scan.
/// This central owns only the permission request. BandLink retains the normal connection.
final class SharingRequest: NSObject, ObservableObject, CBCentralManagerDelegate {
    enum State { case idle, checking, authorized, checkSettings }
    @Published private(set) var state = State.idle
    private var central: CBCentralManager?
    private var target: UUID?
    private var device: CBPeripheral?

    func ask(_ identifier: UUID) {
        guard central == nil else { return }
        target = identifier
        state = .checking
        let manager = CBCentralManager(delegate: self, queue: .main)
        central = manager
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self, weak manager] in
            guard let self, let manager, self.central === manager else { return }
            self.finish(self.device?.ancsAuthorized == true ? .authorized : .checkSettings)
        }
    }

    func finish(_ result: State = .idle) {
        central?.delegate = nil
        if let device { central?.cancelPeripheralConnection(device) }
        central = nil
        target = nil
        device = nil
        state = result
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central, let target else { return }
        guard central.state == .poweredOn else {
            if central.state != .unknown && central.state != .resetting { finish(.checkSettings) }
            return
        }
        guard device == nil else { return }
        guard let p = central.retrieveConnectedPeripherals(withServices: [BandLink.fe95])
            .first(where: { $0.identifier == target }) else { finish(.checkSettings); return }
        if p.ancsAuthorized { finish(.authorized); return }
        let active = MainActor.assumeIsolated { UIApplication.shared.applicationState == .active }
        guard SharingConsent(selected: target).mayRequest(connected: p.identifier, sharing: .unconfirmed,
                                                         foreground: active, busy: false) else { finish(.checkSettings); return }
        device = p
        central.connect(p, options: [CBConnectPeripheralOptionRequiresANCS: true])
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, target == peripheral.identifier else { return }
        if peripheral.ancsAuthorized { finish(.authorized) }
    }

    func centralManager(_ central: CBCentralManager, didUpdateANCSAuthorizationFor peripheral: CBPeripheral) {
        guard self.central === central, target == peripheral.identifier else { return }
        finish(peripheral.ancsAuthorized ? .authorized : .checkSettings)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if self.central === central { finish(.checkSettings) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if self.central === central { finish(.checkSettings) }
    }
}
