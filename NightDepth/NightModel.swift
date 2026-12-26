import Photos
import SwiftUI
import UIKit

/// Connects the LiDAR camera to the picture, the distance readout, and the buzz.
@MainActor
final class NightModel: ObservableObject {
    @Published var status: DepthCamera.Status = .starting
    @Published var centerDistance: Float?
    @Published var notice: String?

    @Published var mode: VisionMode {
        didSet {
            renderer?.mode = mode
            defaults.set(mode.rawValue, forKey: "mode")
        }
    }
    @Published var range: Float {
        didSet {
            renderer?.range = range
            defaults.set(range, forKey: "range")
        }
    }
    @Published var usesCamera: Bool {
        didSet {
            renderer?.cameraMix = usesCamera ? 1 : 0
            defaults.set(usesCamera, forKey: "camera")
        }
    }
    @Published var buzzes: Bool {
        didSet { defaults.set(buzzes, forKey: "buzz") }
    }
    @Published var tuning: Tuning {
        didSet {
            renderer?.tuning = tuning
            tuning.save(to: defaults)
        }
    }
    @Published var showsAdjustments = false

    private(set) var renderer: NightRenderer?
    private let camera = DepthCamera()
    private let defaults = UserDefaults.standard
    private let haptics = UIImpactFeedbackGenerator(style: .medium)
    private var lastBuzz: CFTimeInterval = 0
    private var lastReadout: CFTimeInterval = 0
    /// Buzzing starts when something is closer than this many meters.
    private let buzzDistance: Float = 1.2

    init() {
        mode = VisionMode(rawValue: defaults.integer(forKey: "mode")) ?? .green
        let savedRange = defaults.float(forKey: "range")
        range = savedRange >= 1 ? savedRange : 5
        usesCamera = defaults.bool(forKey: "camera")
        buzzes = defaults.bool(forKey: "buzz")
        tuning = Tuning.load(from: defaults)

        var problem: String?
        renderer = NightRenderer { problem = $0 }
        if let problem { status = .failed(problem) }
        renderer?.mode = mode
        renderer?.range = range
        renderer?.cameraMix = usesCamera ? 1 : 0
        renderer?.tuning = tuning

        camera.onStatus = { [weak self] in self?.status = $0 }
        camera.onFrame = { [weak self] in self?.receive($0) }
    }

    func start() {
        guard renderer != nil else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        #if targetEnvironment(simulator)
        startDemo()
        #else
        camera.start()
        #endif
        if !defaults.bool(forKey: "hinted") {
            defaults.set(true, forKey: "hinted")
            show("Tap to hide the controls. Pinch to zoom.")
        }
    }

    #if targetEnvironment(simulator)
    private var demo: Timer?

    /// The simulator has no LiDAR Scanner, so it shows a made-up room.
    private func startDemo() {
        guard demo == nil, let frame = DemoRoom.makeFrame() else { return }
        status = .running
        // Lets the cloud build open the panel for a screenshot.
        showsAdjustments = defaults.bool(forKey: "showAdjustments")
        demo = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.receive(frame) }
        }
    }
    #endif

    // MARK: Zoom

    @Published private(set) var showsWholePicture = false
    private var pinchStart: Float?

    func toggleWholePicture() {
        guard let renderer else { return }
        showsWholePicture.toggle()
        renderer.setZoom(showsWholePicture ? renderer.wholePictureZoom : 1)
    }

    func pinch(_ magnification: CGFloat) {
        guard let renderer else { return }
        let start = pinchStart ?? renderer.zoom
        pinchStart = start
        renderer.setZoom(start * Float(magnification))
        showsWholePicture = renderer.zoom < 0.99
    }

    func endPinch() {
        pinchStart = nil
    }

    func stop() {
        UIApplication.shared.isIdleTimerDisabled = false
        camera.stop()
    }

    private func receive(_ frame: DepthFrame) {
        renderer?.show(frame)
        let now = CACurrentMediaTime()
        if now - lastReadout > 0.15 {
            lastReadout = now
            centerDistance = frame.centerDistance
        }
        if buzzes, let nearest = frame.nearestDistance, nearest < buzzDistance {
            // From about once a second at 1.2 m to rapid pulses up close.
            let closeness = max(0, min(1, (nearest - 0.25) / (buzzDistance - 0.25)))
            if now - lastBuzz > Double(0.1 + 0.8 * closeness) {
                lastBuzz = now
                haptics.impactOccurred(intensity: CGFloat(1 - 0.5 * closeness))
            }
        }
    }

    func savePhoto() {
        guard let image = renderer?.snapshot() else {
            show("There's no picture to save yet")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { @Sendable [weak self] access in
            guard access == .authorized || access == .limited else {
                self?.show("Allow Photos access in Settings to save pictures")
                return
            }
            PHPhotoLibrary.shared().performChanges({ @Sendable in
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }, completionHandler: { @Sendable [weak self] saved, _ in
                self?.show(saved ? "Saved to Photos" : "The picture couldn't be saved")
            })
        }
    }

    nonisolated private func show(_ text: String) {
        Task { @MainActor [weak self] in
            withAnimation(.snappy) { self?.notice = text }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self?.notice == text {
                withAnimation(.snappy) { self?.notice = nil }
            }
        }
    }

    /// Feet where people use them, meters elsewhere.
    nonisolated static func format(_ meters: Float) -> String {
        if Locale.current.measurementSystem == .us {
            return String(format: "%.1f ft", meters * 3.28084)
        }
        return String(format: "%.1f m", meters)
    }
}
