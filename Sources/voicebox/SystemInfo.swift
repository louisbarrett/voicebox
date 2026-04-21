import AVFoundation
import AppKit
import CoreAudio
import IOKit.hid

/// Small grab-bag of system queries used by the preferences UI:
/// default input-device name, permission status for mic / accessibility /
/// input-monitoring, and helpers to deep-link into the relevant System
/// Settings panes.
enum SystemInfo {

    // MARK: - Audio input device

    static func defaultInputDeviceName() -> String {
        guard let deviceID = defaultInputDeviceID() else { return "No input device" }
        return deviceName(deviceID) ?? "Unknown input device"
    }

    /// True when CoreAudio reports a default input device that actually
    /// has ≥ 1 input channel. `AVAudioEngine.inputNode` advertises a
    /// plausible-looking format (e.g. 2 ch / 44.1 kHz) even when the
    /// underlying HAL has no input streams, so this CoreAudio-level check
    /// is the only reliable pre-flight for "mic is really there".
    static func hasUsableInputDevice() -> Bool {
        guard let deviceID = defaultInputDeviceID() else { return false }
        return inputChannelCount(for: deviceID) > 0
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr, 0, nil, &size, &deviceID
        )
        guard status == noErr, deviceID != 0 else { return nil }
        return deviceID
    }

    /// Sum of all input-scope channels across all streams for a device.
    /// Returns 0 when the device exposes no input streams, when the
    /// property lookup fails, or when we're running without the
    /// permissions CoreAudio requires to enumerate streams.
    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size)
        guard status == noErr, size > 0 else { return 0 }

        let bufferListPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { bufferListPtr.deallocate() }
        status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, bufferListPtr)
        guard status == noErr else { return 0 }

        let typedPtr = bufferListPtr.bindMemory(to: AudioBufferList.self, capacity: 1)
        let abl = UnsafeMutableAudioBufferListPointer(typedPtr)
        var channels = 0
        for buffer in abl {
            channels += Int(buffer.mNumberChannels)
        }
        return channels
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name)
        guard status == noErr, let cf = name?.takeRetainedValue() else { return nil }
        return cf as String
    }

    // MARK: - Permissions

    enum Permission {
        case granted
        case denied
        case notDetermined

        var label: String {
            switch self {
            case .granted: return "Granted"
            case .denied: return "Denied"
            case .notDetermined: return "Not determined"
            }
        }
    }

    static func microphonePermission() -> Permission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    static func accessibilityPermission() -> Permission {
        AXIsProcessTrusted() ? .granted : .denied
    }

    static func inputMonitoringPermission() -> Permission {
        let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        switch access {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        case kIOHIDAccessTypeUnknown: return .notDetermined
        default: return .notDetermined
        }
    }

    // MARK: - System Settings deep links

    enum SettingsPane {
        case microphone
        case accessibility
        case inputMonitoring

        var url: URL {
            switch self {
            case .microphone:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
            case .accessibility:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
            case .inputMonitoring:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
            }
        }
    }

    static func openSettings(_ pane: SettingsPane) {
        NSWorkspace.shared.open(pane.url)
    }
}
