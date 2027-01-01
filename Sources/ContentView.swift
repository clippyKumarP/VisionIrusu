import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var headTracker = HeadTracker()
    @StateObject private var streamLoader = MJPEGStreamLoader()

    // Persisted VR optics & layout preferences
    @AppStorage("ipdMillimeters") private var ipdMillimeters: Double = 63.0
    @AppStorage("screenDistance") private var screenDistance: Double = 2.5
    @AppStorage("screenScale") private var screenScale: Double = 1.0
    @AppStorage("isCurved") private var isCurved: Bool = true
    @AppStorage("passthroughEnabled") private var passthroughEnabled: Bool = false
    @AppStorage("streamURL") private var streamURL: String = ""

    @State private var showHUD: Bool = false
    @FocusState private var urlFieldFocused: Bool

    var body: some View {
        ZStack {
            // Pure black base for OLED efficiency when passthrough is disabled
            Color.black
                .ignoresSafeArea()

            // Optional side-by-side rear camera passthrough behind the floating monitor
            if passthroughEnabled {
                CameraPassthroughView(isActive: passthroughEnabled)
                    .ignoresSafeArea()
            }

            // Dual side-by-side SceneKit VR renderer
            StereoVRView(
                headTracker: headTracker,
                streamLoader: streamLoader,
                ipdMillimeters: ipdMillimeters,
                screenDistance: screenDistance,
                screenScale: screenScale,
                isCurved: isCurved,
                isStreaming: streamLoader.state == .streaming
            )
            .ignoresSafeArea()

            // Full-screen double-tap target behind the HUD
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture(count: 2) {
                    toggleHUD()
                }

            // Subtle corner button to show/hide the overlay HUD
            VStack {
                HStack {
                    Spacer()
                    Button(action: toggleHUD) {
                        Image(systemName: showHUD ? "xmark" : "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white.opacity(showHUD ? 0.95 : 0.72))
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                            )
                            .opacity(showHUD ? 1.0 : 0.55)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showHUD ? "Hide controls" : "Show controls")
                }
                .padding(.top, 12)
                .padding(.trailing, 18)
                Spacer()
            }

            // Compact frosted-glass Vision Pro-style overlay HUD (sized for iPhone 15 landscape)
            if showHUD {
                hudOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
            }
        }
        .onAppear {
            headTracker.start()
        }
        .onDisappear {
            headTracker.stop()
            streamLoader.disconnect()
        }
    }

    private var hudOverlay: some View {
        VStack(spacing: 12) {
            // Header row
            HStack(spacing: 10) {
                Image(systemName: "eyeglasses")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.cyan)

                Text("VisionIrusu")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)

                statusBadge

                Spacer()

                Button(action: resetDefaults) {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.8))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)

                Button(action: toggleHUD) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
            }

            Divider()
                .background(Color.white.opacity(0.16))

            // Two-column controls grid
            HStack(alignment: .top, spacing: 18) {
                // Left column: optics sliders
                VStack(spacing: 9) {
                    sliderRow(
                        title: "IPD",
                        valueText: String(format: "%.1f mm", ipdMillimeters),
                        value: $ipdMillimeters,
                        range: 50.0...76.0,
                        step: 0.5
                    )
                    sliderRow(
                        title: "Distance",
                        valueText: String(format: "%.2f m", screenDistance),
                        value: $screenDistance,
                        range: 1.0...6.0,
                        step: 0.1
                    )
                    sliderRow(
                        title: "Scale",
                        valueText: String(format: "%.2f×", screenScale),
                        value: $screenScale,
                        range: 0.5...2.5,
                        step: 0.05
                    )
                }
                .frame(maxWidth: .infinity)

                // Right column: toggles & recenter
                VStack(spacing: 9) {
                    Toggle(isOn: $isCurved) {
                        Label("Curvature", systemImage: "pano")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                    }
                    .toggleStyle(SwitchToggleStyle(tint: .cyan))

                    Toggle(isOn: $passthroughEnabled) {
                        Label("Passthrough", systemImage: "camera.viewfinder")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                    }
                    .toggleStyle(SwitchToggleStyle(tint: .cyan))

                    Button(action: recenterHeadTracking) {
                        HStack(spacing: 6) {
                            Image(systemName: "scope")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Recenter Head Tracking")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.cyan.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.cyan.opacity(0.65), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
            }

            Divider()
                .background(Color.white.opacity(0.16))

            // Stream URL input + Connect button
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.7))

                TextField("http://192.168.1.x:5000/stream", text: $streamURL)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(.white)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($urlFieldFocused)
                    .onSubmit {
                        connectStream()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                    )

                if isStreamActive {
                    Button(action: disconnectStream) {
                        Text("Disconnect")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color.red.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: connectStream) {
                    Text("Connect")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(maxWidth: 620)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.5), radius: 22, x: 0, y: 10)
    }

    private var statusBadge: some View {
        let dotColor: Color
        let label: String

        switch streamLoader.state {
        case .idle:
            dotColor = headTracker.isTracking ? .cyan : .orange
            label = headTracker.isTracking ? "Calibration Grid" : (headTracker.errorMessage ?? "Sensors Off")
        case .connecting:
            dotColor = .yellow
            label = "Connecting..."
        case .streaming:
            dotColor = .green
            label = streamLoader.fps > 0 ? "Live • \(streamLoader.fps) FPS" : "Live Stream"
        case .error(let msg):
            dotColor = .red
            label = msg
        }

        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.88))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.1), in: Capsule())
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                Text(valueText)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.cyan)
            }
            Slider(value: value, in: range, step: step)
                .tint(.cyan)
        }
    }

    private var isStreamActive: Bool {
        switch streamLoader.state {
        case .connecting, .streaming:
            return true
        case .idle, .error:
            return false
        }
    }

    private func toggleHUD() {
        urlFieldFocused = false
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            showHUD.toggle()
        }
    }

    private func recenterHeadTracking() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        headTracker.recenter()
    }

    private func connectStream() {
        urlFieldFocused = false
        streamLoader.connect(to: streamURL)
    }

    private func disconnectStream() {
        urlFieldFocused = false
        streamLoader.disconnect()
    }

    private func resetDefaults() {
        ipdMillimeters = 63.0
        screenDistance = 2.5
        screenScale = 1.0
        isCurved = true
    }
}
