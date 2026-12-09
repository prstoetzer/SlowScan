# SlowScan

[![Build](https://github.com/prstoetzer/SlowScan/actions/workflows/build.yml/badge.svg)](https://github.com/prstoetzer/SlowScan/actions/workflows/build.yml)

A native macOS SSTV transceiver: it sends and receives every common analog SSTV mode and controls your radio through Hamlib.

- **Receive.** Pictures start automatically from the VIS header, MMSSTV's 16-bit and narrow headers, the AVT header, or from line-sync timing alone when the VIS was missed. Slant correction is automatic (a robust fit over every sync pulse), and AFC tracks tuning drift. Pictures paint live and are saved to a gallery. The MMSSTV FSK ID callsign is decoded and attached to each picture.
- **Transmit.** You can load, drop or paste an image, or reply with the last picture you received. Text overlays support macros (`%c`, `%o`, `%r`…), and templates are included. The sequence is: MMSSTV-style preamble and VIS, the picture, then an FSK ID and an optional CW ID. Lead and tail timing protect the PTT, and a Tune tone helps you set levels.
- **Radio control (Hamlib).** SlowScan can launch `rigctld` for your radio: you pick the model from Hamlib's list and choose the serial port, baud rate, CI-V address and PTT method (CAT, RTS, DTR, CM108, or VOX). It can also connect to a `rigctld` already running on this Mac or elsewhere on the network. It shows frequency, mode and S-meter, has band presets for the SSTV calling frequencies, and keys PTT with CAT (`T 1`, `T 2` or `T 3`). It handles `rigctld --vfo` mode too.
- **Other features:** a waterfall with SSTV tone markers, an input level meter, decoding of audio files (WAV, AIFF, MP3, M4A…), receive-audio recording, export of a transmission as WAV, manual slant and shift adjustment of the last picture, and a mode reference table.

## Status

This is an early release. Every push is built and tested on GitHub's macOS 15 and macOS 26 runners. The checks cover the full test suite, including encode → decode runs of every mode through noise, mistuning and clock skew, and runs against a real `rigctld`. They also include a self-test of every mode and a launch of the app. SlowScan hasn't yet been used on the air with a real radio and sound card, so reports are welcome.

## Modes

All 49 modes below can be both sent and received. Timings follow MMSSTV's transmitter, the de facto reference, so pictures interoperate with MMSSTV, QSSTV, slowrx, Robot36 and others.

| Mode | Short | VIS | Size | Time | Colour |
|---|---|---|---|---|---|
| Robot 36 | R36 | 8 (0x88) | 320×240 | 36 s | colour |
| Robot 72 | R72 | 12 (0x0C) | 320×240 | 1:12 | colour |
| Robot 24 | R24 | 4 (0x84) | 320×240 | 24 s | colour |
| B/W 8 | BW8 | 2 (0x82) | 320×240 | 8 s | mono |
| B/W 12 | BW12 | 6 (0x86) | 320×240 | 12 s | mono |
| B/W 24 | BW24 | 10 (0x0A) | 320×240 | 24 s | mono |
| Martin 1 | M1 | 44 (0xAC) | 320×256 | 1:54 | colour |
| Martin 2 | M2 | 40 (0x28) | 320×256 | 58 s | colour |
| Martin 3 | M3 | 36 (0x24) | 320×256 | 57 s | colour |
| Martin 4 | M4 | 32 (0xA0) | 320×256 | 29 s | colour |
| Scottie 1 | S1 | 60 (0x3C) | 320×256 | 1:50 | colour |
| Scottie 2 | S2 | 56 (0xB8) | 320×256 | 1:11 | colour |
| Scottie DX | SDX | 76 (0xCC) | 320×256 | 4:29 | colour |
| Scottie 3 | S3 | 52 (0xB4) | 320×256 | 55 s | colour |
| Scottie 4 | S4 | 48 (0x30) | 320×256 | 36 s | colour |
| Wraase SC2-60 | SC2-60 | 59 (0xBB) | 320×256 | 1:02 | colour |
| Wraase SC2-120 | SC2-120 | 63 (0x3F) | 320×256 | 2:02 | colour |
| Wraase SC2-180 | SC2-180 | 55 (0xB7) | 320×256 | 3:02 | colour |
| PD 50 | PD50 | 93 (0xDD) | 320×256 | 50 s | colour |
| PD 90 | PD90 | 99 (0x63) | 320×256 | 1:30 | colour |
| PD 120 | PD120 | 95 (0x5F) | 640×496 | 2:06 | colour |
| PD 160 | PD160 | 98 (0xE2) | 512×400 | 2:41 | colour |
| PD 180 | PD180 | 96 (0x60) | 640×496 | 3:07 | colour |
| PD 240 | PD240 | 97 (0xE1) | 640×496 | 4:08 | colour |
| PD 290 | PD290 | 94 (0xDE) | 800×616 | 4:49 | colour |
| Pasokon P3 | P3 | 113 (0x71) | 640×496 | 3:23 | colour |
| Pasokon P5 | P5 | 114 (0x72) | 640×496 | 5:05 | colour |
| Pasokon P7 | P7 | 115 (0xF3) | 640×496 | 6:46 | colour |
| MR 73 | MR73 | 0x4523 | 320×256 | 1:13 | colour |
| MR 90 | MR90 | 0x4623 | 320×256 | 1:30 | colour |
| MR 115 | MR115 | 0x4923 | 320×256 | 1:55 | colour |
| MR 140 | MR140 | 0x4A23 | 320×256 | 2:20 | colour |
| MR 175 | MR175 | 0x4C23 | 320×256 | 2:55 | colour |
| MP 73 | MP73 | 0x2523 | 320×256 | 1:13 | colour |
| MP 115 | MP115 | 0x2923 | 320×256 | 1:55 | colour |
| MP 140 | MP140 | 0x2A23 | 320×256 | 2:20 | colour |
| MP 175 | MP175 | 0x2C23 | 320×256 | 2:55 | colour |
| ML 180 | ML180 | 0x8523 | 640×496 | 3:00 | colour |
| ML 240 | ML240 | 0x8623 | 640×496 | 4:00 | colour |
| ML 280 | ML280 | 0x8923 | 640×496 | 4:40 | colour |
| ML 320 | ML320 | 0x8A23 | 640×496 | 5:20 | colour |
| MN 73 (MP73-N) | MN73 | N-0x02 | 320×256 | 1:13 | colour |
| MN 110 (MP110-N) | MN110 | N-0x04 | 320×256 | 1:50 | colour |
| MN 140 (MP140-N) | MN140 | N-0x05 | 320×256 | 2:20 | colour |
| MC 110 (MC110-N) | MC110 | N-0x14 | 320×256 | 1:50 | colour |
| MC 140 (MC140-N) | MC140 | N-0x15 | 320×256 | 2:20 | colour |
| MC 180 (MC180-N) | MC180 | N-0x16 | 320×256 | 3:00 | colour |
| AVT 90 | AVT90 | 68 (0x44) | 320×240 | 1:30 | colour |
| FAX480 | FAX480 | — | 512×500 | 2:14 | mono |

Notes on a few modes:

- **Robot 24, B/W 8/12, Martin 3/4, Scottie 3/4** send one line for every two picture rows. SlowScan averages the row pair when sending and doubles the line when receiving.
- **MR/MP/ML** modes use MMSSTV's 16-bit extended VIS. **MN/MC narrow** modes use MMSSTV's FSK narrow header, a 1900 Hz sync and a 2044–2300 Hz video range.
- **AVT 90** has no line sync. Its timing comes from the 32-frame digital header, so slant can only be fixed with the receive clock correction or the manual slant slider.
- **FAX480** follows QSSTV: there is no VIS, and transmission starts with a 5-second 1500/2300 Hz phasing signal. On receive it starts from its sync rhythm.
- Digital SSTV (HamDRM/EasyPal/QSSTV DRM) is not included.

## Requirements

- macOS 14 Sonoma or later (Apple silicon or Intel)
- Xcode 16 or later, or its command-line tools
- For radio control: [Hamlib](https://hamlib.github.io), installed with `brew install hamlib`. SlowScan looks for `rigctld` in `/opt/homebrew/bin`, `/usr/local/bin` and `/opt/local/bin`, or at a path you set.

## Build and run

```sh
git clone https://github.com/prstoetzer/SlowScan.git
cd SlowScan
Scripts/build-app.sh          # builds build/SlowScan.app (release, ad-hoc signed)
open build/SlowScan.app
```

`UNIVERSAL=1 Scripts/build-app.sh` builds an arm64 + x86_64 app. `SIGN_ID="Developer ID Application: …"` signs it with the hardened runtime, using `Scripts/SlowScan.entitlements` for microphone access.

To try SlowScan without building it, open the latest successful [Build run](https://github.com/prstoetzer/SlowScan/actions/workflows/build.yml) and download **SlowScan.zip** from its Artifacts (you need to be signed in to GitHub). It's a universal app with an ad-hoc signature rather than a notarized one, so macOS blocks it the first time you open it. Then choose **Open Anyway** in System Settings › Privacy & Security.

During development you can open `Package.swift` in Xcode and run the **SlowScan** scheme. Choose the Release configuration for full DSP speed. `swift run -c release SlowScan` also works from Terminal; in that case macOS asks for microphone permission on behalf of Terminal or Xcode instead of SlowScan.

## First-time setup

1. **SlowScan › Settings › Station.** Enter your callsign (used for the FSK ID, the CW ID and the `%c` macro).
2. **Audio.** Choose the input that carries receive audio from the radio (for example the radio's "USB Audio CODEC" or a SignaLink) and the output that feeds the radio. Pick the left channel, right channel or a mix if your interface needs it. Allow microphone access when macOS asks.
3. **Radio** (optional). Either:
   - *Launch rigctld for my radio.* Click **Choose…** to pick the model from Hamlib's list, then set the serial port (`/dev/cu.*`), baud rate, CI-V address (Icom, optional) and PTT method. The command line SlowScan will run appears at the bottom of the page.
   - *Connect to a running rigctld.* Enter its host and port (4532 by default).

   Then click **Connect**. For rear-panel data audio, set the PTT command to `T 3` (TX data) if your radio supports it.
4. **Set the transmit level.** Click **Tune** in the Transmit panel. It sends a steady tone for up to 10 s. Raise **Settings › Audio › Level** until the ALC just starts to move, then back off. SSTV is a 100 % duty-cycle mode, so run reduced power.

## Operating

- **Receive.** Leave SlowScan listening. A picture starts on its VIS or, after about five lines, from its sync pulses. If you join one mid-picture, choose the mode beside **Start** and click it (⌘R) to lock onto the next sync. When a picture ends, the **Slant** and **Shift** sliders re-render it. The adjusted version replaces the saved file.
- **Transmit.** Choose a mode, then open, drop or paste an image or click **Last RX**. Pick Fill, Fit or Stretch and edit the text lines. Macros: `%c` my call, `%n` my name, `%g` my grid, `%o` their call, `%r` RST, `%m` mode, `%d` UTC date, `%t` UTC time. **Templates** load CQ, Reply and 73 layouts. Click **Transmit** (⌘T); **Stop** (⌘.) unkeys at once. A red line on the preview follows the line being sent.
- **FSK ID.** When a received picture carries an MMSSTV FSK ID, the callsign appears in the Receive panel. **Use** copies it into *Their call*.
- **Gallery** (⇧⌘G). Received and sent pictures are saved as PNG files with a JSON index in `~/Pictures/SlowScan` (you can change this in Settings › Receive). From the gallery you can reply with a picture, reveal it in Finder or delete it.
- **Files.** *File › Decode Audio File…* (⇧⌘O) decodes recordings. *Record Receive Audio…* saves what you hear as WAV. *Export Transmission as WAV…* writes the current transmit picture as audio.

Keyboard: ⌘L listen, ⌘T transmit, ⌘. stop, ⌘R start receiving the selected mode, ⌘K connect radio, ⌘O open image, ⇧⌘V paste image, ⇧⌘G gallery.

## Command-line tool

`sstvcli` uses the same engine and builds on macOS and Linux:

```sh
swift build -c release --product sstvcli
.build/release/sstvcli modes
.build/release/sstvcli encode --mode PD120 --pattern testCard --fskid N8HM --output pd120.wav
.build/release/sstvcli decode --input recording.wav --outdir .
.build/release/sstvcli selftest --snr 10 --offset 70 --skew 300   # every mode through a noisy, mistuned, slanted channel
```

`encode` accepts binary PPM/PGM input on any platform. `Samples/robot36-colorbars-11k.wav` is a short Robot 36 transmission with an FSK ID, useful for trying *Decode Audio File…*.

## Tests

```sh
swift test
```

The 31 tests cover the following:

- Mode timings checked against MMSSTV's line periods.
- VIS uniqueness and parity.
- An encode → decode round trip of all 49 modes, including the FSK ID.
- Mistuning compensation, slant correction (−1200…+800 ppm), and a 6 dB SNR channel.
- Sync-only starts, manual starts, back-to-back pictures, and no false pictures from noise.
- WAV, PNG, FFT and the ring buffer.
- rigctld protocol handling. When Hamlib is installed, these tests run against a real `rigctld` Dummy rig, including `--vfo` mode.

## How it works

| Area | Where |
|---|---|
| Mode definitions (segment-level line timing for all modes) | `Sources/SSTVCore/Modes/SSTVMode.swift` |
| Encoder (phase-continuous, exact cumulative timing, VIS/AVT/narrow headers, FSK ID, CW ID) | `Sources/SSTVCore/Encoder/` |
| FM demodulator (complex mix to 1900 Hz, Kaiser FIR, decimation, phase discriminator) | `Sources/SSTVCore/DSP/FMDemodulator.swift` |
| VIS / FSK / sync detectors | `Sources/SSTVCore/Decoder/TrackAnalysis.swift`, `SyncDetection.swift` |
| Line decoder (matched-filter sync search, robust least-squares slant fit, AFC, re-render) | `Sources/SSTVCore/Decoder/ImageDecoder.swift` |
| Streaming receiver state machine | `Sources/SSTVCore/Decoder/SSTVReceiver.swift` |
| rigctld client and process manager | `Sources/HamlibControl/` |
| CoreAudio input and output (AUHAL) | `Sources/SlowScan/Audio/` |
| App model, views, gallery, settings | `Sources/SlowScan/` |

The receiver demodulates audio to a frequency track (about 11–12 kHz). Each line's sync pulse is located inside a window around the predicted position. A weighted least-squares fit, with outlier rejection over all good pulses, then sets the line rate and phase. Pixels are averaged over their exact time span, which keeps the pictures straight even when some syncs are lost. Colour uses MMSSTV's BT.601 studio-range YCbCr coefficients.

## Troubleshooting

- **No picture and a flat waterfall.** Check that the input device and channel are correct, and that microphone access is on in System Settings › Privacy & Security › Microphone.
- **"rigctld not found".** Run `brew install hamlib`, or set the path in Settings › Radio.
- **rigctld exits right away.** Look at the log in Settings › Radio. The usual causes are a wrong serial port or baud rate, another program holding the port, or a CI-V address mismatch.
- **Picture slanted on other stations' screens.** Set the transmit clock correction in Settings › Audio. A good starting value is the slant SlowScan measures on stations whose clocks you trust, with the sign reversed.

## License

MIT. See [LICENSE](LICENSE).
