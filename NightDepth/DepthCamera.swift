import AVFoundation
import simd

/// One synchronized pair of LiDAR depth and camera brightness.
struct DepthFrame {
    let depth: CVPixelBuffer
    let video: CVPixelBuffer?
    /// Focal length and optical center, as fractions of the sensor's width and height.
    let focal: SIMD2<Float>
    let center: SIMD2<Float>
    /// Meters to whatever is under the crosshair, and to the closest thing ahead. Nil when out of range.
    let centerDistance: Float?
    let nearestDistance: Float?
}

/// Runs the LiDAR camera and delivers frames on the main thread.
final class DepthCamera: NSObject {
    enum Status: Equatable {
        case starting
        case running
        case needsPermission
        case noLidar
        case failed(String)
    }

    var onStatus: ((Status) -> Void)?
    var onFrame: ((DepthFrame) -> Void)?

    private let session = AVCaptureSession()
    private let depthOutput = AVCaptureDepthDataOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    private let sessionQueue = DispatchQueue(label: "nightdepth.session")
    private let frameQueue = DispatchQueue(label: "nightdepth.frames", qos: .userInteractive)
    private var isConfigured = false

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.configureAndRun()
                } else {
                    self?.report(.needsPermission)
                }
            }
        default:
            report(.needsPermission)
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func report(_ status: Status) {
        DispatchQueue.main.async { [weak self] in self?.onStatus?(status) }
    }

    private func configureAndRun() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.isConfigured {
                guard let device = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) else {
                    self.report(.noLidar)
                    return
                }
                do {
                    try self.configure(device)
                    self.isConfigured = true
                } catch {
                    self.report(.failed(error.localizedDescription))
                    return
                }
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(self.sessionFailed(_:)),
                    name: .AVCaptureSessionRuntimeError,
                    object: self.session
                )
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.report(self.session.isRunning ? .running : .failed("The camera didn't start."))
        }
    }

    @objc private func sessionFailed(_ note: Notification) {
        // iOS can reset the camera service at any time. Starting again recovers from it.
        sessionQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    private struct SetupError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func configure(_ device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(videoOutput) else {
            throw SetupError(message: "Another app is using the camera.")
        }
        session.addInput(input)

        guard let choice = Self.bestFormat(for: device) else {
            throw SetupError(message: "This LiDAR Scanner has no live depth format the app can use.")
        }
        try device.lockForConfiguration()
        device.activeFormat = choice.video
        device.activeDepthDataFormat = choice.depth
        if device.isLowLightBoostSupported {
            device.automaticallyEnablesLowLightBoostWhenAvailable = true
        }
        device.unlockForConfiguration()

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        session.addOutput(videoOutput)

        guard session.canAddOutput(depthOutput) else {
            throw SetupError(message: "The LiDAR Scanner isn't available right now.")
        }
        // Lets iOS smooth the depth and fill small holes.
        depthOutput.isFilteringEnabled = true
        session.addOutput(depthOutput)

        let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [depthOutput, videoOutput])
        sync.setDelegate(self, queue: frameQueue)
        synchronizer = sync
    }

    /// The sharpest depth that still streams smoothly, paired with the smallest usable video.
    private static func bestFormat(
        for device: AVCaptureDevice
    ) -> (video: AVCaptureDevice.Format, depth: AVCaptureDevice.Format)? {
        var best: (video: AVCaptureDevice.Format, depth: AVCaptureDevice.Format, score: Int)?
        for video in device.formats {
            let size = CMVideoFormatDescriptionGetDimensions(video.formatDescription)
            // The viewfinder is 4:3, which is the sensor's full view.
            guard size.height > 0, size.width >= 640,
                  abs(Float(size.width) / Float(size.height) - 4.0 / 3.0) < 0.02 else { continue }
            for depth in video.supportedDepthDataFormats {
                let type = CMFormatDescriptionGetMediaSubType(depth.formatDescription)
                let isDepth = type == kCVPixelFormatType_DepthFloat16 || type == kCVPixelFormatType_DepthFloat32
                let fps = depth.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0
                guard isDepth, fps >= 24 else { continue }
                let depthWidth = Int(CMVideoFormatDescriptionGetDimensions(depth.formatDescription).width)
                let score = depthWidth * 100_000 - Int(size.width)
                if best == nil || score > best!.score {
                    best = (video, depth, score)
                }
            }
        }
        return best.map { ($0.video, $0.depth) }
    }
}

extension DepthCamera: AVCaptureDataOutputSynchronizerDelegate {
    func dataOutputSynchronizer(
        _ synchronizer: AVCaptureDataOutputSynchronizer,
        didOutput collection: AVCaptureSynchronizedDataCollection
    ) {
        guard let synced = collection.synchronizedData(for: depthOutput) as? AVCaptureSynchronizedDepthData,
              !synced.depthDataWasDropped else { return }

        var depthData = synced.depthData
        if depthData.depthDataType != kCVPixelFormatType_DepthFloat16 {
            depthData = depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat16)
        }

        var video: CVPixelBuffer?
        if let sample = collection.synchronizedData(for: videoOutput) as? AVCaptureSynchronizedSampleBufferData,
           !sample.sampleBufferWasDropped {
            video = CMSampleBufferGetImageBuffer(sample.sampleBuffer)
        }

        // Typical values for the main camera, used only if calibration is missing.
        var focal = SIMD2<Float>(0.75, 1.0)
        var center = SIMD2<Float>(0.5, 0.5)
        if let calibration = depthData.cameraCalibrationData {
            let matrix = calibration.intrinsicMatrix
            let size = calibration.intrinsicMatrixReferenceDimensions
            let width = Float(size.width), height = Float(size.height)
            if width > 0, height > 0, matrix.columns.0.x > 0 {
                focal = SIMD2(matrix.columns.0.x / width, matrix.columns.1.y / height)
                center = SIMD2(matrix.columns.2.x / width, matrix.columns.2.y / height)
            }
        }

        let distances = Self.measure(depthData.depthDataMap)
        let frame = DepthFrame(
            depth: depthData.depthDataMap,
            video: video,
            focal: focal,
            center: center,
            centerDistance: distances.center,
            nearestDistance: distances.nearest
        )
        DispatchQueue.main.async { [weak self] in self?.onFrame?(frame) }
    }

    /// Median distance under the crosshair, and a near-minimum over the middle of the view.
    private static func measure(_ buffer: CVPixelBuffer) -> (center: Float?, nearest: Float?) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return (nil, nil) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)

        func collect(halfWidth: Int, halfHeight: Int, step: Int) -> [Float] {
            var values: [Float] = []
            for y in stride(from: height / 2 - halfHeight, through: height / 2 + halfHeight, by: step)
            where y >= 0 && y < height {
                let row = (base + y * rowBytes).assumingMemoryBound(to: Float16.self)
                for x in stride(from: width / 2 - halfWidth, through: width / 2 + halfWidth, by: step)
                where x >= 0 && x < width {
                    let value = Float(row[x])
                    if value.isFinite && value > 0.05 { values.append(value) }
                }
            }
            return values.sorted()
        }

        let middle = collect(halfWidth: 4, halfHeight: 4, step: 1)
        let ahead = collect(halfWidth: width / 6, halfHeight: height / 6, step: 4)
        return (
            middle.count >= 20 ? middle[middle.count / 2] : nil,
            // The 5th percentile ignores stray points.
            ahead.count >= 40 ? ahead[ahead.count / 20] : nil
        )
    }
}
