import CoreAudio
import Foundation
import FridayCore
import SystemConfiguration

/// Describes the current sound output, so FridayCore can tell whether it's headphones.
enum HeadphoneCheck {
    static func currentOutput() -> AudioOutput? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let device = number(system, kAudioHardwarePropertyDefaultOutputDevice), device != kAudioObjectUnknown else { return nil }
        let transport = number(device, kAudioDevicePropertyTransportType)
        return AudioOutput(
            name: name(device) ?? "",
            isBluetooth: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
            terminals: streams(device).compactMap { number($0, kAudioStreamPropertyTerminalType) },
            source: number(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput))
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func number(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = address(selector, scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func name(_ device: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func streams(_ device: AudioObjectID) -> [AudioObjectID] {
        var address = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else { return [] }
        return streams
    }
}

enum NetworkCheck {
    /// The router's address on the network in use, without needing Location access.
    static func routerAddress() -> String? {
        let network = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        guard let router = network?["Router"] as? String, router.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return router
    }
}
