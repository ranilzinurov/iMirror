import Foundation

enum IPhoneControlMode: String {
    case bluetooth, wired, wda

    init(preference: String?) {
        self = preference.flatMap(Self.init(rawValue:)) ?? .bluetooth
    }

    var usesAutomation: Bool { self == .wda }

    func inputSize(usb: CGSize?, automation: CGSize?) -> CGSize? {
        usesAutomation ? automation : usb
    }

    func ready(usb: Bool, mouse: Bool, wired: Bool, automation: Bool) -> Bool {
        switch self {
        case .bluetooth: return usb && mouse
        case .wired: return wired
        case .wda: return automation
        }
    }
}
