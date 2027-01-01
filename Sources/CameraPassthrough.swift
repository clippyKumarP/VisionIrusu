import AVFoundation
import SwiftUI
import UIKit

/// Renders the rear wide-angle camera into two side-by-side AVSampleBufferDisplayLayers
/// so both eyes receive an aligned passthrough background inside the VR headset.
struct CameraPassthroughView: UIViewRepresentable {
    var isActive: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> StereoCameraHostView {
        let view = StereoCameraHostView()
        context.coordinator.attach(to: view)
        context.coordinator.setActive(isActive)
        return view
    }

    func updateUIView(_ uiView: StereoCameraHostView, context: Context) {
        context.coordinator.attach(to: uiView)
        context.coordinator.setActive(isActive)
    }

    static func dismantleUIView(_ uiView: StereoCameraHostView, coordinator: Coordinator) {
        coordinator.stopAndTearDown()
    }

    final class StereoCameraHostView: UIView {
        let leftLayer = AVSampleBufferDisplayLayer()
        let rightLayer = AVSampleBufferDisplayLayer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            commonInit()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            commonInit()
        }

        private func commonInit() {
            backgroundColor = .black
            isUserInteractionEnabled = false

            for displayLayer in [leftLayer, rightLayer] {
                displayLayer.videoGravity = .resizeAspectFill
                displayLayer.backgroundColor = UIColor.black.cgColor
                displayLayer.masksToBounds = true
                layer.addSublayer(displayLayer)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let halfWidth = bounds.width / 2.0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            leftLayer.frame = CGRect(x: 0, y: 0, width: halfWidth, height: bounds.height)
            rightLayer.frame = CGRect(x: halfWidth, y: 0, width: halfWidth, height: bounds.height)
            CATransaction.commit()
        }
    }

    final class Coordinator: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.visionirusu.camera.session", qos: .userInitiated)
        private let videoOutputQueue = DispatchQueue(label: "com.visionirusu.camera.output", qos: .userInteractive)

        private weak var hostView: StereoCameraHostView?
        private var isConfigured = false
        private var isRunningDesired = false

        func attach(to view: StereoCameraHostView) {
            hostView = view
        }

        func setActive(_ active: Bool) {
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.isRunningDesired = active

                if active {
                    self.startIfAuthorized()
                } else if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
        }

        func stopAndTearDown() {
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.isRunningDesired = false
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
        }

        private func startIfAuthorized() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configureSessionIfNeeded()
                if isRunningDesired && isConfigured && !session.isRunning {
                    session.startRunning()
                }
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    guard let self = self, granted else { return }
                    self.sessionQueue.async {
                        self.configureSessionIfNeeded()
                        if self.isRunningDesired && self.isConfigured && !self.session.isRunning {
                            self.session.startRunning()
                        }
                    }
                }
            default:
                break
            }
        }

        private func configureSessionIfNeeded() {
            guard !isConfigured else { return }

            session.beginConfiguration()
            session.sessionPreset = .hd1280x720

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                session.commitConfiguration()
                return
            }
            session.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            output.setSampleBufferDelegate(self, queue: videoOutputQueue)

            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                return
            }
            session.addOutput(output)

            if let connection = output.connection(with: .video) {
                if connection.isVideoMirroringSupported {
                    connection.isVideoMirrored = false
                }
                // Lock capture orientation to UIInterfaceOrientation.landscapeLeft (rear camera = 180°)
                // so head tilting never flips the VR passthrough sideways.
                if #available(iOS 17.0, *) {
                    if connection.isVideoRotationAngleSupported(180) {
                        connection.videoRotationAngle = 180
                    }
                } else {
                    if connection.isVideoOrientationSupported {
                        connection.videoOrientation = .landscapeLeft
                    }
                }
            }

            session.commitConfiguration()
            isConfigured = true
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard let hostView = hostView else { return }
            enqueue(sampleBuffer, on: hostView.leftLayer)
            enqueue(sampleBuffer, on: hostView.rightLayer)
        }

        private func enqueue(_ sampleBuffer: CMSampleBuffer, on layer: AVSampleBufferDisplayLayer) {
            if #available(iOS 17.0, *) {
                let renderer = layer.sampleBufferRenderer
                if renderer.status == .failed {
                    renderer.flush()
                }
                if renderer.isReadyForMoreMediaData {
                    renderer.enqueue(sampleBuffer)
                }
            } else {
                if layer.status == .failed {
                    layer.flush()
                }
                if layer.isReadyForMoreMediaData {
                    layer.enqueue(sampleBuffer)
                }
            }
        }
    }
}
