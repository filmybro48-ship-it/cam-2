import Foundation
import Combine
import AVFoundation
import VideoToolbox
import Network
import UIKit

final class CameraCaptureEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published var status = "Waiting for camera permission"
    @Published var isRunning = false
    @Published var isStreaming = false
    @Published var host = "192.168.1.100"

    private let queue = DispatchQueue(label: "qbt.camera.capture")
    private let encoderQueue = DispatchQueue(label: "qbt.camera.encoder")
    private var compression: VTCompressionSession?
    private var connection: NWConnection?
    private var sequence: UInt32 = 0
    private var frameCount = 0
    private var lastStats = CACurrentMediaTime()

    func requestPermissionAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                if granted { self.start() } else { self.status = "Camera permission denied" }
            }
        }
    }

    func start() {
        queue.async {
            guard !self.session.isRunning else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .hd1920x1080
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.status = "Unable to configure camera" }
                return
            }
            self.session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: self.encoderQueue)
            guard self.session.canAddOutput(output) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.status = "Unable to add video output" }
                return
            }
            self.session.addOutput(output)
            if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            self.session.commitConfiguration()
            self.session.startRunning()
            DispatchQueue.main.async { self.isRunning = true; self.status = "Camera running • waiting for PC" }
        }
    }

    func stop() {
        queue.async {
            self.session.stopRunning()
            self.compression.map { VTCompressionSessionCompleteFrames($0, untilPresentationTimeStamp: .invalid); VTCompressionSessionInvalidate($0) }
            self.compression = nil
            DispatchQueue.main.async { self.isRunning = false; self.status = "Camera stopped" }
        }
    }

    func connect(host: String, port: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .ready: self?.isStreaming = true; self?.status = "Connected • HEVC stream starting"
                case .failed(let error): self?.isStreaming = false; self?.status = "Connection failed: \(error)"
                case .cancelled: self?.isStreaming = false
                default: break
                }
            }
        }
        conn.start(queue: queue)
    }

    func disconnect() {
        connection?.cancel()
        connection = nil
        DispatchQueue.main.async { self.isStreaming = false; self.status = "Disconnected" }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isStreaming, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if compression == nil { createEncoder(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image)) }
        guard let compression else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        VTCompressionSessionEncodeFrame(compression, imageBuffer: image, presentationTimeStamp: pts, duration: .invalid, frameProperties: nil, sourceFrameRefcon: nil, infoFlagsOut: nil)
        frameCount += 1
        let now = CACurrentMediaTime()
        if now - lastStats >= 1 {
            let fps = frameCount
            frameCount = 0; lastStats = now
            DispatchQueue.main.async { self.status = "Streaming HEVC • approx. \(fps) fps" }
        }
    }

    private func createEncoder(width: Int, height: Int) {
        let callback: VTCompressionOutputCallback = { refcon, _, status, _, sample in
            guard status == noErr, let sample, let refcon else { return }
            Unmanaged<CameraCaptureEngine>.fromOpaque(refcon).takeUnretainedValue().handleEncoded(sample)
        }
        let result = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: callback, refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &compression)
        guard result == noErr, let compression else {
            DispatchQueue.main.async { self.status = "HEVC encoder unavailable on this device/format" }
            return
        }
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_AverageBitRate, value: 12_000_000 as CFNumber)
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 30 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(compression)
    }

    private func handleEncoded(_ sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == kCMBlockBufferNoErr, let pointer else { return }
        let payload = Data(bytes: pointer, count: length)
        var packet = Data([0x51,0x42,0x54,0x4e,1,2,0,0])
        packet.appendLE(UInt32(payload.count))
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        packet.appendLE(UInt64(max(0, pts.seconds * 1_000_000)))
        packet.appendLE(sequence)
        sequence &+= 1
        packet.append(payload)
        connection?.send(content: packet, completion: .contentProcessed { _ in })
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
