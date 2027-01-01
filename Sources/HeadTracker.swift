import CoreMotion
import Foundation
import simd

/// Thread-safe snapshot of the user's head orientation and vertical monitor anchor.
struct HeadPose {
    /// Camera orientation in SceneKit Y-up world space (yaw-recentered, gravity-aligned).
    let orientation: simd_quatf
    /// Vertical elevation angle (radians) of the floating monitor anchor captured on recenter.
    let monitorPitch: Float
}

/// Tracks 60Hz+ device orientation via CoreMotion and converts it for
/// Landscape Left VR rendering in SceneKit's right-handed Y-up coordinate space.
final class HeadTracker: ObservableObject {
    @Published private(set) var isTracking: Bool = false
    @Published private(set) var errorMessage: String?

    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.visionirusu.headtracker"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    // Lock-protected render-loop state (avoids 60-100Hz SwiftUI @Published redraws)
    private let lock = NSLock()
    private var latestRawWorldOrientation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    private var hasReceivedSample = false
    private var yawOffset: Double = 0.0
    private var monitorPitch: Double = 0.0
    private var pendingRecenter = true

    // Fixed basis transforms for Landscape Left (Dynamic Island on right, home bar on left):
    // 1) Landscape Left camera frame (X=right, Y=up, Z=back) -> Portrait device frame
    private static let qDevFromCam = simd_quatd(angle: .pi / 2.0, axis: SIMD3<Double>(0, 0, 1))
    // 2) CoreMotion Z-up world frame -> SceneKit Y-up world frame
    private static let qYupFromZup = simd_quatd(angle: -.pi / 2.0, axis: SIMD3<Double>(1, 0, 0))
    // Clamp monitor elevation when reclining so the screen never disappears straight overhead/underfoot
    private static let maxPitchRadians: Double = 75.0 * .pi / 180.0

    func start() {
        guard !motionManager.isDeviceMotionActive else { return }

        guard motionManager.isDeviceMotionAvailable else {
            DispatchQueue.main.async {
                self.isTracking = false
                self.errorMessage = "Motion sensors unavailable"
            }
            return
        }

        // Request 100Hz updates (iOS delivers the highest supported rate >= 60Hz on iPhone 15)
        motionManager.deviceMotionUpdateInterval = 1.0 / 100.0
        motionManager.showsDeviceMovementDisplay = false

        // xArbitraryZVertical avoids magnetometer drift near headset magnets or desk electronics
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, error in
            guard let self = self else { return }

            if let error = error {
                DispatchQueue.main.async {
                    self.isTracking = false
                    self.errorMessage = error.localizedDescription
                }
                return
            }

            guard let motion = motion else { return }

            let q = motion.attitude.quaternion
            let qCM = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
            let qWorld = Self.qYupFromZup * qCM * Self.qDevFromCam

            self.lock.lock()
            self.latestRawWorldOrientation = qWorld
            self.hasReceivedSample = true
            if self.pendingRecenter {
                self.applyRecenterLocked(using: qWorld)
                self.pendingRecenter = false
            }
            self.lock.unlock()
        }

        DispatchQueue.main.async {
            self.isTracking = true
            self.errorMessage = nil
        }
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()
        DispatchQueue.main.async {
            self.isTracking = false
        }
    }

    /// Pins the floating monitor directly in front of the user's current gaze
    /// while keeping the horizon strictly level with gravity.
    func recenter() {
        lock.lock()
        if hasReceivedSample {
            applyRecenterLocked(using: latestRawWorldOrientation)
            pendingRecenter = false
        } else {
            pendingRecenter = true
        }
        lock.unlock()
    }

    /// Reads the latest yaw-recentered orientation directly from SceneKit's render loop.
    func currentPose() -> HeadPose {
        lock.lock()
        let raw = latestRawWorldOrientation
        let yaw = yawOffset
        let pitch = monitorPitch
        lock.unlock()

        let qRecenter = simd_quatd(angle: -yaw, axis: SIMD3<Double>(0, 1, 0))
        let qFinal = qRecenter * raw

        let orientation = simd_quatf(
            ix: Float(qFinal.imag.x),
            iy: Float(qFinal.imag.y),
            iz: Float(qFinal.imag.z),
            r: Float(qFinal.real)
        )
        return HeadPose(orientation: orientation, monitorPitch: Float(pitch))
    }

    private func applyRecenterLocked(using qWorld: simd_quatd) {
        // Compute current camera forward vector (-Z in SceneKit) in world space
        let forward = qWorld.act(SIMD3<Double>(0, 0, -1))

        // Yaw around World +Y to align horizontal gaze with -Z
        let horizontalLen = hypot(forward.x, forward.z)
        if horizontalLen > 1e-4 {
            yawOffset = atan2(-forward.x, -forward.z)
        }

        // Capture vertical elevation so reclining users can pin the monitor comfortably in view
        let rawPitch = atan2(forward.y, horizontalLen)
        monitorPitch = min(max(rawPitch, -Self.maxPitchRadians), Self.maxPitchRadians)
    }

    deinit {
        motionManager.stopDeviceMotionUpdates()
    }
}
