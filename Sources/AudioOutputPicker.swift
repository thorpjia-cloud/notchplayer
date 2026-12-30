import AppKit
import SwiftUI
import CoreAudio

struct AudioOutputDevice: Equatable {
    let id: AudioDeviceID
    let name: String
    let transport: UInt32

    static let genericSymbol = "speaker.wave.2"

    fileprivate var shortProductName: String {
        // Only strip an explicit possessive prefix from recognizable AirPods model names.
        let pattern = #"^.+?(?:['’]s\s+|的\s*)(AirPods(?: Pro| Max)?(?: [1-4])?)$"#
        guard let range = name.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
              range == name.startIndex..<name.endIndex,
              let suffix = name.range(of: #"AirPods(?: Pro| Max)?(?: [1-4])?$"#, options: [.regularExpression, .caseInsensitive]) else { return name }
        return String(name[suffix])
    }

    private var modelSymbol: String? {
        guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else { return nil }
        let product = shortProductName.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: #"^apple\s+"#, with: "", options: .regularExpression)
        switch product {
        case "airpods pro", "airpods pro 1", "airpods pro 2", "airpods pro 3": return "airpodspro"
        case "airpods max", "airpods max 1", "airpods max 2": return "airpodsmax"
        case "airpods 3": return "airpods.gen3"
        case "airpods 4": return "airpods.gen4"
        case "airpods", "airpods 1", "airpods 2": return "airpods"
        default: return nil
        }
    }

    private var transportSymbol: String {
        switch transport {
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let earphoneName = #"^(?:LE[ _-]+)?(?:Sony[ _-]+)?LinkBuds(?:[ _-]+(?:Open|Fit|S))?$|\b(?:headphones|headset|earbuds)$|(?:耳机|耳機)$"#
            // Bluetooth transport alone does not distinguish headphones from speakers.
            return label.range(of: earphoneName, options: [.regularExpression, .caseInsensitive]) == nil
                ? Self.genericSymbol : "headphones"
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeUSB: return "cable.connector"
        default: return Self.genericSymbol
        }
    }

    func symbolImage(load: (String) -> NSImage? = { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }) -> NSImage? {
        if let modelSymbol {
            if let image = load(modelSymbol) { return image }
            if modelSymbol.hasPrefix("airpods.gen"), let image = load("airpods") { return image }
            return load("headphones") ?? load(Self.genericSymbol)
        }
        return load(transportSymbol) ?? load(Self.genericSymbol)
    }
}

enum SystemAudioOutput {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static var currentDevice: AudioDeviceID? { uint32(system, kAudioHardwarePropertyDefaultOutputDevice) }

    private static func name(of device: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return "音频设备" }
        return name.takeRetainedValue() as String
    }

    static func deviceInfo(for id: AudioDeviceID) -> AudioOutputDevice {
        AudioOutputDevice(id: id, name: name(of: id), transport: uint32(id, kAudioDevicePropertyTransportType) ?? 0)
    }

    static func devices() -> [AudioOutputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap { id in
            // Exclude microphones and private capture/aggregate devices from the user's output menu.
            guard uint32(id, kAudioDevicePropertyDeviceIsAlive) == 1,
                  uint32(id, kAudioDevicePropertyIsHidden) != 1,
                  uint32(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioDevicePropertyScopeOutput) == 1 else { return nil }
            return deviceInfo(for: id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func displayName(for device: AudioOutputDevice, availableDevices: @autoclosure () -> [AudioOutputDevice]) -> String {
        let short = device.shortProductName
        guard short != device.name else { return device.name }
        let matches = availableDevices().filter {
            $0.shortProductName.caseInsensitiveCompare(short) == .orderedSame
        }
        return matches.count == 1 && matches.first?.id == device.id ? short : device.name
    }

    static func select(_ device: AudioDeviceID) -> OSStatus {
        // Revalidate at selection time because headphones can disconnect while the menu is open.
        guard devices().contains(where: { $0.id == device }) else { return kAudioHardwareBadDeviceError }
        if currentDevice == device { return noErr }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = device
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device)
    }
}

// Keep the device icon at the left while the title yields room to the volume slider.
private final class OutputButtonCell: NSButtonCell {
    static let titleFont = NSFont.systemFont(ofSize: 11, weight: .regular)

    var volumeExpansion: CGFloat = 0
    var menuPresented = false
    private var pressed: Bool { isHighlighted || menuPresented }
    private let leadingInset: CGFloat = 12
    private let iconSize: CGFloat = 13
    private let titleGap: CGFloat = 7
    private let titleTrailingInset: CGFloat = 8
    private var labelFont: NSFont { font ?? Self.titleFont }
    private var titleSize: NSSize { (title as NSString).size(withAttributes: [.font: labelFont]) }

    var preferredWidth: CGFloat {
        leadingInset + iconSize + titleGap + ceil(titleSize.width) + titleTrailingInset
    }

    private func contentRects(_ bounds: NSRect) -> (image: NSRect, title: NSRect) {
        let compactInset = (AudioOutputStripGeometry.compactDeviceWidth - iconSize) / 2
        let x = bounds.minX + leadingInset + volumeExpansion * (compactInset - leadingInset)
        let titleX = x + iconSize + titleGap
        let textHeight = ceil(titleSize.height)
        return (NSRect(x: x, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize),
                NSRect(x: titleX, y: bounds.midY - textHeight / 2,
                       width: max(0, bounds.maxX - titleX - titleTrailingInset), height: textHeight))
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect { contentRects(rect).image }
    override func titleRect(forBounds rect: NSRect) -> NSRect { contentRects(rect).title }

    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let graphite = isDark ? (pressed ? (29, 29, 29) : (37, 37, 37))
                              : (pressed ? (46, 48, 51) : (54, 56, 59))
        let tint = NSColor(white: 0.97, alpha: 1)
        let fill = NSColor(srgbRed: CGFloat(graphite.0) / 255, green: CGFloat(graphite.1) / 255,
                           blue: CGFloat(graphite.2) / 255, alpha: 1)
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setFillColor(fill.cgColor)
            if volumeExpansion >= 1 {
                context.addPath(CGPath(ellipseIn: frame, transform: nil))
            } else {
                if volumeExpansion > 0 {
                    // Round the silhouette toward a circle while its width closes.
                    let rounding = min(frame.width, frame.height) / 2 * volumeExpansion
                    context.addPath(CGPath(roundedRect: frame, cornerWidth: rounding,
                                           cornerHeight: rounding, transform: nil))
                    context.clip()
                }
                let outline = ResolvedContinuousCorner(radius: NotchCorners.contentRadius)
                context.addPath(outline.path(in: frame).cgPath)
            }
            context.fillPath()
            context.restoreGState()
        }
        let inset = pressed ? (view.isFlipped ? 0.5 : -0.5) : 0
        let rects = contentRects(frame.offsetBy(dx: 0, dy: inset))
        if let image {
            let symbol = image.withSymbolConfiguration(.init(paletteColors: [tint])) ?? image
            let scale = min(rects.image.width / symbol.size.width, rects.image.height / symbol.size.height)
            let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            let imageRect = NSRect(x: rects.image.midX - size.width / 2,
                                   y: rects.image.midY - size.height / 2, width: size.width, height: size.height)
            symbol.draw(in: imageRect, from: .zero, operation: .sourceOver,
                        fraction: 1, respectFlipped: true, hints: nil)
        }
        let titleOpacity = max(0, 1 - 2 * volumeExpansion)
        guard titleOpacity > 0, rects.title.width > 0 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        (title as NSString).draw(in: rects.title, withAttributes: [
            .font: labelFont,
            .foregroundColor: tint.withAlphaComponent(titleOpacity),
            .paragraphStyle: paragraph
        ])
    }
}

private final class OutputButton: NSButton {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

struct AudioOutputStripGeometry {
    static let compactDeviceWidth: CGFloat = 40

    let device: CGRect
    let speaker: CGRect
    let slider: CGRect
    let volumeRegion: CGRect

    init(bounds: CGRect, progress: CGFloat, preferredDeviceWidth: CGFloat) {
        let defaultDeviceWidth = floor(bounds.width * 0.49)
        let speakerInset: CGFloat = 9
        let speakerWidth: CGFloat = 14
        let sliderOffset = speakerInset + speakerWidth + 5
        let trailingInset: CGFloat = 10
        // Short names keep the original split. Longer labels may borrow width
        // while leaving 58 pt of slider at the normal panel width.
        let maxDeviceWidth = max(defaultDeviceWidth, bounds.width - sliderOffset - trailingInset - 58)
        let normalWidth = min(maxDeviceWidth, max(defaultDeviceWidth, preferredDeviceWidth))
        let deviceWidth = normalWidth + (Self.compactDeviceWidth - normalWidth) * progress
        let deviceEndX = bounds.minX + deviceWidth
        let speakerX = deviceEndX + speakerInset
        let sliderX = deviceEndX + sliderOffset
        device = CGRect(x: bounds.minX, y: bounds.minY, width: deviceWidth, height: bounds.height)
        speaker = CGRect(x: speakerX, y: bounds.midY - speakerWidth / 2, width: speakerWidth, height: speakerWidth)
        slider = CGRect(x: sliderX, y: bounds.midY - 10,
                        width: max(0, bounds.maxX - trailingInset - sliderX), height: 20)
        volumeRegion = CGRect(x: deviceEndX + 1, y: bounds.minY,
                              width: max(0, bounds.maxX - deviceEndX - 1), height: bounds.height)
    }
}

private final class VolumeTrackCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        guard let view = controlView, let context = NSGraphicsContext.current?.cgContext else {
            super.drawBar(inside: rect, flipped: flipped)
            return
        }
        let height = min(3, rect.height)
        let track = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        let path = CGPath(roundedRect: track, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let knobX = min(track.maxX, max(track.minX, knobRect(flipped: flipped).midX))
        let rightToLeft = view.userInterfaceLayoutDirection == .rightToLeft
        let fillRange = rightToLeft ? knobX..<track.maxX : track.minX..<knobX

        context.saveGState()
        context.addPath(path)
        context.clip()
        context.setFillColor(NSColor(white: isDark ? 1 : 0, alpha: isDark ? 0.20 : 0.16).cgColor)
        context.fill(track)
        if isEnabled {
            context.setFillColor(NSColor(white: isDark ? 0.72 : 0.36, alpha: 1).cgColor)
            context.fill(CGRect(x: fillRange.lowerBound, y: track.minY,
                                width: fillRange.upperBound - fillRange.lowerBound, height: track.height))
        }
        context.restoreGState()
    }
}

private final class TrackingVolumeSlider: NSSlider {
    var editingChanged: (Bool) -> Void = { _ in }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        // Freeze the actual AppKit frame before NSSlider maps a click to a value.
        editingChanged(true)
        defer { editingChanged(false) }
        super.mouseDown(with: event)
    }
}

final class AudioOutputStripView: NSView {
    let deviceButton: NSButton
    private let speaker = NSImageView()
    private let slider = TrackingVolumeSlider()
    private let buttonCell = OutputButtonCell(imageCell: nil)
    private var preferredDeviceWidth: CGFloat = 0
    private var geometry: AudioOutputStripGeometry {
        .init(bounds: bounds, progress: progress, preferredDeviceWidth: preferredDeviceWidth)
    }
    private var progress: CGFloat = 0
    private var targetProgress: CGFloat = 0
    private var timer: Timer?
    private var dragging = false
    private var active = false
    private var menuPresented = false
    private var lastOutput: AudioOutputDevice?
    var editingChanged: (Bool) -> Void = { _ in }

    init(target: AnyObject, deviceAction: Selector, volumeAction: Selector) {
        deviceButton = OutputButton(frame: .zero)
        super.init(frame: .zero)
        deviceButton.cell = buttonCell
        deviceButton.target = target
        deviceButton.action = deviceAction
        deviceButton.isBordered = false
        deviceButton.bezelStyle = .inline
        deviceButton.imagePosition = .imageLeading
        deviceButton.font = OutputButtonCell.titleFont
        deviceButton.image = NSImage(systemSymbolName: AudioOutputDevice.genericSymbol, accessibilityDescription: nil)
        deviceButton.contentTintColor = NSColor(white: 0.97, alpha: 1)
        deviceButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        deviceButton.setAccessibilityIdentifier("audio-output-picker")

        speaker.imageScaling = .scaleProportionallyDown
        speaker.contentTintColor = .secondaryLabelColor
        speaker.setAccessibilityElement(false)
        // Keep AppKit's thumb and mouse tracking; only the muted two-tone rail is drawn here.
        slider.cell = VolumeTrackCell()
        slider.minValue = 0
        slider.maxValue = 1
        slider.isContinuous = true
        slider.controlSize = .mini
        slider.target = target
        slider.action = volumeAction
        slider.setAccessibilityLabel("系统输出音量")
        slider.setAccessibilityIdentifier("audio-output-volume")
        if #available(macOS 26.0, *) { slider.tintProminence = .none }

        addSubview(deviceButton)
        addSubview(speaker)
        addSubview(slider)
        slider.editingChanged = { [weak self] editing in
            guard let self else { return }
            self.dragging = editing
            if editing {
                self.stopAnimation()
            }
            self.editingChanged(editing)
            // Reconsider the pointer only after native tracking releases the slider.
            if !editing {
                self.updatePreferredDeviceWidth()
                self.refreshHover()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyGeometry()
    }

    override func layout() {
        super.layout()
        applyGeometry()
    }

    private func applyGeometry() {
        let layout = geometry
        deviceButton.frame = layout.device
        speaker.frame = layout.speaker
        slider.frame = layout.slider
        buttonCell.volumeExpansion = progress
        deviceButton.needsDisplay = true
    }

    private func updatePreferredDeviceWidth() {
        let width = buttonCell.preferredWidth
        guard preferredDeviceWidth != width else { return }
        preferredDeviceWidth = width
        applyGeometry()
    }

    func update(volume: OutputVolume, isDark: Bool, expanded: Bool, menuPresented: Bool) {
        let entered = expanded && !active
        let menuChanged = self.menuPresented != menuPresented
        active = expanded
        if !expanded {
            stopAnimation()
            progress = 0
            applyGeometry()
        }
        if menuPresented && !self.menuPresented { stopAnimation() }
        self.menuPresented = menuPresented
        if menuChanged {
            buttonCell.menuPresented = menuPresented
            deviceButton.needsDisplay = true
        }
        if entered || menuChanged || lastOutput != volume.outputDevice {
            lastOutput = volume.outputDevice
            if let device = lastOutput {
                deviceButton.title = SystemAudioOutput.displayName(for: device, availableDevices: SystemAudioOutput.devices())
                deviceButton.image = device.symbolImage()
            } else {
                deviceButton.title = volume.outputName
                deviceButton.image = NSImage(systemSymbolName: AudioOutputDevice.genericSymbol, accessibilityDescription: nil)
            }
            if !dragging { updatePreferredDeviceWidth() }
        }
        deviceButton.toolTip = "播放设备：\(volume.outputName)"
        deviceButton.setAccessibilityLabel("播放设备：\(volume.outputName)")
        let speakerName = volume.value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"
        speaker.image = NSImage(systemSymbolName: speakerName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        slider.isEnabled = volume.available
        if !dragging { slider.doubleValue = volume.value }
        slider.toolTip = volume.available ? "系统输出音量" : "当前输出设备不支持系统音量调整"
    }

    private func refreshHover() {
        guard active, !menuPresented else { return }
        updateHover(at: NSEvent.mouseLocation)
    }

    func updateHover(at screenPoint: NSPoint) {
        guard active, !dragging, !menuPresented, let window else { return }
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        // The currently drawn volume region includes the new space as it opens.
        let hovered = slider.isEnabled && geometry.volumeRegion.contains(point)
        animate(to: hovered ? 1 : 0)
    }

    private func stopAnimation() {
        timer?.invalidate()
        timer = nil
        targetProgress = progress
    }

    private func animate(to target: CGFloat) {
        guard target != targetProgress || (timer == nil && progress != target) else { return }
        stopAnimation()
        targetProgress = target
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            progress = target
            applyGeometry()
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        let from = progress
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = min(1, (ProcessInfo.processInfo.systemUptime - start) / 0.20)
            let eased = t * t * (3 - 2 * t)
            self.progress = from + (target - from) * eased
            self.applyGeometry()
            if t == 1 {
                timer.invalidate()
                self.timer = nil
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    deinit { timer?.invalidate() }
}

struct AudioOutputPicker: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var volume: OutputVolume
    var expanded: Bool
    var menuPresented: Bool
    var presentationChanged: (Bool) -> Void
    var editingChanged: (Bool) -> Void
    var stripReady: (AudioOutputStripView) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AudioOutputStripView {
        let strip = AudioOutputStripView(target: context.coordinator,
                                         deviceAction: #selector(Coordinator.showDevices(_:)),
                                         volumeAction: #selector(Coordinator.changeVolume(_:)))
        stripReady(strip)
        updateNSView(strip, context: context)
        return strip
    }

    func updateNSView(_ strip: AudioOutputStripView, context: Context) {
        context.coordinator.volume = volume
        context.coordinator.presentationChanged = presentationChanged
        strip.editingChanged = editingChanged
        strip.update(volume: volume, isDark: colorScheme == .dark, expanded: expanded, menuPresented: menuPresented)
    }

    final class Coordinator: NSObject {
        weak var volume: OutputVolume?
        var presentationChanged: (Bool) -> Void = { _ in }
        private var selectionError: OSStatus?

        @objc func changeVolume(_ slider: NSSlider) {
            volume?.set(slider.doubleValue)
        }

        @objc func showDevices(_ button: NSButton) {
            // Keep the notch and its native glass active while the menu tracks outside the panel.
            presentationChanged(true)
            defer { volume?.refresh(); presentationChanged(false) }
            selectionError = nil
            let menu = NSMenu()
            menu.appearance = button.effectiveAppearance
            button.menu = menu
            defer { button.menu = nil }
            menu.autoenablesItems = false
            let bluetooth = NSMenuItem(title: "连接蓝牙设备…", action: #selector(openBluetoothSettings), keyEquivalent: "")
            bluetooth.target = self
            menu.addItem(bluetooth)
            menu.addItem(.separator())
            let heading = NSMenuItem(title: "声音输出", action: nil, keyEquivalent: "")
            heading.isEnabled = false
            menu.addItem(heading)
            let current = SystemAudioOutput.currentDevice
            let devices = SystemAudioOutput.devices()
            for device in devices {
                let item = NSMenuItem(title: device.name, action: #selector(selectDevice(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = NSNumber(value: device.id)
                item.state = device.id == current ? .on : .off
                item.image = device.symbolImage()
                menu.addItem(item)
            }
            if devices.isEmpty {
                let empty = NSMenuItem(title: "暂无可用输出设备", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            }
            menu.addItem(.separator())
            let settings = NSMenuItem(title: "AirPlay 与声音设置…", action: #selector(openSoundSettings), keyEquivalent: "")
            settings.target = self
            menu.addItem(settings)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
            if selectionError != nil {
                let alert = NSAlert()
                alert.messageText = "未能切换播放设备"
                alert.informativeText = "设备可能已断开。请重新连接后选择，或前往声音设置。"
                alert.addButton(withTitle: "好")
                alert.runModal()
            }
        }

        @objc private func selectDevice(_ item: NSMenuItem) {
            guard let device = item.representedObject as? NSNumber else { return }
            let status = SystemAudioOutput.select(device.uint32Value)
            if status != noErr { selectionError = status }
        }

        @objc private func openBluetoothSettings() {
            // The system settings extension declares this legacy identifier and URL support.
            // Pairing and connection state stay owned by macOS.
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preferences.Bluetooth")!)
        }

        @objc private func openSoundSettings() {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/PreferencePanes/Sound.prefPane"))
        }
    }
}
