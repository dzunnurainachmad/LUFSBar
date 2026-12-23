import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import LUFSBarCore
import os

/// Represents an audio capture source selectable in LUFS Bar.
public enum AudioSource: Hashable, Identifiable {
    case systemAudio
    case inputDevice(uid: String, name: String, deviceID: AudioDeviceID)

    public var id: String {
        switch self {
        case .systemAudio:
            return "system_audio"
        case .inputDevice(let uid, _, _):
            return "input_\(uid)"
        }
    }

    public var displayName: String {
        switch self {
        case .systemAudio:
            return "System Audio (Mac)"
        case .inputDevice(_, let name, _):
            return name
        }
    }

    public var isSystemAudio: Bool {
        if case .systemAudio = self { return true }
        return false
    }
}

public enum CaptureStatus: Equatable {
    case idle
    case running(sampleRate: Double, channels: Int)
    case permissionDenied(String)
    case error(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

/// Thread-safe holder accessed from CoreAudio realtime IOProc and UI main-thread polling timer.
private final class RealtimeMeterBox {
    private var lock = os_unfair_lock_s()
    private var processor: LUFSProcessor
    private var lastAudioTimestamp: CFAbsoluteTime = 0
    private var framesProcessed: UInt64 = 0
    private var tapBufferIndex: Int? = nil

    init(sampleRate: Double, channelCount: Int) {
        self.processor = LUFSProcessor(sampleRate: sampleRate, channelCount: channelCount)
    }

    func reconfigure(sampleRate: Double, channelCount: Int, tapBufferIndex: Int? = nil) {
        os_unfair_lock_lock(&lock)
        processor = LUFSProcessor(sampleRate: sampleRate, channelCount: channelCount)
        self.tapBufferIndex = tapBufferIndex
        framesProcessed = 0
        os_unfair_lock_unlock(&lock)
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        processor.reset()
        os_unfair_lock_unlock(&lock)
    }

    func readSnapshot() -> (LoudnessSnapshot, UInt64, CFAbsoluteTime) {
        os_unfair_lock_lock(&lock)
        let snap = processor.snapshot()
        let frames = framesProcessed
        let ts = lastAudioTimestamp
        os_unfair_lock_unlock(&lock)
        return (snap, frames, ts)
    }

    /// Realtime-safe audio ingestion from CoreAudio AudioBufferList. Zero heap allocations.
    func processBufferList(_ bufferListPointer: UnsafePointer<AudioBufferList>) {
        // Use non-blocking trylock on realtime audio thread to guarantee zero priority inversion.
        guard os_unfair_lock_trylock(&lock) else { return }
        defer { os_unfair_lock_unlock(&lock) }

        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPointer))
        guard !bufferList.isEmpty else { return }

        // If a specific tap buffer index is configured (fallback multi-stream aggregate device), read only that buffer.
        if let targetIdx = tapBufferIndex, targetIdx < bufferList.count {
            let buf = bufferList[targetIdx]
            guard let mData = buf.mData, buf.mDataByteSize > 0, buf.mNumberChannels > 0 else { return }
            let channels = Int(buf.mNumberChannels)
            let totalFloats = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let frameCount = totalFloats / channels
            guard frameCount > 0 else { return }

            let ptr = mData.assumingMemoryBound(to: Float.self)
            processor.processInterleaved(ptr, frameCount: frameCount, strideChannels: channels)
            framesProcessed &+= UInt64(frameCount)
            lastAudioTimestamp = CFAbsoluteTimeGetCurrent()
            return
        }

        if bufferList.count == 1 {
            // Interleaved single buffer
            let buf = bufferList[0]
            guard let mData = buf.mData, buf.mDataByteSize > 0, buf.mNumberChannels > 0 else { return }
            let channels = Int(buf.mNumberChannels)
            let totalFloats = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let frameCount = totalFloats / channels
            guard frameCount > 0 else { return }

            let ptr = mData.assumingMemoryBound(to: Float.self)
            processor.processInterleaved(ptr, frameCount: frameCount, strideChannels: channels)
            framesProcessed &+= UInt64(frameCount)
            lastAudioTimestamp = CFAbsoluteTimeGetCurrent()
        } else {
            // Check if any buffer is itself multi-channel interleaved (e.g., aggregate device with multiple streams).
            // In that case, pick the last multi-channel buffer (which is the stereo tap stream).
            var multiChannelIdx: Int?
            for i in 0..<bufferList.count {
                if bufferList[i].mNumberChannels >= 2 {
                    multiChannelIdx = i
                }
            }
            if let idx = multiChannelIdx {
                let buf = bufferList[idx]
                guard let mData = buf.mData, buf.mDataByteSize > 0 else { return }
                let channels = Int(buf.mNumberChannels)
                let totalFloats = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                let frameCount = totalFloats / channels
                guard frameCount > 0 else { return }
                let ptr = mData.assumingMemoryBound(to: Float.self)
                processor.processInterleaved(ptr, frameCount: frameCount, strideChannels: channels)
                framesProcessed &+= UInt64(frameCount)
                lastAudioTimestamp = CFAbsoluteTimeGetCurrent()
                return
            }

            // True non-interleaved planar buffers (all buffers have mNumberChannels == 1)
            let count = min(bufferList.count, 8)
            var frameCount = Int.max
            var ptrs: (
                UnsafeMutablePointer<Float>?,
                UnsafeMutablePointer<Float>?,
                UnsafeMutablePointer<Float>?,
                UnsafeMutablePointer<Float>?,
                UnsafeMutablePointer<Float>?,
                UnsafeMutablePointer<Float>?,
                UnsafeMutablePointer<Float>?,
                UnsafeMutablePointer<Float>?
            ) = (nil, nil, nil, nil, nil, nil, nil, nil)

            for i in 0..<count {
                let buf = bufferList[i]
                guard let mData = buf.mData, buf.mDataByteSize > 0 else { return }
                let frames = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                if frames < frameCount { frameCount = frames }
                let p = mData.assumingMemoryBound(to: Float.self)
                switch i {
                case 0: ptrs.0 = p
                case 1: ptrs.1 = p
                case 2: ptrs.2 = p
                case 3: ptrs.3 = p
                case 4: ptrs.4 = p
                case 5: ptrs.5 = p
                case 6: ptrs.6 = p
                case 7: ptrs.7 = p
                default: break
                }
            }

            guard frameCount > 0, frameCount < Int.max, let p0 = ptrs.0 else { return }
            let fallback = p0
            var cPtrs: (
                UnsafeMutablePointer<Float>,
                UnsafeMutablePointer<Float>,
                UnsafeMutablePointer<Float>,
                UnsafeMutablePointer<Float>,
                UnsafeMutablePointer<Float>,
                UnsafeMutablePointer<Float>,
                UnsafeMutablePointer<Float>,
                UnsafeMutablePointer<Float>
            ) = (
                ptrs.0 ?? fallback,
                ptrs.1 ?? fallback,
                ptrs.2 ?? fallback,
                ptrs.3 ?? fallback,
                ptrs.4 ?? fallback,
                ptrs.5 ?? fallback,
                ptrs.6 ?? fallback,
                ptrs.7 ?? fallback
            )

            withUnsafePointer(to: &cPtrs) { tuplePtr in
                tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 8) { rawArray in
                    processor.processPlanar(rawArray, channelCount: count, frameCount: frameCount)
                }
            }
            framesProcessed &+= UInt64(frameCount)
            lastAudioTimestamp = CFAbsoluteTimeGetCurrent()
        }
    }
}

/// Manages CoreAudio System Audio Process Tap (macOS 14.2+) and hardware/virtual audio input devices.
final class AudioCaptureEngine {
    private let meterBox = RealtimeMeterBox(sampleRate: 48000, channelCount: 2)
    private let ioQueue = DispatchQueue(label: "com.local.lufsbar.audio-io", qos: .userInteractive)

    // System Audio Tap resources
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown

    // Active IOProc state
    private var activeDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    // Device change listener
    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?

    private(set) var currentSource: AudioSource = .systemAudio
    private(set) var isRunning = false
    private(set) var activeSampleRate: Double = 48000
    private(set) var activeChannels: Int = 2

    var onStatusChange: ((CaptureStatus) -> Void)?
    var onDevicesChanged: (([AudioSource]) -> Void)?

    init() {
        installHardwareListeners()
    }

    deinit {
        stop()
        removeHardwareListeners()
    }

    // MARK: - Public API

    func readSnapshot() -> LoudnessSnapshot {
        meterBox.readSnapshot().0
    }

    func resetMeasurements() {
        meterBox.reset()
    }

    func availableSources() -> [AudioSource] {
        var list: [AudioSource] = []
        if #available(macOS 14.2, *) {
            list.append(.systemAudio)
        }
        list.append(contentsOf: Self.enumerateInputDevices())
        return list
    }

    func start(source: AudioSource) {
        stop()
        currentSource = source

        switch source {
        case .systemAudio:
            if #available(macOS 14.2, *) {
                startSystemAudioTap()
            } else {
                onStatusChange?(.error("System Audio Tap membutuhkan macOS 14.2+. Pilih perangkat input (mis. BlackHole)."))
            }
        case .inputDevice(_, let name, let deviceID):
            requestMicPermissionAndStart(deviceID: deviceID, deviceName: name)
        }
    }

    func stop() {
        if activeDeviceID != kAudioObjectUnknown, let procID = ioProcID {
            AudioDeviceStop(activeDeviceID, procID)
            AudioDeviceDestroyIOProcID(activeDeviceID, procID)
        }
        ioProcID = nil
        activeDeviceID = kAudioObjectUnknown

        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }

        if #available(macOS 14.2, *) {
            if tapID != kAudioObjectUnknown {
                AudioHardwareDestroyProcessTap(tapID)
                tapID = kAudioObjectUnknown
            }
        }

        isRunning = false
    }

    // MARK: - System Audio Capture (CoreAudio Process Tap, macOS 14.2+)

    @available(macOS 14.2, *)
    private func startSystemAudioTap() {
        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tapDescription.uuid = UUID()
        tapDescription.name = "LUFSBar System Audio Tap"
        tapDescription.muteBehavior = .unmuted
        tapDescription.isPrivate = true

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            if tapStatus == -66748 || tapStatus == kAudioHardwareNotReadyError || tapStatus == kAudioHardwareIllegalOperationError {
                onStatusChange?(.permissionDenied("Izinkan \"System Audio Recording\" untuk LUFS Bar di System Settings."))
            } else {
                onStatusChange?(.error("Gagal membuat System Audio Tap (OSStatus \(tapStatus)). Pastikan izin System Audio aktif."))
            }
            return
        }
        self.tapID = createdTapID

        // Read tap format for sample rate & channel count
        var streamFormat = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let fmtStatus = AudioObjectGetPropertyData(createdTapID, &formatAddress, 0, nil, &formatSize, &streamFormat)
        let tapSampleRate = (fmtStatus == noErr && streamFormat.mSampleRate > 0) ? streamFormat.mSampleRate : 48000.0
        let tapChannels = (fmtStatus == noErr && streamFormat.mChannelsPerFrame > 0) ? Int(streamFormat.mChannelsPerFrame) : 2

        // Build private tap-only aggregate device so hardware input channels (e.g. USB audio interface mic inputs)
        // are NEVER mixed into the system audio tap's AudioBufferList.
        let aggregateUID = "com.local.lufsbar.aggregate.\(UUID().uuidString)"
        let tapOnlyDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "LUFSBar System Tap",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString
                ]
            ]
        ]

        var createdAggID: AudioObjectID = kAudioObjectUnknown
        var aggStatus = AudioHardwareCreateAggregateDevice(tapOnlyDesc as CFDictionary, &createdAggID)
        var resolvedTapBufferIndex: Int? = nil

        // Fallback: if tap-only aggregate device isn't accepted, attach output device for clock
        // and explicitly target the tap's buffer index (skipping any sub-device input buffers).
        if aggStatus != noErr || createdAggID == kAudioObjectUnknown {
            var fallbackDesc = tapOnlyDesc
            if let outputUID = Self.defaultOutputDeviceUID() {
                fallbackDesc[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
                fallbackDesc[kAudioAggregateDeviceSubDeviceListKey] = [
                    [kAudioSubDeviceUIDKey: outputUID]
                ]
            }
            aggStatus = AudioHardwareCreateAggregateDevice(fallbackDesc as CFDictionary, &createdAggID)
            if aggStatus == noErr && createdAggID != kAudioObjectUnknown {
                let totalInputBuffers = Self.deviceInputBufferCount(createdAggID) ?? 1
                if totalInputBuffers > 1 {
                    resolvedTapBufferIndex = totalInputBuffers - 1
                }
            }
        }

        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            stop()
            onStatusChange?(.error("Gagal membuat Aggregate Audio Device (OSStatus \(aggStatus))."))
            return
        }
        self.aggregateDeviceID = createdAggID

        // Query actual input stream format on aggregate device
        let actualRate = Self.deviceNominalSampleRate(createdAggID) ?? tapSampleRate
        let actualChannels = (resolvedTapBufferIndex != nil) ? tapChannels : (Self.deviceInputChannelCount(createdAggID) ?? tapChannels)

        startIOProc(
            on: createdAggID,
            sampleRate: actualRate,
            channels: max(1, min(8, actualChannels)),
            tapBufferIndex: resolvedTapBufferIndex
        )
    }

    // MARK: - Hardware / Virtual Input Device Capture

    private func requestMicPermissionAndStart(deviceID: AudioDeviceID, deviceName: String) {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            startInputDevice(deviceID: deviceID, deviceName: deviceName)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.startInputDevice(deviceID: deviceID, deviceName: deviceName)
                    } else {
                        self.onStatusChange?(.permissionDenied("Izin Mikrofon ditolak untuk \(deviceName). Aktifkan di System Settings."))
                    }
                }
            }
        case .denied, .restricted:
            onStatusChange?(.permissionDenied("Izin Mikrofon diperlukan untuk \(deviceName). Buka System Settings → Privacy & Security → Microphone."))
        @unknown default:
            startInputDevice(deviceID: deviceID, deviceName: deviceName)
        }
    }

    private func startInputDevice(deviceID: AudioDeviceID, deviceName: String) {
        let sampleRate = Self.deviceNominalSampleRate(deviceID) ?? 48000.0
        let channels = Self.deviceInputChannelCount(deviceID) ?? 2
        guard channels > 0 else {
            onStatusChange?(.error("Perangkat \(deviceName) tidak memiliki channel input."))
            return
        }
        startIOProc(on: deviceID, sampleRate: sampleRate, channels: min(8, channels))
    }

    // MARK: - Shared CoreAudio IOProc

    private func startIOProc(on deviceID: AudioObjectID, sampleRate: Double, channels: Int, tapBufferIndex: Int? = nil) {
        meterBox.reconfigure(sampleRate: sampleRate, channelCount: channels, tapBufferIndex: tapBufferIndex)
        activeSampleRate = sampleRate
        activeChannels = channels

        let box = meterBox
        var newProcID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&newProcID, deviceID, ioQueue) { _, inInputData, _, _, _ in
            box.processBufferList(inInputData)
        }

        guard createStatus == noErr, let procID = newProcID else {
            stop()
            onStatusChange?(.error("Gagal mendaftarkan Audio IOProc (OSStatus \(createStatus))."))
            return
        }

        let startStatus = AudioDeviceStart(deviceID, procID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, procID)
            stop()
            if currentSource.isSystemAudio {
                onStatusChange?(.permissionDenied("Gagal memulai tangkapan System Audio (OSStatus \(startStatus)). Izinkan di System Settings → Privacy & Security → Screen & System Audio Recording."))
            } else {
                onStatusChange?(.error("Gagal memulai perangkat audio (OSStatus \(startStatus))."))
            }
            return
        }

        self.activeDeviceID = deviceID
        self.ioProcID = procID
        self.isRunning = true
        onStatusChange?(.running(sampleRate: sampleRate, channels: channels))
    }

    // MARK: - Hardware Change Listeners

    private func installHardwareListeners() {
        var defaultOutAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard let self, self.isRunning, self.currentSource.isSystemAudio else { return }
                // Re-attach system tap smoothly when default output device changes (e.g., Speakers -> AirPods)
                self.start(source: .systemAudio)
            }
        }
        defaultOutputListenerBlock = outBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultOutAddr,
            DispatchQueue.main,
            outBlock
        )

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.onDevicesChanged?(self.availableSources())
        }
        devicesListenerBlock = devBlock
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            DispatchQueue.main,
            devBlock
        )
    }

    private func removeHardwareListeners() {
        if let outBlock = defaultOutputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                DispatchQueue.main,
                outBlock
            )
        }
        if let devBlock = devicesListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                DispatchQueue.main,
                devBlock
            )
        }
    }

    // MARK: - CoreAudio Query Helpers

    private static func defaultOutputDeviceUID() -> String? {
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceUID(deviceID)
    }

    private static func deviceUID(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let unwrapped = cfStr?.takeRetainedValue() else { return nil }
        return unwrapped as String
    }

    private static func deviceName(_ deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let unwrapped = cfStr?.takeRetainedValue() else { return nil }
        return unwrapped as String
    }

    private static func deviceNominalSampleRate(_ deviceID: AudioDeviceID) -> Double? {
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        guard status == noErr, rate > 0 else { return nil }
        return rate
    }

    private static func deviceInputChannelCount(_ deviceID: AudioDeviceID) -> Int? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        let bufferListPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferListPtr) == noErr else {
            return nil
        }

        let buffers = UnsafeMutableAudioBufferListPointer(bufferListPtr)
        let total = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        return total > 0 ? total : nil
    }

    private static func deviceInputBufferCount(_ deviceID: AudioDeviceID) -> Int? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        let bufferListPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferListPtr) == noErr else {
            return nil
        }

        return UnsafeMutableAudioBufferListPointer(bufferListPtr).count
    }

    private static func enumerateInputDevices() -> [AudioSource] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr else {
            return []
        }

        var sources: [AudioSource] = []
        for id in deviceIDs {
            guard let channels = deviceInputChannelCount(id), channels > 0,
                  let uid = deviceUID(id),
                  let name = deviceName(id) else { continue }
            // Skip our own private aggregate tap device if somehow visible
            if uid.hasPrefix("com.local.lufsbar.") { continue }
            sources.append(.inputDevice(uid: uid, name: name, deviceID: id))
        }
        return sources
    }
}
