import AppKit
import Accelerate
import Combine
import CoreAudio
import Darwin

// A short, overlapping FFT keeps bass resolution without visibly delaying transients.
final class SpectrumAnalyzer {
    static let count = 2048
    static let ranges: [ClosedRange<Double>] = [60...160, 160...400, 400...1000, 1000...2500, 2500...6300, 6300...16000]
    private let bands: [Range<Int>]
    private let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
    private var window = [Float](repeating: 0, count: count)
    private var leftRing = [Float](repeating: 0, count: count)
    private var rightRing = [Float](repeating: 0, count: count)
    private var work = [Float](repeating: 0, count: count)
    private var real = [Float](repeating: 0, count: count / 2)
    private var imaginary = [Float](repeating: 0, count: count / 2)
    private var power = [Float](repeating: 0, count: count / 2)
    private var rightPower = [Float](repeating: 0, count: count / 2)
    private var cursor = 0
    private var framesUntilAnalysis = count
    private var normalization: Float = 1
    private let lock = NSLock()
    private var latest = [Float](repeating: 0, count: SpectrumAnalyzer.ranges.count)
    private var lastFrame: TimeInterval = 0
    private(set) var receivedSignal = false

    init(sampleRate: Double) {
        bands = Self.ranges.map { range in
            guard sampleRate.isFinite && sampleRate > 0 else { return 0..<0 }
            let lastBin = Double(Self.count / 2)
            let lower = Int(min(lastBin, max(1, ceil(range.lowerBound * Double(Self.count) / sampleRate))))
            let upper = Int(min(lastBin, ceil(range.upperBound * Double(Self.count) / sampleRate)))
            return lower..<max(lower, upper)
        }
        vDSP_hann_window(&window, vDSP_Length(Self.count), Int32(vDSP_HANN_NORM))
        normalization = 0.5 / (2 * Float(Self.count) * window.reduce(0) { $0 + $1 * $1 })
    }
    deinit { vDSP_destroy_fftsetup(setup) }

    func push(left: Float, right: Float) {
        leftRing[cursor] = left.isFinite ? left : 0
        rightRing[cursor] = right.isFinite ? right : 0
        advance(1)
    }

    private func advance(_ frames: Int) {
        cursor += frames
        if cursor == Self.count { cursor = 0 }
        framesUntilAnalysis -= frames
        if framesUntilAnalysis == 0 {
            framesUntilAnalysis = 512
            analyze()
        }
    }
    func consume(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let data = first.mData else { return }
        let channels = Int(first.mNumberChannels)
        guard channels > 0 else { return }
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
        guard frames > 0 else { return }
        let samples = data.assumingMemoryBound(to: Float.self)
        if channels >= 2 {
            append(samples, leftStride: channels, samples + 1, rightStride: channels, frames: frames)
        } else if buffers.count > 1, let rightData = buffers[1].mData {
            let right = rightData.assumingMemoryBound(to: Float.self)
            let rightChannels = max(1, Int(buffers[1].mNumberChannels))
            let rightFrames = Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.size / rightChannels
            append(samples, leftStride: 1, right, rightStride: rightChannels, frames: min(frames, rightFrames))
        } else {
            append(samples, leftStride: 1, samples, rightStride: 1, frames: frames)
        }
    }

    private func append(_ left: UnsafePointer<Float>, leftStride: Int, _ right: UnsafePointer<Float>,
                        rightStride: Int, frames: Int) {
        var consumed = 0
        while consumed < frames {
            let length = min(frames - consumed, Self.count - cursor, framesUntilAnalysis)
            let leftStart = left + consumed * leftStride
            let rightStart = right + consumed * rightStride
            leftRing.withUnsafeMutableBufferPointer { leftBuffer in
                rightRing.withUnsafeMutableBufferPointer { rightBuffer in
                    let leftTarget = leftBuffer.baseAddress! + cursor
                    let rightTarget = rightBuffer.baseAddress! + cursor
                    if leftStart == rightStart && leftStride == rightStride {
                        for index in 0..<length {
                            let sample = leftStart[index * leftStride]
                            let finite = sample.isFinite ? sample : 0
                            leftTarget[index] = finite
                            rightTarget[index] = finite
                        }
                    } else {
                        for index in 0..<length {
                            let l = leftStart[index * leftStride]
                            let r = rightStart[index * rightStride]
                            leftTarget[index] = l.isFinite ? l : 0
                            rightTarget[index] = r.isFinite ? r : 0
                        }
                    }
                }
            }
            advance(length)
            consumed += length
        }
    }

    private func spectrum(of ring: [Float], into output: UnsafeMutablePointer<Float>) {
        let tail = Self.count - cursor
        ring.withUnsafeBufferPointer { samples in
            window.withUnsafeBufferPointer { weights in
                work.withUnsafeMutableBufferPointer { fftInput in
                    let destination = fftInput.baseAddress!
                    let source = samples.baseAddress!
                    let window = weights.baseAddress!
                    vDSP_vmul(source + cursor, 1, window, 1, destination, 1, vDSP_Length(tail))
                    if cursor > 0 {
                        vDSP_vmul(source, 1, window + tail, 1, destination + tail, 1, vDSP_Length(cursor))
                    }
                }
            }
        }
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                work.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.count / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.count / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, output, 1, vDSP_Length(Self.count / 2))
            }
        }
    }

    private func analyze() {
        // Keep channels separate through the FFT so opposite-phase stereo does not cancel.
        let levels = power.withUnsafeMutableBufferPointer { left in
            rightPower.withUnsafeMutableBufferPointer { right in
                let sum = left.baseAddress!
                spectrum(of: leftRing, into: sum)
                spectrum(of: rightRing, into: right.baseAddress!)
                vDSP_vadd(sum, 1, right.baseAddress!, 1, sum, 1, vDSP_Length(left.count))
                return bands.map { band -> Float in
                    guard !band.isEmpty else { return 0 }
                    var energy: Float = 0
                    vDSP_sve(sum + band.lowerBound, 1, &energy, vDSP_Length(band.count))
                    return Self.displayLevel(energy: energy * normalization)
                }
            }
        }
        if !receivedSignal && levels.contains(where: { $0 > 0.02 }) {
            receivedSignal = true
            NSLog("notchplayer spectrum: received non-silent PCM")
        }
        lock.lock(); latest = levels; lastFrame = ProcessInfo.processInfo.systemUptime; lock.unlock()
    }

    private static func displayLevel(energy: Float) -> Float {
        let decibels = 10 * log10(max(energy, 1e-12))
        // Keep a shared dB scale. Ease in near the noise floor and leave headroom for peaks.
        let level = max(0, min(1, (decibels + 54) / 54))
        return level * level * (3 - 2 * level)
    }
    func snapshot() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime - lastFrame < 0.25 ? latest : Array(repeating: 0, count: SpectrumAnalyzer.ranges.count)
    }
}

final class PlaybackFrameClock {
    var mouse: (() -> Void)? { didSet { updateTimer() } }
    var waveform: ((TimeInterval) -> Void)? { didSet { updateTimer() } }
    private var timer: Timer?

    deinit { timer?.invalidate() }

    private func updateTimer() {
        assert(Thread.isMainThread)
        guard mouse != nil || waveform != nil else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            self?.mouse?()
            self?.waveform?(ProcessInfo.processInfo.systemUptime)
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

final class AudioSpectrum: ObservableObject {
    private static let zeroLevels = [CGFloat](repeating: 0, count: SpectrumAnalyzer.ranges.count)
    private let levelSubject = CurrentValueSubject<[CGFloat], Never>(zeroLevels)
    var levelUpdates: AnyPublisher<[CGFloat], Never> { levelSubject.eraseToAnyPublisher() }
    @Published private(set) var status = "播放后显示实时频谱：从左到右为低频至高频"
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    private var analyzer: SpectrumAnalyzer?
    private let audioQueue = DispatchQueue(label: "local.nooklab.spectrum", qos: .userInitiated)
    private let captureQueue = DispatchQueue(label: "local.nooklab.capture")
    private var generation = 0
    let frameClock = PlaybackFrameClock()
    private var visible = true
    private var activeSource: SpectrumSource?
    // These fields and the Core Audio listener live on captureQueue.
    private var captureRequest = 0
    private var processListener: AudioObjectPropertyListenerBlock?
    private var processObject: AudioObjectID?
    private var verifiedProcess = false
    private var processStart: ProcessStart?
    private var previousTick = ProcessInfo.processInfo.systemUptime

    func update(source: SpectrumSource?, playing: Bool) {
        let source = playing ? source : nil
        guard source != activeSource else { return }
        activeSource = source
        generation += 1
        let request = generation
        analyzer = nil
        if source != nil || !visible { publishLevels(Self.zeroLevels) }
        startSmoothing()
        status = source == nil ? "播放已暂停" : "正在连接音频"
        // Core Audio can wait for system consent; never block the notch's UI thread.
        captureQueue.async { [weak self] in
            guard let self else { return }
            self.captureRequest = request
            self.stopFollowingProcess()
            self.stopCapture()
            guard let source else { return }
            guard #available(macOS 14.2, *) else {
                self.publishCapture(nil, status: "实时频谱需要 macOS 14.2", request: request)
                return
            }
            switch source {
            case .application(let bundle):
                self.connect(.application(bundle), owner: bundle, request: request)
            case .reportedProcess(_, _, let pid):
                guard let pid else {
                    self.publishCapture(nil, status: "等待播放器报告音频进程", request: request)
                    return
                }
                self.followProcess(source, pid: pid, request: request)
            }
        }
    }

    private enum TapTarget {
        case application(String)
        case process(AudioObjectID)
    }

    private struct ProcessStart: Equatable {
        let seconds: UInt64
        let microseconds: UInt64

        init?(_ pid: pid_t) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            seconds = info.pbi_start_tvsec
            microseconds = info.pbi_start_tvusec
        }
    }

    private func publishCapture(_ analyzer: SpectrumAnalyzer?, status: String, request: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == request else { return }
            self.analyzer = analyzer
            if self.status != status { self.status = status }
            if analyzer != nil { self.startSmoothing() }
        }
    }

    @available(macOS 14.2, *)
    private func connect(_ target: TapTarget, owner: String, request: Int) {
        do {
            let analyzer = try startCapture(target: target, owner: owner)
            publishCapture(analyzer, status: "六段实时频谱：60–160 Hz · 160–400 Hz · 400–1k Hz · 1–2.5k Hz · 2.5–6.3k Hz · 6.3–16k Hz",
                           request: request)
        } catch {
            stopCapture()
            NSLog("notchplayer spectrum: %@", String(describing: error))
            publishCapture(nil, status: "音频频谱不可用；请检查系统设置中的系统音频录制权限，允许后暂停并重新播放",
                           request: request)
        }
    }

    @available(macOS 14.2, *)
    private func followProcess(_ source: SpectrumSource, pid: pid_t, request: Int) {
        processStart = ProcessStart(pid)
        var address = Self.address(kAudioHardwarePropertyProcessObjectList)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshProcess(source, pid: pid, request: request)
        }
        let result = AudioObjectAddPropertyListenerBlock(Self.audioSystem, &address, captureQueue, listener)
        if result == noErr { processListener = listener }
        refreshProcess(source, pid: pid, request: request)
    }

    @available(macOS 14.2, *)
    private func refreshProcess(_ source: SpectrumSource, pid: pid_t, request: Int) {
        guard captureRequest == request else { return }
        let start = ProcessStart(pid)
        let sameProcess = processStart.map { $0 == start } ?? true
        let candidate = sameProcess ? Self.verifiedProcessObject(for: source, pid: pid) : nil
        guard candidate != processObject || !verifiedProcess else { return }
        let canBind = !verifiedProcess || processStart != nil
        if processObject != nil { stopCapture() }
        processObject = nil
        guard canBind, let candidate else {
            publishCapture(nil, status: "等待播放器音频进程", request: request)
            return
        }
        processStart = processStart ?? start
        processObject = candidate
        verifiedProcess = true
        connect(.process(candidate), owner: source.owner, request: request)
    }

    private static let audioSystem = AudioObjectID(kAudioObjectSystemObject)

    private static func processObject(for pid: pid_t) -> AudioObjectID? {
        var pid = pid
        var object: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = Self.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let status = AudioObjectGetPropertyData(audioSystem, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != 0 ? object : nil
    }

    private static func verifiedProcessObject(for source: SpectrumSource, pid: pid_t) -> AudioObjectID? {
        guard let object = processObject(for: pid) else { return nil }
        var actualPID: pid_t = 0
        var pidSize = UInt32(MemoryLayout<pid_t>.size)
        var pidAddress = Self.address(kAudioProcessPropertyPID)
        guard AudioObjectGetPropertyData(object, &pidAddress, 0, nil, &pidSize, &actualPID) == noErr else { return nil }
        var bundle: Unmanaged<CFString>?
        var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var bundleAddress = Self.address(kAudioProcessPropertyBundleID)
        let status = withUnsafeMutablePointer(to: &bundle) {
            AudioObjectGetPropertyData(object, &bundleAddress, 0, nil, &bundleSize, $0)
        }
        guard status == noErr, let bundle else { return nil }
        return source.verifiedObject(pid: actualPID, bundle: bundle.takeRetainedValue() as String, object: object)
    }

    private func stopFollowingProcess() {
        if let processListener {
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(Self.audioSystem, &address, captureQueue, processListener)
        }
        processListener = nil
        processObject = nil
        processStart = nil
        verifiedProcess = false
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if visible {
            if activeSource != nil || levelSubject.value.contains(where: { $0 > 0 }) { startSmoothing() }
        } else {
            // Keep the tap primed so the waveform can resume immediately as the panel closes.
            frameClock.waveform = nil
        }
    }
    private func startSmoothing() {
        guard visible, frameClock.waveform == nil else { return }
        previousTick = ProcessInfo.processInfo.systemUptime
        frameClock.waveform = { [weak self] now in
            guard let self else { return }
            let dt = min(0.1, now - self.previousTick)
            self.previousTick = now
            let target = self.analyzer?.snapshot() ?? Array(repeating: 0, count: SpectrumAnalyzer.ranges.count)
            self.smooth(toward: target, over: dt)
            if self.analyzer == nil && self.levelSubject.value.allSatisfy({ $0 == 0 }) {
                self.frameClock.waveform = nil
            }
        }
    }
    func smooth(toward target: [Float], over elapsed: TimeInterval) {
        let next = zip(levelSubject.value, target).map { level, amplitude in
            Self.smoothedLevel(level, toward: CGFloat(amplitude), over: elapsed)
        }
        publishLevels(next)
    }

    private func publishLevels(_ next: [CGFloat]) {
        assert(Thread.isMainThread)
        if next != levelSubject.value { levelSubject.send(next) }
    }
    static func smoothedLevel(_ level: CGFloat, toward target: CGFloat, over elapsed: TimeInterval) -> CGFloat {
        // Rise promptly on a beat and fall between beats while smoothing successive redraws.
        let timeConstant = target > level ? 0.022 : 0.090
        let result = level + (target - level) * CGFloat(1 - exp(-elapsed / timeConstant))
        return result < 0.001 ? 0 : result
    }
    @available(macOS 14.2, *)
    private func startCapture(target: TapTarget, owner: String) throws -> SpectrumAnalyzer {
        let description = CATapDescription()
        description.name = "notchplayer Music Spectrum"
        description.isPrivate = true
        description.isExclusive = false
        description.isMixdown = true
        description.isMono = false
        description.muteBehavior = .unmuted
        switch target {
        case .process(let object):
            description.processes = [object]
        case .application(let bundle):
            if #available(macOS 26.0, *) {
                description.bundleIDs = [bundle]
                description.isProcessRestoreEnabled = true
            } else {
                let objects = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                    .compactMap { Self.processObject(for: $0.processIdentifier) }
                guard !objects.isEmpty else { throw CaptureError(operation: "查找播放器音频", code: -1) }
                description.processes = objects
            }
        }
        try check(AudioHardwareCreateProcessTap(description, &tap), "创建音频 Tap")
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = Self.address(kAudioTapPropertyFormat)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "读取音频格式")
        guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mSampleRate > 0 else {
            throw CaptureError(operation: "不支持的音频格式", code: -1)
        }
        let configuration: [String: Any] = [
            kAudioAggregateDeviceNameKey: "notchplayer Spectrum",
            kAudioAggregateDeviceUIDKey: "local.nooklab.spectrum.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        try check(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &device), "创建频谱输入")
        let analyzer = SpectrumAnalyzer(sampleRate: format.mSampleRate)
        try check(AudioDeviceCreateIOProcIDWithBlock(&io, device, audioQueue) { _, input, _, _, _ in
            analyzer.consume(input)
        }, "接入音频流")
        try check(AudioDeviceStart(device, io), "启动频谱")
        NSLog("notchplayer spectrum: started source=%@ processes=%u", owner, UInt32(description.processes.count))
        return analyzer
    }
    private func stopCapture() {
        if let io {
            AudioDeviceStop(device, io)
            AudioDeviceDestroyIOProcID(device, io)
        }
        io = nil
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if #available(macOS 14.2, *), tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    func stop() {
        activeSource = nil; generation += 1; analyzer = nil
        let request = generation
        captureQueue.async { [self] in
            captureRequest = request
            stopFollowingProcess()
            stopCapture()
        }
        frameClock.waveform = nil
        publishLevels(Self.zeroLevels)
    }
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private func check(_ code: OSStatus, _ operation: String) throws {
        if code != noErr { throw CaptureError(operation: operation, code: code) }
    }
    private struct CaptureError: Error { let operation: String; let code: OSStatus }
}
