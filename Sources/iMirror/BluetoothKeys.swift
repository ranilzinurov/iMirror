// Adapted from xhoantran/iphone-use bc0fe36 (MIT, NewWave AI). See Resources/iPhoneUse-LICENSE.txt.
/// US keyboard layout, HID usage page 0x07.
enum BluetoothKeys {
    struct Stroke {
        let code: UInt8
        let modifiers: UInt8
    }

    // macOS ANSI virtual positions → HID usages. The iPhone chooses the
    // character using its own hardware keyboard layout (including Russian).
    static func physical(_ code: UInt16, shifted: Bool) -> Stroke? {
        let positions: [UInt8] = [
            4,22,7,9,11,10,29,27,6,25,0,5,20,26,8,21,
            28,23,30,31,32,33,35,34,46,38,36,45,37,39,48,18,
            24,47,12,19,40,15,13,52,14,51,49,54,56,17,16,55,
            43,44,53,42
        ]
        guard Int(code) < positions.count, positions[Int(code)] != 0 else { return nil }
        return Stroke(code: positions[Int(code)], modifiers: shifted ? shift : 0)
    }

    static let nextLanguage = Stroke(code: 0x2c, modifiers: 1)

    static let shift: UInt8 = 0x02
}
