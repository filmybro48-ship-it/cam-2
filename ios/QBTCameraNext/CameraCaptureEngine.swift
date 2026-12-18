import Foundation
import SwiftUI
import Combine
import AVFoundation
import VideoToolbox
import Network
import UIKit
import CoreMedia
import CoreImage
import Darwin

final class CameraCaptureEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Resolution: String, CaseIterable { case uhd4k = "4K", qhd = "2K", fullHD = "1080p" }
    enum Codec: String, CaseIterable { case hevc = "H.265 / HEVC", h264 = "H.264" }
    enum Blur: String, CaseIterable { case off = "Off", cinematic = "Apple Cinematic" }

    let session = AVCaptureSession()
    @Published var status = "Starting camera…"
    @Published var isRunning = false
    @Published var resolution: Resolution = .uhd4k
    @Published var codec: Codec = .hevc
    @Published var blur: Blur = .off
    @Published var fps60 = true
    @Published var zoomLabel = "1×"
    @Published var actualFPS = 0
    @Published var streamAddress = "Waiting for network"

    private let captureQueue = DispatchQueue(label: "qbt.capture.queue")
    private let encoderQueue = DispatchQueue(label: "qbt.encoder.queue")
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var output: AVCaptureVideoDataOutput?
    private var input: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?
    private var listener: NWListener?
    private var peer: NWConnection?
    private var compression: VTCompressionSession?
    private var configSent = false
    private var sequence: UInt32 = 0
    private var frameCount = 0
    private var lastFPS = CACurrentMediaTime()
    private var configuredWidth = 0
    private var configuredHeight = 0
    private var outputWidth = 3840
    private var outputHeight = 2160

    func requestPermissionAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            DispatchQueue.main.async {
                guard granted else { self.status = "Camera permission denied"; return }
                self.start()
            }
        }
    }

    func start() {
        captureQueue.async {
            guard !self.session.isRunning else { return }
            self.configureCapture()
            self.startListener()
            self.session.startRunning()
            DispatchQueue.main.async { self.isRunning = true }
        }
    }

    func stop() {
        captureQueue.async {
            self.session.stopRunning()
            self.invalidateEncoder()
            self.listener?.cancel()
            self.listener = nil
            self.peer?.cancel()
            self.peer = nil
            DispatchQueue.main.async { self.isRunning = false; self.status = "Camera stopped" }
        }
    }

    func setResolution(_ value: Resolution) { resolution = value; restartCapture() }
    func setCodec(_ value: Codec) { codec = value; restartCapture() }
    func setFrameRate60(_ value: Bool) { fps60 = value; restartCapture() }
    func setBlur(_ value: Blur) { blur = value; restartCapture() }

    private func restartCapture() {
        captureQueue.async {
            guard self.session.isRunning else { return }
            self.session.stopRunning()
            self.invalidateEncoder()
            self.configureCapture()
            self.session.startRunning()
        }
    }

    private func invalidateEncoder() {
        if let compression {
            VTCompressionSessionCompleteFrames(compression, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(compression)
        }
        compression = nil
        configSent = false
        sequence = 0
    }

    private func configureCapture() {
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        session.sessionPreset = .inputPriority

        let position: AVCaptureDevice.Position = .back
        var chosen: AVCaptureDevice?
        if blur == .cinematic, #available(iOS 26.0, *) {
            chosen = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: position)
        }
        if chosen == nil {
            chosen = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: position)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
        }
        guard let camera = chosen, let cameraInput = try? AVCaptureDeviceInput(device: camera), session.canAddInput(cameraInput) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.status = "Unable to configure iPhone camera" }
            return
        }
        do { try camera.lockForConfiguration() } catch {
            session.commitConfiguration()
            DispatchQueue.main.async { self.status = "Camera configuration locked: \(error.localizedDescription)" }
            return
        }

        let target = targetDimensions()
        let wants60 = fps60 && blur == .off
        let candidates = camera.formats.filter { format in
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let sizeOK = Int(d.width) >= target.width && Int(d.height) >= target.height
            let rateOK = format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= (wants60 ? 60 : 30) }
            if blur == .cinematic {
                if #available(iOS 26.0, *) { return sizeOK && rateOK && format.isCinematicVideoCaptureSupported }
                return false
            }
            return sizeOK && rateOK
        }
        let selected = candidates.min { a, b in
            let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
            let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            let areaA = Int(da.width) * Int(da.height)
            let areaB = Int(db.width) * Int(db.height)
            return areaA < areaB
        }

        guard let format = selected else {
            camera.unlockForConfiguration()
            session.commitConfiguration()
            DispatchQueue.main.async { self.status = "Requested format is not supported by this lens" }
            return
        }
        camera.activeFormat = format
        let rate: Double = wants60 ? 60 : 30
        camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(rate))
        camera.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(rate))
        let maxZoom = camera.activeFormat.videoMaxZoomFactor
        camera.videoZoomFactor = min(max(camera.videoZoomFactor, camera.minAvailableVideoZoomFactor), maxZoom)
        camera.unlockForConfiguration()

        session.addInput(cameraInput)
        input = cameraInput
        device = camera
        if blur == .cinematic, #available(iOS 26.0, *) {
            if cameraInput.isCinematicVideoCaptureSupported {
                cameraInput.isCinematicVideoCaptureEnabled = true
            } else {
                DispatchQueue.main.async { self.status = "Apple Cinematic is not supported by the selected camera format" }
            }
        }

        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: encoderQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
            if let connection = videoOutput.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            output = videoOutput
        }
        outputWidth = target.width
        outputHeight = target.height
        configuredWidth = target.width
        configuredHeight = target.height
        session.commitConfiguration()

        let actualMode = blur == .cinematic ? "Apple Cinematic • 30 FPS maximum" : "\(resolution.rawValue) • target \(Int(rate)) FPS"
        DispatchQueue.main.async { self.status = "\(actualMode) • \(self.codec.rawValue) • waiting for PC" }
    }

    private func targetDimensions() -> (width: Int, height: Int) {
        switch resolution {
        case .uhd4k: return (3840, 2160)
        case .qhd: return (2560, 1440)
        case .fullHD: return (1920, 1080)
        }
    }

    func setZoom(_ factor: CGFloat, label: String) {
        captureQueue.async {
            guard let camera = self.device else { return }
            do {
                try camera.lockForConfiguration()
                camera.videoZoomFactor = min(max(factor, camera.minAvailableVideoZoomFactor), camera.activeFormat.videoMaxZoomFactor)
                camera.unlockForConfiguration()
                DispatchQueue.main.async { self.zoomLabel = label }
            } catch {
                DispatchQueue.main.async { self.status = "Zoom unavailable: \(error.localizedDescription)" }
            }
        }
    }

    private func startListener() {
        do {
            let nwListener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: 9979)!)
            nwListener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                self.peer?.cancel()
                self.peer = connection
                connection.stateUpdateHandler = { state in
                    DispatchQueue.main.async {
                        if case .ready = state {
                            self.status = "PC connected • preparing stream"
                            self.streamAddress = "TCP 9979"
                        } else if case .failed(let error) = state {
                            self.status = "PC connection failed: \(error.localizedDescription)"
                        }
                    }
                }
                connection.start(queue: self.captureQueue)
                self.sendPacket(type: 1, pts: 0, payload: Data("{\"name\":\"QBT Camera\",\"protocol\":\"OBSC\",\"version\":1}".utf8))
            }
            nwListener.stateUpdateHandler = { state in
                if case .failed(let error) = state {
                    DispatchQueue.main.async { self.status = "Network listener failed: \(error.localizedDescription)" }
                }
            }
            nwListener.start(queue: captureQueue)
            listener = nwListener
            let ip = self.localWiFiAddress() ?? "Check iPhone Wi-Fi settings"
            DispatchQueue.main.async { self.streamAddress = "\(ip):9979"; self.status = "Camera ready • run qbt_receiver.exe \(ip)" }
        } catch {
            DispatchQueue.main.async { self.status = "Could not start PC listener: \(error.localizedDescription)" }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard peer != nil, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if compression == nil { createEncoder(width: outputWidth, height: outputHeight) }
        guard let compression else { return }
        var encodedBuffer = pixelBuffer
        if CVPixelBufferGetWidth(pixelBuffer) != outputWidth || CVPixelBufferGetHeight(pixelBuffer) != outputHeight {
            guard let pool = VTCompressionSessionGetPixelBufferPool(compression) else { return }
            var scaledBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &scaledBuffer) == kCVReturnSuccess,
                  let scaledBuffer else { return }
            ciContext.render(CIImage(cvPixelBuffer: pixelBuffer), to: scaledBuffer,
                             bounds: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight),
                             colorSpace: CGColorSpaceCreateDeviceRGB())
            encodedBuffer = scaledBuffer
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        VTCompressionSessionEncodeFrame(compression, imageBuffer: encodedBuffer, presentationTimeStamp: pts, duration: .invalid, frameProperties: nil, sourceFrameRefcon: nil, infoFlagsOut: nil)
        frameCount += 1
        let now = CACurrentMediaTime()
        if now - lastFPS >= 1 {
            let count = frameCount
            frameCount = 0
            lastFPS = now
            DispatchQueue.main.async { self.actualFPS = count }
        }
    }

    private func createEncoder(width: Int, height: Int) {
        let codecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let callback: VTCompressionOutputCallback = { refcon, _, status, _, sample in
            guard status == noErr, let sample, let refcon else { return }
            Unmanaged<CameraCaptureEngine>.fromOpaque(refcon).takeUnretainedValue().handleEncoded(sample)
        }
        let result = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height), codecType: codecType, encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: callback, refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &compression)
        guard result == noErr, let compression else {
            DispatchQueue.main.async { self.status = "\(self.codec.rawValue) encoder unavailable for \(width)x\(height); no silent fallback applied" }
            return
        }
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: blur == .cinematic ? 30 : (fps60 ? 60 : 30)))
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: width >= 3840 ? 45_000_000 : 22_000_000))
        VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps60 ? 60 : 30))
        if codec == .hevc {
            VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        } else {
            VTSessionSetProperty(compression, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        }
        let prep = VTCompressionSessionPrepareToEncodeFrames(compression)
        guard prep == noErr else {
            VTCompressionSessionInvalidate(compression)
            self.compression = nil
            DispatchQueue.main.async { self.status = "Encoder preparation failed: \(prep)" }
            return
        }
        configuredWidth = width
        configuredHeight = height
        sendConfig()
    }

    private func sendConfig() {
        guard !configSent else { return }
        configSent = true
        let fps = blur == .cinematic ? 30 : (fps60 ? 60 : 30)
        let config: [String: Any] = ["codec": codec == .hevc ? "hevc" : "h264", "width": configuredWidth, "height": configuredHeight, "fps": fps, "name": "QBT Camera"]
        guard let data = try? JSONSerialization.data(withJSONObject: config) else { return }
        sendPacket(type: 2, pts: 0, payload: data)
    }

    private func handleEncoded(_ sample: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == kCMBlockBufferNoErr, let pointer else { return }
        let raw = Data(bytes: pointer, count: length)
        let format = CMSampleBufferGetFormatDescription(sample)
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        let isKey = (attachments?.first as? [CFString: Any])?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        var annexB = Data()
        if isKey, let format { annexB.append(contentsOf: parameterSets(format)) }
        var offset = 0
        while offset + 4 <= raw.count {
            let nalLength = Int(raw[offset]) << 24 | Int(raw[offset + 1]) << 16 | Int(raw[offset + 2]) << 8 | Int(raw[offset + 3])
            offset += 4
            guard nalLength > 0, offset + nalLength <= raw.count else { break }
            annexB.append(contentsOf: [0, 0, 0, 1])
            annexB.append(raw[offset..<(offset + nalLength)])
            offset += nalLength
        }
        guard !annexB.isEmpty else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        sendPacket(type: 3, pts: UInt64(max(0, pts.seconds * 1_000_000)), payload: annexB)
    }

    private func parameterSets(_ format: CMFormatDescription) -> Data {
        var result = Data()
        var count = 0
        var nalHeaderLength: Int32 = 0
        if codec == .hevc {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalHeaderLength)
            if status == noErr, count > 0 {
                for index in 0..<count {
                    var p: UnsafePointer<UInt8>?
                    var n = 0
                    if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &p, parameterSetSizeOut: &n, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p {
                        result.append(contentsOf: [0, 0, 0, 1])
                        result.append(p, count: n)
                    }
                }
            }
        } else {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalHeaderLength)
            if status == noErr, count > 0 {
                for index in 0..<count {
                    var p: UnsafePointer<UInt8>?
                    var n = 0
                    if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &p, parameterSetSizeOut: &n, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p {
                        result.append(contentsOf: [0, 0, 0, 1])
                        result.append(p, count: n)
                    }
                }
            }
        }
        return result
    }

    private func sendPacket(type: UInt8, pts: UInt64, payload: Data) {
        guard let peer else { return }
        var packet = Data([0x4f, 0x42, 0x53, 0x43, 1, type, 0, 0])
        var timestamp = pts.bigEndian
        var size = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &timestamp) { packet.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { packet.append(contentsOf: $0) }
        packet.append(payload)
        peer.send(content: packet, completion: .contentProcessed { [weak self] error in
            if let error { DispatchQueue.main.async { self?.status = "Stream send error: \(error.localizedDescription)" } }
        })
    }

    private func localWiFiAddress() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let head = first else { return nil }
        defer { freeifaddrs(head) }
        var current: UnsafeMutablePointer<ifaddrs>? = head
        while let item = current?.pointee {
            if String(cString: item.ifa_name) == "en0",
               let address = item.ifa_addr,
               address.pointee.sa_family == sa_family_t(AF_INET) {
                var ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                    return String(cString: buffer)
                }
            }
            current = item.ifa_next
        }
        return nil
    }
}

struct QBTCameraNextApp: App {
    var body: some Scene { WindowGroup { CameraView() } }
}

struct CameraView: View {
    @StateObject private var camera = CameraCaptureEngine()

    var body: some View {
        ZStack(alignment: .bottom) {
            CameraPreview(session: camera.session).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 12) {
                    Text("QBT CAMERA").font(.headline).bold()
                    Text(camera.status).font(.footnote).multilineTextAlignment(.center)
                    Text("PC connection: \(camera.streamAddress)").font(.caption)
                    HStack {
                        settingPicker("Resolution", selection: $camera.resolution, values: CameraCaptureEngine.Resolution.allCases) { camera.setResolution($0) }
                        settingPicker("Codec", selection: $camera.codec, values: CameraCaptureEngine.Codec.allCases) { camera.setCodec($0) }
                    }
                    HStack {
                        Button("30 FPS") { camera.setFrameRate60(false) }.buttonStyle(.bordered).tint(camera.fps60 ? .gray : .blue)
                        Button("60 FPS") { camera.setFrameRate60(true) }.buttonStyle(.bordered).tint(camera.fps60 ? .blue : .gray)
                        Text("Actual: \(camera.actualFPS) FPS").font(.caption.monospacedDigit())
                    }
                    HStack {
                        Button("Blur Off") { camera.setBlur(.off) }.buttonStyle(.bordered).tint(camera.blur == .off ? .blue : .gray)
                        Button("Apple Cinematic") { camera.setBlur(.cinematic) }.buttonStyle(.bordered).tint(camera.blur == .cinematic ? .blue : .gray)
                    }
                    HStack {
                        Button("0.5×") { camera.setZoom(0.5, label: "0.5×") }.buttonStyle(.bordered)
                        Button("1×") { camera.setZoom(1, label: "1×") }.buttonStyle(.bordered)
                        Button("2×") { camera.setZoom(2, label: "2×") }.buttonStyle(.bordered)
                        Button("3×") { camera.setZoom(3, label: "3×") }.buttonStyle(.bordered)
                        Button("4×") { camera.setZoom(4, label: "4×") }.buttonStyle(.bordered)
                    }
                    Text("Zoom: \(camera.zoomLabel) • Zoom remains available in blur mode").font(.caption)
                    Button(camera.isRunning ? "Stop Camera" : "Start Camera") {
                        camera.isRunning ? camera.stop() : camera.requestPermissionAndStart()
                    }.buttonStyle(.borderedProminent)
                }
                .padding(16)
                .foregroundStyle(.white)
                .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 18))
                .padding()
            }
        }
        .task { camera.requestPermissionAndStart() }
    }

    private func settingPicker<T: Hashable & RawRepresentable>(_ title: String, selection: Binding<T>, values: [T], changed: @escaping (T) -> Void) -> some View where T.RawValue == String {
        Menu {
            ForEach(values, id: \.self) { value in Button(value.rawValue) { selection.wrappedValue = value; changed(value) } }
        } label: {
            VStack { Text(title).font(.caption2); Text(selection.wrappedValue.rawValue).font(.caption).bold() }
                .padding(8).background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: PreviewUIView, context: Context) { uiView.previewLayer.session = session }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
