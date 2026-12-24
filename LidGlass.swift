import AppKit
import QuartzCore

// Angle mapping adapted from ClamShell and backdrop setup from SideEye (MIT, see NOTICE).
enum GlassProfile {
    static let startAngle = 120.0
    static let adjustment = 8.0

    static func progress(_ angle: Double, start: Double) -> Double {
        guard angle.isFinite, (0...180).contains(angle), start > 8 else { return 0 }
        let t = min(1, max(0, (start - angle) / (start - 8)))
        // A gentle ease-out keeps the top edge visibly soft early in the fold.
        return t * (1.5 - 0.5 * t)
    }

    // The hinge is the bottom edge. Leave a narrow strip completely sharp.
    static func strength(height: Double) -> Double {
        let y = max(0, min(1, (height - 0.10) / 0.90))
        return y * y
    }

    static func demoAngle(_ seconds: Double) -> Double {
        let t = max(0, min(1, min(seconds, 3.6 - seconds) / 1.55))
        return startAngle - (startAngle - 8) * t
    }

    static func approach(_ value: Double, target: Double, dt: Double) -> Double {
        // Smooth the sensor's whole-degree increments, with a softer release on opening.
        let tau = target < value ? 0.095 : 0.052
        let next = target + (value - target) * exp(-dt / tau)
        return abs(next - target) < 0.001 ? target : next
    }
}

struct GlassMotion {
    private(set) var isClosed = false
    private var peak: Double?
    private var lastPosition = 0.0
    private var movedAt = 0.0

    mutating func sample(_ angle: Double?, now: Double, closed: Bool? = nil) -> Double {
        // A closed, awake Mac can keep its desktop live for screen sharing.
        // Either signal can stop the overlay. Require a wider opening to resume
        // so that a noisy hinge reading cannot keep bringing the blur back.
        if closed == true || angle.map({ (0...3).contains($0) }) == true {
            isClosed = true
        }
        guard let angle, (0...180).contains(angle) else {
            peak = nil
            return 0
        }
        if isClosed {
            guard closed != true, angle >= 6 else { return 0 }
            isClosed = false
            peak = GlassProfile.startAngle
            lastPosition = angle
            movedAt = now
        }
        // On wake the first reading may already be part way through opening.
        if peak == nil {
            peak = angle <= 20 ? GlassProfile.startAngle : angle
            lastPosition = angle
            movedAt = now
        }
        if abs(angle - lastPosition) >= 2 {
            lastPosition = angle
            movedAt = now
        } else if angle > 20 && now - movedAt >= 0.7 {
            // A stationary, partly open screen is a new working position.
            peak = angle
        }
        let reference = max(peak ?? angle, angle)
        peak = reference
        // Ease in after a deliberate close without shifting the 120° curve.
        let blend = min(1, max(0, (reference - angle - GlassProfile.adjustment) / 5))
        return blend * GlassProfile.progress(angle, start: min(GlassProfile.startAngle, reference))
    }
}

final class GlassOverlay {
    private let window: NSWindow
    private let blur: VariableBlurLayer
    private let mask: CGImage

    init?(screen: NSScreen) {
        // Use the full display, including the menu bar and Dock, even when
        // Owlid's settings window is closed or lives on another display.
        let frame = screen.frame
        guard let effect = VariableBlurLayer.make(),
              let ctx = CGContext(data: nil, width: 8, height: 512, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for row in 0..<512 {
            ctx.setFillColor(gray: 1, alpha: GlassProfile.strength(height: Double(row) / 511))
            ctx.fill(CGRect(x: 0, y: row, width: 8, height: 1))
        }
        guard let image = ctx.makeImage() else { return nil }
        mask = image
        blur = effect
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(frame, display: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.backgroundColor = .clear
        let canvas = NSView(frame: CGRect(origin: .zero, size: frame.size))
        canvas.layer = CALayer()
        canvas.wantsLayer = true
        blur.layer.frame = canvas.bounds
        canvas.layer?.addSublayer(blur.layer)
        window.contentView = canvas
    }

    func show(_ progress: Double) -> Bool {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard blur.update(radius: 32 * progress, mask: mask) else { return false }
        if !window.isVisible { window.orderFrontRegardless() }
        return true
    }

    func hide() { window.orderOut(nil) }
}

// HID feature reads can block during wake. Keep the device on one queue and
// allow only one outstanding read. A stopped reader cannot restart its timer.
private final class AngleReader {
    private let queue = DispatchQueue(label: "Owlid.lidAngle", qos: .userInitiated)
    private var sensor: LidSensor?

    func read(_ completion: @escaping (Double?) -> Void) {
        queue.async {
            if self.sensor == nil { self.sensor = LidSensor() }
            let angle = self.sensor?.readAngle()
            if angle == nil { self.sensor = nil }
            DispatchQueue.main.async { completion(angle) }
        }
    }
}

final class LidGlass {
    private let prefs: UserDefaults
    private let lidState: () -> Bool?
    private var reader: AngleReader?
    private var animation: Timer?
    private var overlay: GlassOverlay?
    private var panel: NSScreen?
    private var current = 0.0
    private var target = 0.0
    private var motion = GlassMotion()
    private var demoMotion = GlassMotion()
    private var lastFrame = 0.0
    private var demoStart: Double?
    private var watchdog: Timer?
    private var suspended = false
    private(set) var issue: String?
    var enabled: Bool { prefs.bool(forKey: "lidGlass") }

    init(prefs: UserDefaults, lidState: @escaping () -> Bool?) {
        self.prefs = prefs
        self.lidState = lidState
    }

    func setEnabled(_ on: Bool) {
        prefs.set(on, forKey: "lidGlass")
        restart()
    }

    func suspend() {
        suspended = true
        clear()
    }

    func resume() {
        suspended = false
        restart()
    }

    // Drop the window immediately, without the opening fade. Keep the reader
    // alive so the next physical opening can still drive the effect.
    private func removeOverlay() {
        watchdog?.invalidate()
        watchdog = nil
        animation?.invalidate()
        animation = nil
        overlay?.hide()
        overlay = nil
        demoStart = nil
        demoMotion = GlassMotion()
        current = 0
        target = 0
    }

    private func clear() {
        removeOverlay()
        reader = nil
        panel = nil
        motion = GlassMotion()
    }

    func restart(preview: Bool = false) {
        clear()
        issue = nil
        guard !suspended, enabled || preview else { return }
        // Never substitute the main (possibly external) screen for the internal one.
        guard let screen = NSScreen.screens.first(where: {
            guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(id) != 0 && CGDisplayIsActive(id) != 0 && CGDisplayIsInMirrorSet(id) == 0
        }) else {
        issue = L("Use the built-in display without mirroring enabled.")
            return
        }
        panel = screen
        if preview { demoStart = CACurrentMediaTime() }
        let source = AngleReader()
        reader = source
        poll(source)
    }

    private func poll(_ source: AngleReader) {
        source.read { [weak self, weak source] angle in
            guard let self, let source, self.reader === source else { return }
            let progress = self.motion.sample(angle, now: CACurrentMediaTime(), closed: self.lidState())
            if self.motion.isClosed {
                self.removeOverlay()
                self.issue = nil
                if !self.enabled { self.clear(); return }
            } else if self.demoStart != nil {
                self.animate()
            } else if angle != nil {
                self.target = progress
                if self.target != self.current { self.animate() }
                self.issue = nil
                self.watchdog?.invalidate()
                if self.target > 0 {
                    let timer = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in
                        self?.removeOverlay()
                        self?.motion = GlassMotion()
                    }
                    self.watchdog = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            } else {
                self.removeOverlay()
                self.issue = L("The lid angle is temporarily unavailable. Preview is still available.")
            }
            let delay: Double
            if self.motion.isClosed || self.demoStart != nil { delay = 0.09 }
            else { delay = angle.map { $0 > 95 ? 0.09 : 0.033 } ?? 3 }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak source] in
                guard let self, let source, self.reader === source else { return }
                self.poll(source)
            }
        }
    }

    private func animate() {
        guard animation == nil else { return }
        lastFrame = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step() }
        animation = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func step() {
        let now = CACurrentMediaTime()
        if let start = demoStart {
            if now - start >= 3.6 { restart(); return }
            target = demoMotion.sample(GlassProfile.demoAngle(now - start), now: now)
        }
        current = GlassProfile.approach(current, target: target, dt: now - lastFrame)
        lastFrame = now
        if current == 0 {
            overlay?.hide()
            overlay = nil
        } else if let panel {
            if overlay == nil { overlay = GlassOverlay(screen: panel) }
            guard overlay?.show(current) == true else {
                clear()
                issue = L("This system does not support progressive blur.")
                return
            }
        }
        if demoStart == nil && current == target {
            animation?.invalidate()
            animation = nil
        }
    }
}
