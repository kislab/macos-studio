import Foundation

/// Tells DFU and recovery mode apart for a device that Apple Configurator lists. cfgutil reports both modes the
/// same way (no UDID), so the mode comes from the USB product ID of the matching Apple USB device.
public enum DeviceModeMatch {
    public struct USBEntry: Equatable, Sendable {
        public let mode: DFUGuide.USBMode
        /// Plain hex from the USB serial (iBoot's "ECID:…" field or the UDID-style serial); nil if unreadable.
        public let ecid: String?
        public let locationID: Int?
        public init(mode: DFUGuide.USBMode, ecid: String?, locationID: Int?) {
            self.mode = mode; self.ecid = ecid; self.locationID = locationID
        }
    }

    /// The USB mode of `device`, or nil if no USB device can be assigned to it.
    /// 1. Same ECID (most reliable – the ECID is unique per device).
    /// 2. Same USB location, unless that USB device carries a different ECID.
    /// 3. For a device without UDID (DFU or recovery): the only DFU/recovery device on USB whose ECID is unknown
    ///    or not claimed by another listed device.
    public static func usbMode(for device: FlashDevice, among usb: [USBEntry], others: [FlashDevice] = []) -> DFUGuide.USBMode? {
        if let hit = usb.first(where: { entry in entry.ecid.map { CfgUtil.sameECID(cfgutil: device.ecid, usbHex: $0) } ?? false }) {
            return hit.mode
        }
        if let location = device.locationID,
           let hit = usb.first(where: { $0.locationID == location && $0.ecid == nil }) {
            return hit.mode
        }
        guard device.udid == nil else { return nil }
        let claimed = others.filter { $0.ecid != device.ecid }
        let candidates = usb.filter { entry in
            guard entry.mode != .normal else { return false }
            guard let ecid = entry.ecid else { return true }
            return !claimed.contains { CfgUtil.sameECID(cfgutil: $0.ecid, usbHex: ecid) }
        }
        return candidates.count == 1 ? candidates[0].mode : nil
    }
}
