import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// The camera behind evidence photos: one small, low-quality frame from the chosen camera, on its own queue, with a
/// short timeout. The session runs only for the moment of the photo, so the camera light flashes briefly.
final class Camera: PhotoCapturing {
    static let width: CGFloat = 320
    static let quality = 0.5
    static let timeout: TimeInterval = 6
    /// The first frames of a cold camera are dark; take one after this.
    static let warmUp: TimeInterval = 0.8

    struct Choice: Identifiable, Hashable {
        let id: String
        let name: String
    }

    /// Built-in, external (USB) and Continuity Camera iPhones: every camera AVFoundation offers.
    static func available() -> [Choice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified)
            .devices.filter(\.isConnected).map { Choice(id: $0.uniqueID, name: $0.localizedName) }
    }

    static var defaultID: String? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
            .devices.first?.uniqueID
    }

    static var authorised: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    /// Asks macOS once (the system prompt); later calls return the stored answer. `done` runs on the main thread.
    static func requestAccess(_ done: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { done(ok) } }
    }

    /// The uniqueID of the camera to use: the saved choice, else the built-in one.
    let deviceID: String?
    let savedName: String?
    private let queue = DispatchQueue(label: "com.dinidh.lightwrite.camera")

    init(deviceID: String?, savedName: String?) {
        self.deviceID = deviceID
        self.savedName = savedName
    }

    /// `done` runs once, on the main thread, within about `timeout` seconds whatever the camera does.
    func capture(_ done: @escaping (CaptureResult) -> Void) {
        let label = savedName ?? deviceID ?? "built-in camera"
        guard Self.authorised else {
            done(.skipped(reason: "camera access denied", camera: label))
            return
        }
        guard let deviceID, let device = AVCaptureDevice(uniqueID: deviceID), device.isConnected else {
            done(.skipped(reason: "no camera available", camera: label))
            return
        }
        let grab = FrameGrab(device: device, queue: queue, done: done)
        grab.start()
    }
}

/// One capture: a session, a video output, the first frame after warm-up, then everything torn down.
private final class FrameGrab: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let device: AVCaptureDevice
    private let queue: DispatchQueue
    private var done: ((CaptureResult) -> Void)?
    private let lock = NSLock()
    private let session = AVCaptureSession()
    private var started = Date.distantFuture
    /// Holds itself until finished: nothing else keeps a capture alive.
    private var keepAlive: FrameGrab?

    init(device: AVCaptureDevice, queue: DispatchQueue, done: @escaping (CaptureResult) -> Void) {
        self.device = device
        self.queue = queue
        self.done = done
    }

    func start() {
        keepAlive = self
        // The timeout runs off the capture queue, so a camera that hangs in startRunning cannot hold it up.
        DispatchQueue.global().asyncAfter(deadline: .now() + Camera.timeout) { [self] in
            finish(.skipped(reason: "camera did not answer", camera: device.localizedName))
        }
        queue.async { [self] in
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                finish(.skipped(reason: "no camera available", camera: device.localizedName))
                return
            }
            session.beginConfiguration()
            session.sessionPreset = session.canSetSessionPreset(.medium) ? .medium : .low
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                finish(.skipped(reason: "no camera available", camera: device.localizedName))
                return
            }
            session.addOutput(output)
            session.commitConfiguration()
            started = Date()
            session.startRunning()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        let waiting = done != nil
        lock.unlock()
        guard waiting, Date().timeIntervalSince(started) >= Camera.warmUp,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let jpeg = Self.jpeg(CIImage(cvPixelBuffer: pixels)) {
            finish(.jpeg(jpeg, camera: device.localizedName))
        } else {
            finish(.skipped(reason: "photo could not be encoded", camera: device.localizedName))
        }
    }

    private func finish(_ result: CaptureResult) {
        lock.lock()
        let callback = done
        done = nil
        lock.unlock()
        guard let callback else { return }
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            for output in session.outputs { session.removeOutput(output) }
            for input in session.inputs { session.removeInput(input) }
            keepAlive = nil
        }
        DispatchQueue.main.async { callback(result) }
    }

    private static let context = CIContext()

    static func jpeg(_ image: CIImage) -> Data? {
        let scale = Camera.width / max(image.extent.width, 1)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(small, from: small.extent) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: Camera.quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
