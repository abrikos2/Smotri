import AppKit
import CoreAudio

/// Detects sustained, newly started output for the app the user is operating.
/// Core Audio process properties report activity and do not read audio samples.
@MainActor
final class ForegroundAudioMonitor {
    private var outputsAtStart = ForegroundAudioMonitor.runningOutputs()
    private var pendingMatch: AudioObjectID?

    func startedPlaying() -> Bool {
        let outputs = Self.runningOutputs()
        outputsAtStart.formIntersection(outputs)
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular else {
            pendingMatch = nil
            return false
        }
        let matches = outputs.subtracting(outputsAtStart).filter { Self.belongs($0, to: app) }
        if let pendingMatch, matches.contains(pendingMatch) { return true }
        pendingMatch = matches.min()
        return false
    }

    private static func runningOutputs() -> Set<AudioObjectID> {
        var address = property(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        let stride = MemoryLayout<AudioObjectID>.stride
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        let status = objects.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return kAudioHardwareBadPropertySizeError }
            return AudioObjectGetPropertyData(system, &address, 0, nil, &size, base)
        }
        guard status == noErr else { return [] }
        return Set(objects.prefix(Int(size) / stride).filter { object in
            var running: UInt32 = 0
            var length = UInt32(MemoryLayout<UInt32>.size)
            var address = property(kAudioProcessPropertyIsRunningOutput)
            return AudioObjectGetPropertyData(object, &address, 0, nil, &length, &running) == noErr && running != 0
        })
    }

    private static func belongs(_ object: AudioObjectID, to app: NSRunningApplication) -> Bool {
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        var address = property(kAudioProcessPropertyPID)
        if AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid) == noErr,
           pid == app.processIdentifier { return true }

        guard let identifier = app.bundleIdentifier else { return false }
        address = property(kAudioProcessPropertyBundleID)
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var bundle: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &bundle) == noErr,
              let name = bundle?.takeRetainedValue() as String? else { return false }
        return name == identifier || name.hasPrefix(identifier + ".")
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
