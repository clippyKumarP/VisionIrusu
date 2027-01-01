# VisionIrusu

Lightweight Apple Vision Pro-style floating monitor viewer for Cardboard / Irusu VR headsets on **iPhone 15**.

## Features
- **Side-by-Side (SBS) Stereo Rendering** locked to **Landscape Left**
- **60Hz+ CoreMotion Head Tracking** (gravity-aligned, yaw + pitch recenter)
- **Optional Rear Camera Passthrough** behind the floating monitor (stereo side-by-side via `AVCaptureSession`)
- **Live MJPEG Stream Input** with a built-in **1920×1080 Calibration Test Grid** fallback
- **Quick Frosted-Glass HUD** (double-tap anywhere or tap the top-right corner icon):
  - IPD (eye spacing) slider (`50–76 mm`)
  - Screen Distance slider (`1.0–6.0 m`)
  - Screen Scale / Size slider (`0.5–2.5×`)
  - Screen Curvature toggle (Flat / Curved)
  - Rear Camera Passthrough toggle
  - Recenter Head Tracking button
  - Stream URL input + Connect / Disconnect button

## Project Structure
```text
VisionIrusu/
├── .gitignore
├── .github/workflows/build-ipa.yml
├── project.yml
├── pc_stream.py
├── README.md
└── Sources/
    ├── VisionIrusuApp.swift
    ├── HeadTracker.swift
    ├── CameraPassthrough.swift
    ├── MJPEGStreamLoader.swift
    ├── StereoVRView.swift
    └── ContentView.swift
```

## 1. Build the Unsigned `.ipa` on GitHub Actions
1. Push this repository to GitHub (public or private).
2. Open the **Actions** tab and select **Build Unsigned IPA** (runs automatically on push to `main`/`master`, or trigger manually via **Run workflow**).
3. Once finished, download the **`VisionIrusu-unsigned-ipa`** artifact and unzip it to get `VisionIrusu.ipa`.

## 2. Sideload onto iPhone 15 (SideStore / AltStore)
1. Transfer `VisionIrusu.ipa` to your iPhone 15.
2. Open **SideStore** or **AltStore** → **My Apps** → **`+`** → select `VisionIrusu.ipa`.
3. Launch **VisionIrusu** (locked to **Landscape Left**).
4. Grant **Motion** (head tracking), **Local Network** (PC stream over Wi-Fi), and **Camera** (only requested when you turn Passthrough on) permissions when prompted.

## 3. Stream Your Windows PC Screen
Install dependencies:
```powershell
pip install mss opencv-python flask
```

Start the streamer:
```powershell
python pc_stream.py
```
Optional flags:
```powershell
# Full HD, 30 FPS, secondary monitor
python pc_stream.py --monitor 2 --width 1920 --fps 30 --quality 80 --port 5000
```

- Note the printed URL (e.g. `http://192.168.1.42:5000/stream`).
- If your iPhone cannot connect, allow **Python** (or inbound TCP port `5000`) on **Private** networks in **Windows Defender Firewall**.
- Ensure both your PC and iPhone 15 are on the same Wi-Fi network (5 GHz recommended for low latency).

## 4. Controls & Calibration Tips
- Place your phone in the Irusu/Cardboard headset with the **Dynamic Island on the right** (Landscape Left).
- **Double-tap** the screen (or tap the top-right slider icon) to show/hide the HUD.
- On the default **Calibration Test Grid**, adjust **IPD** until the center crosshair fuses comfortably into a single sharp image, then dial **Distance**, **Scale**, and **Curvature**.
- Look comfortably straight ahead (even while reclined) and tap **Recenter** to pin the monitor directly in front of you while keeping the horizon level.
- Paste your PC stream URL into the HUD and tap **Connect**. Clear the URL or tap **Disconnect** to return to the calibration grid.
