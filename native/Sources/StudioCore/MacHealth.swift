import Foundation

/// State of this Mac from `system_profiler -json` (read-only, no administrator rights):
/// model, chip, memory, serial, battery and internal SSD.
public struct MacHealth: Equatable, Sendable {
    public var modelName: String?
    public var modelIdentifier: String?
    public var chip: String?
    public var memory: String?
    public var serial: String?
    /// Activation Lock ("Wo ist?" / Apple-ID) from the hardware overview; nil when macOS doesn't report it (Intel without T2).
    public var activationLock: Bool?

    public var hasBattery = false
    public var cycleCount: Int?
    /// Maximum capacity in percent of the design capacity.
    public var maxCapacity: Int?
    /// Apple's own rating, e.g. "Good", "Normal", "Service Recommended".
    public var batteryHealth: String?
    public var charge: Int?
    public var charging: Bool?

    public struct Drive: Equatable, Sendable {
        public var name: String
        public var bytes: Int64?
        /// "Verified", "Failing", … (nil when the drive reports none)
        public var smart: String?
    }
    public var drives: [Drive] = []

    public init() {}

    /// Apple rates the battery "Good"/"Normal" when nothing needs doing.
    public var batteryOK: Bool? {
        guard let batteryHealth else { return nil }
        return ["good", "normal"].contains(batteryHealth.lowercased())
    }
    /// All internal drives report SMART "Verified" (nil when none reports a status).
    public var drivesOK: Bool? {
        let states = drives.compactMap(\.smart)
        return states.isEmpty ? nil : states.allSatisfy { $0.lowercased() == "verified" }
    }

    /// The three `system_profiler` outputs: SPHardwareDataType, SPPowerDataType, SPNVMeDataType + SPSerialATADataType.
    public static func parse(hardware: Data?, power: Data?, storage: [Data]) -> MacHealth {
        var health = MacHealth()
        if let item = items(hardware, "SPHardwareDataType").first {
            health.modelName = item["machine_name"] as? String
            health.modelIdentifier = (item["machine_model"] as? String) ?? (item["model_number"] as? String)
            health.chip = (item["chip_type"] as? String) ?? (item["cpu_type"] as? String)
            health.memory = item["physical_memory"] as? String
            health.serial = item["serial_number"] as? String
            if let lock = (item["activation_lock_status"] as? String)?.lowercased() {
                health.activationLock = lock.hasSuffix("disabled") ? false : lock.hasSuffix("enabled") ? true : nil
            }
        }
        for item in items(power, "SPPowerDataType") {
            guard let info = item["sppower_battery_health_info"] as? [String: Any] else { continue }
            health.hasBattery = true
            health.cycleCount = int(info["sppower_battery_cycle_count"])
            health.maxCapacity = int(info["sppower_battery_health_maximum_capacity"])
            health.batteryHealth = info["sppower_battery_health"] as? String
            if let charge = item["sppower_battery_charge_info"] as? [String: Any] {
                health.charge = int(charge["sppower_battery_state_of_charge"])
                health.charging = (charge["sppower_battery_is_charging"] as? String).map { $0.uppercased() == "TRUE" }
            }
        }
        for (data, key) in storage.flatMap({ data in ["SPNVMeDataType", "SPSerialATADataType"].map { (data, $0) } }) {
            for controller in items(data, key) {
                for case let drive as [String: Any] in (controller["_items"] as? [Any]) ?? [] {
                    // Internal only: USB sticks and external SSDs are not part of this Mac's state.
                    if (drive["detachable_drive"] as? String) == "yes" || (drive["removable_media"] as? String) == "yes" { continue }
                    let name = (drive["device_model"] as? String) ?? (drive["_name"] as? String) ?? "SSD"
                    health.drives.append(Drive(name: name.trimmingCharacters(in: .whitespaces),
                                               bytes: (drive["size_in_bytes"] as? NSNumber)?.int64Value,
                                               smart: drive["smart_status"] as? String))
                }
            }
        }
        return health
    }

    private static func items(_ data: Data?, _ key: String) -> [[String: Any]] {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (json[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }
    /// Numbers come as Int or as localized text like "89 %".
    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        guard let text = value as? String else { return nil }
        return Int(text.drop { !$0.isNumber }.prefix { $0.isNumber })
    }
}
