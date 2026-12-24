import CoreAudio
import Foundation

/// Touch only a writable output mute control. Never approximate mute by
/// changing volume or changing the selected audio device.
@MainActor
final class OutputMute {
    private var state = OutputMuteState()
    private var mute = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)

    private func read(_ device: AudioObjectID, _ property: AudioObjectPropertyAddress) -> UInt32? {
        var property = property, value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private var device: AudioDeviceID? {
        read(AudioObjectID(kAudioObjectSystemObject), AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain))
    }

    private func set(_ device: AudioDeviceID, _ value: UInt32) -> Bool {
        var value = value
        return AudioObjectSetPropertyData(device, &mute, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private func writable(_ id: AudioDeviceID) -> Bool {
        var flag = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &mute, &flag) == noErr && flag.boolValue
    }
    var available: Bool {
        guard let device else { return false }
        return writable(device) && read(device, mute) != nil && identity(device) != nil
    }
    private func identity(_ id: AudioDeviceID) -> String? {
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
              let uid = value?.takeRetainedValue() else { return nil }
        return uid as String
    }

    var enabled: Bool { state.wanted }
    var warning: Bool { state.warning }
    var needsWatch: Bool { state.wanted || state.hasPending }
    var muted: Bool { device.flatMap { read($0, mute) } == 1 }

    func begin() throws {
        guard !enabled, available else { throw PlatformError("Audio mute unavailable.", status: 409) }
        state.wanted = true
        reconcile()
        if !state.active || !muted {
            restore()
            throw PlatformError("Cannot confirm mute on this output.", status: 409)
        }
    }

    func reconcile() {
        // Copy the state to avoid overlapping access through the CoreAudio callbacks.
        var next = state
        next.reconcile(device: device, identity: identity, read: { read($0, mute) },
                       write: { writable($0) && set($0, $1) })
        state = next
    }

    func restore() {
        state.wanted = false
        reconcile()
    }
}

struct OutputMuteState {
    struct Target: Equatable {
        let id: AudioDeviceID
        let uid: String
        let changed: Bool
    }
    var wanted = false
    private var current: Target?
    private var pending = [Target]()
    private(set) var warning = false
    var hasPending: Bool { !pending.isEmpty }
    var active: Bool { current != nil }

    mutating func reconcile(device: AudioDeviceID?, identity: (AudioDeviceID) -> String?,
                            read: (AudioDeviceID) -> UInt32?, write: (AudioDeviceID, UInt32) -> Bool) {
        let uid = device.flatMap(identity)
        if let target = current, !wanted || device != target.id || uid != target.uid {
            if target.changed { pending.append(target) }
            current = nil
        }
        // CoreAudio can reassign an ID after reconnect. Never restore
        // another output which merely inherited the original numeric ID.
        if let id = device, let uid, let i = pending.firstIndex(where: { $0.uid == uid }) {
            pending[i] = Target(id: id, uid: uid, changed: true)
        }
        if wanted, current == nil, let id = device, let uid,
           let index = pending.firstIndex(where: { $0.id == id && $0.uid == uid }) {
            current = pending.remove(at: index)
        }
        pending.removeAll { old in
            guard identity(old.id) == old.uid, let value = read(old.id) else { return false }
            return value == 0 || (write(old.id, 0) && read(old.id) == 0)
        }
        warning = hasPending
        guard wanted else { return }
        guard let id = device, let uid, let value = read(id) else { warning = true; return }
        if current != nil {
            if value == 0 { current = nil; wanted = false } // local adjustment wins
            return
        }
        if value == 0 && !write(id, 1) { warning = true; return }
        current = Target(id: id, uid: uid, changed: value == 0)
        if read(id) != 1 { warning = true }
    }
}
