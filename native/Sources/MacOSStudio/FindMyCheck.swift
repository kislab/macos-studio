import Foundation
import StudioCore

/// Texts for the warning before an iPhone/iPad is erased while Find My (Activation Lock) is on.
/// The user can always go on ("Trotzdem löschen und flashen") – the warning never blocks.
enum FindMyCheck {
    /// nil = unknown (the device was never seen unlocked in normal mode in this session).
    static func title(_ findMy: Bool?) -> String {
        findMy == true ? String(localized: "„Wo ist?“ ist auf diesem Gerät an") : String(localized: "Gerät löschen und flashen?")
    }
    static func message(_ findMy: Bool?) -> String {
        switch findMy {
        case true?: String(localized: "Nach dem Flashen fragt das Gerät nach der Apple-ID und dem Passwort des Besitzers (Aktivierungssperre). Ohne diese Daten lässt es sich nicht mehr einrichten. Am besten vorher „Wo ist?“ auf dem Gerät ausschalten lassen.")
        case false?: String(localized: "„Wo ist?“ ist aus – nach dem Flashen gibt es keine Aktivierungssperre.")
        case nil: String(localized: "Ob „Wo ist?“ aus ist, konnte nicht geprüft werden. Dafür das Gerät vorher entsperrt im Normalmodus anschließen und „Vertrauen“ tippen.")
        }
    }
    static func historyNote(_ findMy: Bool?) -> String {
        findMy == true ? String(localized: "„Wo ist?“ war an – trotz Warnung geflasht") : ""
    }
}

extension DeviceMonitor {
    /// Find My state last read from this device (by ECID), also after it went to DFU or recovery mode.
    func findMy(_ device: FlashDevice) -> Bool? { lastKnown(ecid: device.ecid)?.details?.findMy }
}
