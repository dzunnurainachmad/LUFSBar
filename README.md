# LUFS Bar

Real-time **ITU-R BS.1770-4 / EBU R128** LUFS & True Peak loudness meter untuk **top menu bar macOS**.

## Fitur Utama

- **Live Menu Bar Meter**: Menampilkan mini level bar berwarna (dengan penanda target), badge metrik (`S` / `I` / `TP`), dan angka LUFS monospaced rata tengah langsung di bar atas MacBook.
- **Native macOS 26 Liquid Glass Panel**: Floating translucent panel mengambang di bawah menu bar (`NSGlassEffectView` di macOS 26+, dengan fallback `NSVisualEffectView` di macOS 14.2–15) yang adaptif terhadap Light & Dark mode.
- **System Audio Capture Native (tanpa BlackHole)**: Memanfaatkan macOS Core Audio Process Tap (`macOS 14.2+`) dengan tap-only aggregate device sehingga aman dipakai bersama USB audio interface (RODE AI-1, Focusrite, dll.) tanpa mencampur channel input mic hardware.
- **Dukungan Audio Input Device**: Dapat memilih Mikrofon, Audio Interface, atau perangkat virtual seperti BlackHole langsung dari dropdown **Source**.
- **Pengukuran Standar Broadcast & Mastering**:
  - **Short-Term (`S`)** — 3.0 s sliding window
  - **Integrated (`I`)** — Absolute gate (−70 LUFS) + Relative gate (−10 LU) dengan histogram memori konstan
  - **LRA** — Loudness Range (EBU Tech 3342)
  - **True Peak (`dBTP`)** — 4× oversampled polyphase FIR inter-sample peak detector
  - **Stereo L/R Peak Meter** & **Grafik History Short-Term 30 detik**
- **Ringan di Background**: ~2–3% CPU & ~13 MB RAM saat panel tertutup (SwiftUI view dilepas saat idle + dirty-check render menu bar).
- **Menu Klik Kanan Cepat**: Pause/Start, Reset, ganti metrik di top bar (`S` / `I` / `TP`), ganti target, Copy Report, dan Quit.

## Preset Target Loudness

| Platform / Standar | Target LUFS | Batas True Peak |
| --- | --- | --- |
| Spotify / YouTube | −14 LUFS | −1.0 dBTP |
| Apple Music | −16 LUFS | −1.0 dBTP |
| EBU R128 (Broadcast) | −23 LUFS | −1.0 dBTP |
| Club / TikTok | −9 LUFS | −0.5 dBTP |

## Persyaratan

- **macOS 14.2+** (Liquid Glass panel aktif otomatis di **macOS 26 Tahoe+**)
- **Xcode / Swift 5.9+** untuk build dari source

## Build & Jalankan

```bash
git clone https://github.com/dzunnurainachmad/LUFSBar.git
cd LUFSBar
swift test
./build_app.sh
cp -R build/LUFSBar.app /Applications/
open /Applications/LUFSBar.app
```

Saat pertama kali dijalankan untuk mengukur **System Audio**, macOS akan meminta izin **System Audio Recording**. Klik **Allow** agar LUFS Bar dapat membaca output audio sistem secara real-time (audio hanya diproses di RAM dan tidak disimpan ke file).

## Jalankan Otomatis Saat Startup

1. Pastikan `LUFSBar.app` berada di folder `/Applications`.
2. Buka **System Settings → General → Login Items & Extensions → Open at Login** → klik **`+`** → pilih **LUFSBar**.

## Struktur Proyek

```text
LUFSBar/
├── Package.swift
├── build_app.sh                         # Build release binary, icon .icns, Info.plist, ad-hoc codesign
├── scripts/generate_icon.swift          # Generator AppIcon.icns
├── Sources/
│   ├── LUFSBarCore/                     # DSP engine murni (K-weighting, True Peak FIR, BS.1770-4 / EBU R128)
│   └── LUFSBarApp/                      # CoreAudio Process Tap, StatusBarController, Liquid Glass UI
└── Tests/
    └── LUFSBarCoreTests/                # Unit test kalibrasi & gating DSP
```
