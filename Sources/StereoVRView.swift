import SceneKit
import SwiftUI
import UIKit
import simd

/// Dual side-by-side SceneKit views sharing one 3D scene and one floating virtual monitor.
struct StereoVRView: UIViewRepresentable {
    var headTracker: HeadTracker
    var streamLoader: MJPEGStreamLoader
    var ipdMillimeters: Double
    var screenDistance: Double
    var screenScale: Double
    var isCurved: Bool
    var isStreaming: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(headTracker: headTracker, streamLoader: streamLoader)
    }

    func makeUIView(context: Context) -> StereoContainerView {
        let container = StereoContainerView()
        context.coordinator.attach(to: container)
        context.coordinator.updateSettings(
            ipdMillimeters: ipdMillimeters,
            screenDistance: screenDistance,
            screenScale: screenScale,
            isCurved: isCurved,
            isStreaming: isStreaming
        )
        return container
    }

    func updateUIView(_ uiView: StereoContainerView, context: Context) {
        context.coordinator.updateSettings(
            ipdMillimeters: ipdMillimeters,
            screenDistance: screenDistance,
            screenScale: screenScale,
            isCurved: isCurved,
            isStreaming: isStreaming
        )
    }

    static func dismantleUIView(_ uiView: StereoContainerView, coordinator: Coordinator) {
        uiView.leftView.delegate = nil
        uiView.leftView.isPlaying = false
        uiView.rightView.isPlaying = false
    }

    // MARK: - Container Holding Dual Side-by-Side SCNViews

    final class StereoContainerView: UIView {
        let leftView = SCNView(frame: .zero)
        let rightView = SCNView(frame: .zero)
        private let dividerView = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            setupViews()
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setupViews()
        }

        private func setupViews() {
            backgroundColor = .clear
            isOpaque = false

            for view in [leftView, rightView] {
                view.backgroundColor = .clear
                view.isOpaque = false
                view.rendersContinuously = true
                view.isPlaying = true
                view.preferredFramesPerSecond = 60
                view.antialiasingMode = .multisampling2X
                view.autoenablesDefaultLighting = false
                view.allowsCameraControl = false
                view.showsStatistics = false
                view.isUserInteractionEnabled = false
                addSubview(view)
            }

            dividerView.backgroundColor = UIColor.black.withAlphaComponent(0.85)
            dividerView.isUserInteractionEnabled = false
            addSubview(dividerView)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let halfWidth = bounds.width / 2.0
            leftView.frame = CGRect(x: 0, y: 0, width: halfWidth, height: bounds.height)
            rightView.frame = CGRect(x: halfWidth, y: 0, width: halfWidth, height: bounds.height)
            dividerView.frame = CGRect(x: halfWidth - 0.5, y: 0, width: 1.0, height: bounds.height)
        }
    }

    // MARK: - Scene Coordinator & Render Loop

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        private struct RenderSettings {
            var ipdMeters: Float = 0.063
            var screenDistance: Float = 2.5
            var screenScale: Float = 1.0
            var isCurved: Bool = true
            var isStreaming: Bool = false
        }

        private let headTracker: HeadTracker
        private let streamLoader: MJPEGStreamLoader
        private let settingsLock = NSLock()
        private var pendingSettings = RenderSettings()

        private let scene = SCNScene()
        private let headNode = SCNNode()
        private let leftCameraNode = SCNNode()
        private let rightCameraNode = SCNNode()
        private let monitorAnchorNode = SCNNode()
        private let monitorNode = SCNNode()
        private let screenNode = SCNNode()
        private let bezelNode = SCNNode()
        private let grabBarNode = SCNNode()

        private let screenMaterial = SCNMaterial()
        private let bezelMaterial = SCNMaterial()
        private let grabBarMaterial = SCNMaterial()
        private let calibrationImage: UIImage

        private var lastAppliedDistance: Float = -1
        private var lastAppliedScale: Float = -1
        private var lastAppliedCurved: Bool = true
        private var lastAppliedAspect: Float = -1
        private var currentAspect: Float = 16.0 / 9.0
        private var lastFrameID: UInt64 = 0
        private var showingCalibrationGrid = true

        private static let baseMonitorWidth: Float = 2.4
        private static let defaultAspect: Float = 16.0 / 9.0

        init(headTracker: HeadTracker, streamLoader: MJPEGStreamLoader) {
            self.headTracker = headTracker
            self.streamLoader = streamLoader
            self.calibrationImage = CalibrationGridGenerator.makeImage(size: CGSize(width: 1920, height: 1080))
            super.init()
            buildScene()
        }

        func attach(to container: StereoContainerView) {
            container.leftView.scene = scene
            container.rightView.scene = scene
            container.leftView.pointOfView = leftCameraNode
            container.rightView.pointOfView = rightCameraNode
            container.leftView.delegate = self
        }

        func updateSettings(
            ipdMillimeters: Double,
            screenDistance: Double,
            screenScale: Double,
            isCurved: Bool,
            isStreaming: Bool
        ) {
            settingsLock.lock()
            pendingSettings = RenderSettings(
                ipdMeters: Float(ipdMillimeters / 1000.0),
                screenDistance: Float(screenDistance),
                screenScale: Float(screenScale),
                isCurved: isCurved,
                isStreaming: isStreaming
            )
            settingsLock.unlock()
        }

        private func buildScene() {
            scene.background.contents = UIColor.clear

            // Stereo cameras mounted inside headNode
            headNode.position = SCNVector3Zero
            scene.rootNode.addChildNode(headNode)

            for cameraNode in [leftCameraNode, rightCameraNode] {
                let camera = SCNCamera()
                camera.fieldOfView = 70.0
                camera.projectionDirection = .vertical
                camera.zNear = 0.05
                camera.zFar = 100.0
                cameraNode.camera = camera
                headNode.addChildNode(cameraNode)
            }
            leftCameraNode.position = SCNVector3(-0.0315, 0, 0)
            rightCameraNode.position = SCNVector3(0.0315, 0, 0)

            // Monitor anchor pivots around origin so reclining users stay gravity-aligned
            scene.rootNode.addChildNode(monitorAnchorNode)
            monitorAnchorNode.addChildNode(monitorNode)

            // Screen surface (unlit constant shader for accurate brightness & color)
            screenMaterial.lightingModel = .constant
            screenMaterial.diffuse.contents = calibrationImage
            screenMaterial.diffuse.minificationFilter = .linear
            screenMaterial.diffuse.magnificationFilter = .linear
            screenMaterial.diffuse.mipFilter = .linear
            screenMaterial.isDoubleSided = false

            // Vision Pro-style dark frosted bezel behind the floating monitor
            bezelMaterial.lightingModel = .constant
            bezelMaterial.diffuse.contents = UIColor(white: 0.07, alpha: 0.78)
            bezelMaterial.isDoubleSided = false

            // Subtle bottom spatial window grab bar
            grabBarMaterial.lightingModel = .constant
            grabBarMaterial.diffuse.contents = UIColor(white: 1.0, alpha: 0.42)
            let bar = SCNBox(width: 0.42, height: 0.016, length: 0.012, chamferRadius: 0.008)
            bar.materials = [grabBarMaterial]
            grabBarNode.geometry = bar

            monitorNode.addChildNode(bezelNode)
            monitorNode.addChildNode(screenNode)
            monitorNode.addChildNode(grabBarNode)

            rebuildMonitorGeometry(
                distance: 2.5,
                scale: 1.0,
                isCurved: true,
                aspect: Self.defaultAspect
            )
        }

        // MARK: - SCNSceneRendererDelegate

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            // 1. Apply 60Hz+ CoreMotion head tracking pose
            let pose = headTracker.currentPose()
            headNode.simdOrientation = pose.orientation
            monitorAnchorNode.eulerAngles = SCNVector3(pose.monitorPitch, 0, 0)

            // 2. Read latest UI settings snapshot
            settingsLock.lock()
            let settings = pendingSettings
            settingsLock.unlock()

            let halfIPD = settings.ipdMeters * 0.5
            leftCameraNode.position = SCNVector3(-halfIPD, 0, 0)
            rightCameraNode.position = SCNVector3(halfIPD, 0, 0)
            monitorNode.position = SCNVector3(0, 0, -settings.screenDistance)

            // 3. Pull latest MJPEG frame or fall back cleanly to the calibration test grid
            if settings.isStreaming {
                if let frame = streamLoader.latestFrame(after: lastFrameID) {
                    lastFrameID = frame.frameID
                    screenMaterial.diffuse.contents = frame.image
                    showingCalibrationGrid = false

                    let w = frame.image.size.width
                    let h = frame.image.size.height
                    if h > 1.0 && w > 1.0 {
                        let aspect = Float(min(max(w / h, 0.5), 3.5))
                        if abs(aspect - currentAspect) > 0.02 {
                            currentAspect = aspect
                        }
                    }
                }
            } else if !showingCalibrationGrid {
                screenMaterial.diffuse.contents = calibrationImage
                showingCalibrationGrid = true
                currentAspect = Self.defaultAspect
            }

            // 4. Rebuild flat or curved mesh only when a dimension/curvature/aspect parameter changes
            let needsRebuild =
                abs(settings.screenDistance - lastAppliedDistance) > 0.002 ||
                abs(settings.screenScale - lastAppliedScale) > 0.002 ||
                settings.isCurved != lastAppliedCurved ||
                abs(currentAspect - lastAppliedAspect) > 0.01

            if needsRebuild {
                rebuildMonitorGeometry(
                    distance: settings.screenDistance,
                    scale: settings.screenScale,
                    isCurved: settings.isCurved,
                    aspect: currentAspect
                )
            }
        }

        private func rebuildMonitorGeometry(
            distance: Float,
            scale: Float,
            isCurved: Bool,
            aspect: Float
        ) {
            let width = Self.baseMonitorWidth * scale
            let height = width / max(aspect, 0.5)
            let bezelMargin = 0.065 * max(scale, 0.7)

            let radius = max(distance * 1.15, width * 0.85)
            let cols = isCurved ? 48 : 1

            let screenGeo = Self.makeDisplayGeometry(
                width: width,
                height: height,
                radius: radius,
                radiusOffset: 0.0,
                isCurved: isCurved,
                cols: cols
            )
            screenGeo.materials = [screenMaterial]
            screenNode.geometry = screenGeo

            let bezelGeo = Self.makeDisplayGeometry(
                width: width + bezelMargin * 2.0,
                height: height + bezelMargin * 2.0,
                radius: radius,
                radiusOffset: 0.014,
                isCurved: isCurved,
                cols: cols
            )
            bezelGeo.materials = [bezelMaterial]
            bezelNode.geometry = bezelGeo
            bezelNode.position = SCNVector3(0, 0, -0.014)

            grabBarNode.position = SCNVector3(0, -(height * 0.5 + bezelMargin + 0.075), 0.02)
            grabBarNode.scale = SCNVector3(scale, scale, 1.0)

            lastAppliedDistance = distance
            lastAppliedScale = scale
            lastAppliedCurved = isCurved
            lastAppliedAspect = aspect
        }

        /// Builds a flat or gently curved cylindrical screen mesh centered at (0, 0, 0),
        /// curving toward the viewer (+Z) at the left and right edges.
        private static func makeDisplayGeometry(
            width: Float,
            height: Float,
            radius: Float,
            radiusOffset: Float,
            isCurved: Bool,
            cols: Int
        ) -> SCNGeometry {
            let rows = 1
            let vertexCount = (cols + 1) * (rows + 1)

            var positions: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var texCoords: [CGPoint] = []
            var indices: [Int32] = []

            positions.reserveCapacity(vertexCount)
            normals.reserveCapacity(vertexCount)
            texCoords.reserveCapacity(vertexCount)
            indices.reserveCapacity(cols * rows * 6)

            let effectiveRadius = radius + radiusOffset
            let totalAngle = min(width / max(effectiveRadius, 0.2), 1.65)

            for j in 0...rows {
                let v = Float(j) / Float(rows)
                let y = (v - 0.5) * height

                for i in 0...cols {
                    let u = Float(i) / Float(cols)
                    let x: Float
                    let z: Float
                    let nx: Float
                    let nz: Float

                    if isCurved {
                        let theta = (u - 0.5) * totalAngle
                        x = effectiveRadius * sin(theta)
                        z = effectiveRadius * (1.0 - cos(theta))
                        nx = -sin(theta)
                        nz = cos(theta)
                    } else {
                        x = (u - 0.5) * width
                        z = 0.0
                        nx = 0.0
                        nz = 1.0
                    }

                    positions.append(SCNVector3(x, y, z))
                    normals.append(SCNVector3(nx, 0.0, nz))
                    // SceneKit/Metal UIImage textures place v = 0 at top, v = 1 at bottom
                    texCoords.append(CGPoint(x: CGFloat(u), y: CGFloat(1.0 - v)))
                }
            }

            let stride = cols + 1
            for j in 0..<rows {
                for i in 0..<cols {
                    let a = Int32(j * stride + i)
                    let b = Int32(j * stride + i + 1)
                    let c = Int32((j + 1) * stride + i + 1)
                    let d = Int32((j + 1) * stride + i)
                    // CCW winding facing +Z (toward the viewer)
                    indices.append(contentsOf: [a, b, c, a, c, d])
                }
            }

            let vertexSource = SCNGeometrySource(vertices: positions)
            let normalSource = SCNGeometrySource(normals: normals)
            let texCoordSource = SCNGeometrySource(textureCoordinates: texCoords)
            let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)

            return SCNGeometry(
                sources: [vertexSource, normalSource, texCoordSource],
                elements: [element]
            )
        }
    }
}

// MARK: - Built-in 1920x1080 Optical Calibration Test Grid

private enum CalibrationGridGenerator {
    static func makeImage(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { context in
            let cg = context.cgContext
            let w = size.width
            let h = size.height
            let center = CGPoint(x: w * 0.5, y: h * 0.5)

            // Deep Vision Pro-inspired slate radial backdrop
            let colors = [
                UIColor(red: 0.11, green: 0.13, blue: 0.18, alpha: 1.0).cgColor,
                UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0).cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
                cg.drawRadialGradient(
                    gradient,
                    startCenter: center,
                    startRadius: 40,
                    endCenter: center,
                    endRadius: w * 0.62,
                    options: [.drawsAfterEndLocation]
                )
            }

            // Minor grid lines (every 60px)
            cg.setStrokeColor(UIColor(white: 1.0, alpha: 0.09).cgColor)
            cg.setLineWidth(1.5)
            for x in stride(from: CGFloat(0), through: w, by: 60) {
                cg.move(to: CGPoint(x: x, y: 0))
                cg.addLine(to: CGPoint(x: x, y: h))
            }
            for y in stride(from: CGFloat(0), through: h, by: 60) {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: w, y: y))
            }
            cg.strokePath()

            // Major grid lines (every 240px)
            cg.setStrokeColor(UIColor(white: 1.0, alpha: 0.24).cgColor)
            cg.setLineWidth(2.5)
            for x in stride(from: CGFloat(0), through: w, by: 240) {
                cg.move(to: CGPoint(x: x, y: 0))
                cg.addLine(to: CGPoint(x: x, y: h))
            }
            for y in stride(from: CGFloat(0), through: h, by: 180) {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: w, y: y))
            }
            cg.strokePath()

            // Outer safe-area border
            cg.setStrokeColor(UIColor(red: 0.35, green: 0.72, blue: 1.0, alpha: 0.85).cgColor)
            cg.setLineWidth(6)
            cg.stroke(CGRect(x: 18, y: 18, width: w - 36, height: h - 36))

            // Corner alignment brackets
            let bracketLen: CGFloat = 110
            let inset: CGFloat = 46
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(8)
            let corners: [(CGPoint, CGFloat, CGFloat)] = [
                (CGPoint(x: inset, y: inset), 1, 1),
                (CGPoint(x: w - inset, y: inset), -1, 1),
                (CGPoint(x: inset, y: h - inset), 1, -1),
                (CGPoint(x: w - inset, y: h - inset), -1, -1),
            ]
            for (pt, dx, dy) in corners {
                cg.move(to: CGPoint(x: pt.x + dx * bracketLen, y: pt.y))
                cg.addLine(to: pt)
                cg.addLine(to: CGPoint(x: pt.x, y: pt.y + dy * bracketLen))
            }
            cg.strokePath()

            // Concentric focus & distortion rings
            let ringRadii: [CGFloat] = [140, 280, 420]
            for (idx, r) in ringRadii.enumerated() {
                cg.setStrokeColor(
                    idx == 0
                        ? UIColor(red: 0.35, green: 0.78, blue: 1.0, alpha: 0.95).cgColor
                        : UIColor(white: 1.0, alpha: 0.38).cgColor
                )
                cg.setLineWidth(idx == 0 ? 5 : 3)
                cg.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }

            // Center crosshair
            cg.setStrokeColor(UIColor(red: 0.35, green: 0.85, blue: 1.0, alpha: 1.0).cgColor)
            cg.setLineWidth(4)
            cg.move(to: CGPoint(x: center.x - 190, y: center.y))
            cg.addLine(to: CGPoint(x: center.x + 190, y: center.y))
            cg.move(to: CGPoint(x: center.x, y: center.y - 190))
            cg.addLine(to: CGPoint(x: center.x, y: center.y + 190))
            cg.strokePath()

            cg.setFillColor(UIColor.white.cgColor)
            cg.fillEllipse(in: CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20))

            // Color calibration bar (bottom center)
            let swatches: [UIColor] = [
                .systemRed, .systemOrange, .systemYellow, .systemGreen,
                .systemTeal, .systemBlue, .systemPurple, .white,
                UIColor(white: 0.55, alpha: 1.0), UIColor(white: 0.2, alpha: 1.0),
            ]
            let swatchW: CGFloat = 86
            let swatchH: CGFloat = 34
            let barTotalW = swatchW * CGFloat(swatches.count)
            let barX = (w - barTotalW) * 0.5
            let barY = h - 108
            for (idx, color) in swatches.enumerated() {
                cg.setFillColor(color.cgColor)
                cg.fill(CGRect(x: barX + CGFloat(idx) * swatchW, y: barY, width: swatchW - 4, height: swatchH))
            }

            // Crisp text labels
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 64, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]
            let subtitleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 28, weight: .medium),
                .foregroundColor: UIColor(white: 0.85, alpha: 0.9),
            ]
            let hintAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 26, weight: .regular),
                .foregroundColor: UIColor(red: 0.62, green: 0.84, blue: 1.0, alpha: 0.95),
            ]

            drawCentered("VISIONIRUSU", at: CGPoint(x: center.x, y: 120), attrs: titleAttrs)
            drawCentered("1920 × 1080  •  16:9  •  OPTICAL CALIBRATION GRID", at: CGPoint(x: center.x, y: 186), attrs: subtitleAttrs)
            drawCentered(
                "Double-tap screen for HUD  •  Adjust IPD until crosshair fuses sharply",
                at: CGPoint(x: center.x, y: h - 156),
                attrs: hintAttrs
            )

            let cornerLabelAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 24, weight: .bold),
                .foregroundColor: UIColor(white: 0.9, alpha: 0.85),
            ]
            drawText("TL", at: CGPoint(x: 68, y: 66), attrs: cornerLabelAttrs)
            drawText("TR", at: CGPoint(x: w - 106, y: 66), attrs: cornerLabelAttrs)
            drawText("BL", at: CGPoint(x: 68, y: h - 98), attrs: cornerLabelAttrs)
            drawText("BR", at: CGPoint(x: w - 106, y: h - 98), attrs: cornerLabelAttrs)
        }
    }

    private static func drawCentered(_ text: String, at point: CGPoint, attrs: [NSAttributedString.Key: Any]) {
        let size = (text as NSString).size(withAttributes: attrs)
        let origin = CGPoint(x: point.x - size.width * 0.5, y: point.y - size.height * 0.5)
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }

    private static func drawText(_ text: String, at point: CGPoint, attrs: [NSAttributedString.Key: Any]) {
        (text as NSString).draw(at: point, withAttributes: attrs)
    }
}
