# LUFS Bar

Real-time **ITU-R BS.1770-4 / EBU R128** LUFS & True Peak loudness meter untuk **top menu bar macOS**.

## Fitur Utama

- **Live Menu Bar Meter**: Menampilkan mini level bar berwarna (dengan garis penanda target), badge metrik (`M` / `S` / `I` / `TP`), dan angka LUFS monospaced rata tengah langsung di bar atas MacBook.
- **Native macOS 26 Liquid Glass Panel**: Floating translucent panel mengambang di bawah menu bar (`NSGlassEffectView` di macOS 26+, dengan fallback `NSVisualEffectView` di macOS 14.2–15) yang otomatis adaptif terhadap Light & Dark mode.
- **System Audio Capture Native (tanpa BlackHole)**: Memanfaatkan macOS Core Audio Process Tap (`macOS 14.2+`) dengan tap-only aggregate device sehingga aman dipakai bersama USB audio interface (seperti RODE AI-1, Focusrite, dll.) tanpa mencampur channel mic hardware.
- **Dukungan Audio Input Device**: Bisa juga memilih Mikrofon, Audio Interface, atau BlackHole langsung dari dropdown Source.
- **Pengukuran Standar Broadcast & Mastering**:
  - **Momentary (M)** — 400 ms window
  - **Short-Term (S)** — 3.0 s window
  - **Integrated (I)** — Absolute gate (−70 LUFS) + Relative gate (−10 LU) dengan histogram memori konstan
  - **LRA** — Loudness Range (EBU Tech 3342)
  - **True Peak (dBTP)** — 4× oversampled polyphase FIR detector
  - **Stereo L/R Peak Meter** & **Grafik History 30 detik**
- **Target Preset**: Spotify/YouTube (−14 LUFS), Apple Music (−16 LUFS), EBU R128 (−23 LUFS), Club/TikTok (−9 LUFS).
- **Ringan di Background**: ~2–3% CPU & ~13 MB RAM saat panel tertutup (SwiftUI dilepas saat idle + dirty-check render menu bar).
- **Menu Klik Kanan Cepat**: Pause/Start, Reset, ganti metrik di top bar, ganti target, Copy Report, dan Quit.

## Build & Jalankan

```bash
git clone https://github.com/dzunnurainachmad/LUFSBar.git
cd LUFSBar
swift test
./build_app.sh
cp -R build/LUFSBar.app /Applications/
open /Applications/LUFSBar.app
```

Saat pertama kali dijalankan untuk mengukur **System Audio**, macOS akan meminta izin **System Audio Recording**. Klik **Allow** agar LUFS Bar dapat membaca output audio sistem secara real-time.

## Jalankan Otomatis Saat Startup

1. Pastikan `LUFSBar.app` sudah berada di `/Applications`.
2. Buka **System Settings → General → Login Items & Extensions → Open at Login** → klik `+` → pilih **LUFSBar**.
