import CryptoKit
import Foundation

/// Only an explicit switch change updates the remembered pair. Temporary loss
/// of a frame, a subscription or the window must not erase that choice.
struct ControlResume {
    let defaults: UserDefaults
    private let key = "imirror.enabledBluetoothPair"

    private func fingerprint(_ usb: String, _ host: UUID?) -> Data? {
        guard !usb.isEmpty, let host else { return nil }
        return Data(SHA256.hash(data: Data((host.uuidString + usb).utf8)))
    }

    func matches(_ usb: String, _ host: UUID?) -> Bool {
        guard let pair = fingerprint(usb, host) else { return false }
        return defaults.data(forKey: key) == pair
    }

    func remember(_ usb: String, _ host: UUID?, enabled: Bool) {
        if enabled, let pair = fingerprint(usb, host) {
            defaults.set(pair, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
