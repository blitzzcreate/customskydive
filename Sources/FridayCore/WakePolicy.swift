import Foundation

/// When wake listening should rest to save the battery: in Low Power Mode, or when running low unplugged.
public struct WakePower: Sendable {
    public static let pauseBelow = 0.20
    public static let resumeAbove = 0.25
    public private(set) var isSaving = false
    public init() {}

    /// - Parameter battery: The charge from 0 to 1 when running on battery, or nil when plugged in.
    @discardableResult
    public mutating func update(lowPowerMode: Bool, battery: Double?) -> Bool {
        // The gap stops it flickering on and off around 20%.
        let isLow = battery.map { $0 <= (isSaving ? Self.resumeAbove : Self.pauseBelow) } ?? false
        isSaving = lowPowerMode || isLow
        return isSaving
    }
}

/// How long to wait before trying the microphone again.
public struct WakeBackoff: Sendable {
    private var failures = 0
    public init() {}

    public mutating func nextDelay() -> Double {
        defer { failures += 1 }
        let delays = [1.0, 2, 5, 15, 30]
        return failures < delays.count ? delays[failures] : 60
    }

    public mutating func succeeded() { failures = 0 }
}

public struct WakeMicrophone: Equatable, Sendable {
    public enum Kind: Sendable { case builtIn, bluetooth, phone, other }
    public var id: String
    public var kind: Kind

    public init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    /// The microphones worth trying, best first.
    ///
    /// Using a Bluetooth headset's microphone drops its music to phone-call quality, and an iPhone's would
    /// keep the phone awake, so all-day listening leaves both alone and uses the Mac's own.
    public static func choices(from all: [WakeMicrophone], preferred: String?) -> [WakeMicrophone] {
        let usable = all.filter { $0.kind == .builtIn || $0.kind == .other }
        return usable.filter { $0.id == preferred }
            + usable.filter { $0.id != preferred && $0.kind == .builtIn }
            + usable.filter { $0.id != preferred && $0.kind != .builtIn }
    }
}
