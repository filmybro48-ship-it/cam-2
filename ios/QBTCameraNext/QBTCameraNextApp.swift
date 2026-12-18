import SwiftUI
import AVFoundation
import UIKit

@main
struct QBTCameraNextApp: App {
    var body: some Scene {
        WindowGroup { CameraView() }
    }
}

struct CameraView: View {
    @StateObject private var camera = CameraCaptureEngine()
    var body: some View {
        ZStack(alignment: .bottom) {
            CameraPreview(session: camera.session).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(camera.status).font(.footnote).padding(8).background(.black.opacity(0.65)).clipShape(Capsule())
                HStack {
                    Button(camera.isRunning ? "Stop camera" : "Start camera") {
                        camera.isRunning ? camera.stop() : camera.start()
                    }.buttonStyle(.borderedProminent)
                    Button(camera.isStreaming ? "Disconnect" : "Connect to PC") {
                        camera.isStreaming ? camera.disconnect() : camera.connect(host: camera.host, port: 50500)
                    }.buttonStyle(.bordered)
                }
                HStack {
                    TextField("PC IP address", text: $camera.host).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    Text("HEVC • 1080p • 30 fps").font(.caption)
                }
            }.padding().foregroundStyle(.white)
        }.task { camera.requestPermissionAndStart() }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ uiView: PreviewUIView, context: Context) { uiView.previewLayer.session = session }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
