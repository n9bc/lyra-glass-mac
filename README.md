![Lyra Glass, ham radio on your Mac](docs/images/hero.jpg)

# Lyra Glass

**Built on [Lyra](https://github.com/N8SDR1/Lyra-SDR-cpp) by Rick Langford (N8SDR).** Lyra Glass exists because of Rick's hard work. Rick created Lyra, the SDR transceiver it is built on, and shares it freely with the ham community under the GPL. The logbook comes from SDRLoggerPlus, also by Rick and contributors. Thank you, Rick. 73!

Lyra Glass is a Mac app that runs a software-defined ham radio: receiver, transmitter, logbook, spots and maps in one window. Its interface is written in SwiftUI and drawn with Metal. Everything is a card. Open the ones you want, put them where you like, pop them out into their own windows, and save the arrangement as a layout.

Lyra Glass is made by Brent Crier (N9BC). It is a modified version of Lyra, not one of Rick's own releases, so please don't send Rick support requests for it.

> **You build it yourself.** This page has the source code. There is no ready-to-use app to download, and Lyra Glass doesn't update itself. To update, get the newest code and build it again. The steps are under [Build it](#build-it).

## What it can do

### See the band and tune with the mouse

![Tuning cards above the spectrum and waterfall, with a strong voice signal on 20 meters](docs/images/spectrum.jpg)

Click a signal to tune to it, drag to move along the band, and scroll to tune step by step. Drag the edges of the filter to make it wider or narrower. If you missed a call, rewind the whole band by up to three minutes and tune around in it.

### Watch a voice in 3D

<img src="docs/images/voice-3d.jpg" width="640" alt="A received voice drawn as a moving 3D landscape">

Audio Terrain draws the sound you hear as a moving landscape, from low notes to high.

### Know who you are talking to

![Log Entry, talk points and the QRZ profile for W1AW](docs/images/lookup.jpg)

Type a call to see its QRZ profile, the distance and heading, and the bands you have worked it on. An AI of your choice, which can run on your own Mac, can suggest things to talk about. The logbook imports and exports ADIF, and sends contacts to QRZ, LoTW, eQSL, Club Log and HRDLog.

### Read Morse code

<img src="docs/images/cw.jpg" width="720" alt="The CW Decoder card beside the CW Skim card">

CW Decoder reads the signal you are tuned to. CW Skim reads many CW signals at once and lists the calls it hears. It covers the CW part of the US band plan, as far as your receiver reaches. CW Skim uses Deep CW, a neural network by [e04](https://github.com/e04/deepcw-engine) that is included here. CW Decoder starts with the Classic decoder, which comes from fldigi. To use Deep CW there too, click **Deep CW** on its card.

### Work a contest

<img src="docs/images/contest.jpg" width="720" alt="Contest Entry with the score, band map and multipliers">

Contest Entry marks stations you have already worked, and shows your score, rate, band map and the multipliers you still need.

### See where the signals go

![A world map with day and night, live lightning and the antenna's heading](docs/images/map.jpg)

The map shows day and night, live lightning, aurora, spots, the grids you have worked and where your antenna points. With a supported rotator connected and the **Antenna** layer on, a click on the map turns the antenna.

The [Lyra Glass help](docs/help/LYRA_GLASS.md) explains every card.

## What you need

- A Mac with Apple silicon and macOS 26 or later
- A Hermes Lite 2 on the same network. It is the only radio Lyra Glass has been used with.

QRZ lookups, uploads and the AI features need your own accounts or a local AI model.

## Build it

You don't need to know how to program, but you will paste commands into Terminal, one at a time. Wait for each one to finish before you paste the next. Besides Xcode, the tools and the code take about 3 GB.

1. Install **Xcode** from the App Store. Open it once and accept its license.
2. Install **Homebrew** with the command on [brew.sh](https://brew.sh). When it finishes, run the commands it shows under "Next steps".
3. Tell your Mac to build with the full Xcode. Homebrew's installer can switch it to a smaller set of tools that can't build Lyra Glass. This asks for your Mac's password, which stays hidden as you type:

   ```bash
   sudo xcode-select --switch /Applications/Xcode.app
   ```

4. Install the tools Lyra Glass needs. If it asks whether to go on, type `y` and press Return:

   ```bash
   brew install cmake ninja pkg-config fftw onnxruntime qt
   ```

5. Get the code. This makes a folder called `lyra-glass-mac` in your home folder:

   ```bash
   git clone https://github.com/n9bc/lyra-glass-mac.git ~/lyra-glass-mac
   ```

   ```bash
   cd ~/lyra-glass-mac
   ```

6. Build the signal processing library:

   ```bash
   tools/build_wdsp_macos.sh
   ```

7. Build the app:

   ```bash
   cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/qt -DLYRA_GLASS=ON
   ```

   ```bash
   cmake --build build --target lyra_glass -j8
   ```

8. Open it:

   ```bash
   open "build/Lyra Glass.app"
   ```

The radio engine shared with Lyra still uses Qt's Core and Gui libraries, which is why Homebrew installs `qt`. The interface doesn't use Qt.

The first launch tunes the signal processing to your Mac. That can take 15 minutes, and it happens only once. Leave Lyra Glass open until the message closes. When macOS asks about devices on your local network, allow it, or Lyra Glass can't find the radio. The first message and the macOS prompts may say Lyra Mac Edition. They belong to Lyra Glass. The [build guide](docs/MACOS_BUILD.md) has the details.

### Update it

Quit Lyra Glass, then get the newest code and build again:

```bash
cd ~/lyra-glass-mac
```

```bash
git pull
```

```bash
tools/build_wdsp_macos.sh
```

```bash
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/qt -DLYRA_GLASS=ON
```

```bash
cmake --build build --target lyra_glass -j8
```

**Lyra Glass on GitHub**, in the Lyra Glass menu, opens this page, so you can see what has changed.

## Before you transmit

Transmit is still being worked on, CW most of all. **Try it into a dummy load first, stay at the radio while it sends, and don't rely on Lyra Glass as your only protection.** The newest transmit changes pass their automatic tests. On a real Hermes Lite 2, the version of December 27, 2026 has been tried only with Tune and 2-Tone, into a dummy load at about half a watt. Voice at about 2 watts, and CW from the CW Console into a dummy load at about 1 watt, have been tried briefly in slightly newer versions. The timing of the CW keyer is checked on a real Mac, because GitHub's virtual Macs often wake a waiting program too late to measure it reliably.

- **CW sounds too heavy.** At 21 and 30 words per minute, the speeds measured, each dit and dah from the CW Console is 16 to 20 ms too long, and the gaps are too short by about as much. At 30 words per minute the gaps are only half as long as they should be. Only the first dit or dah of a message comes out short.
- **You can transmit outside the band.** Lyra Glass warns you with an amber frequency, but it doesn't stop you.
- **Lyra can't stop the radio if the program crashes or the connection drops.** The radio then has to stop by itself. How long that takes has not been measured.
- **SWR protection takes about a third of a second to act**, and sometimes longer. It ignores power below about 1 watt, and it acts at an SWR of 5 unless you change the limit.
- **A key or foot switch that is already down can transmit** when Lyra connects again with TX on.
- **Wait a second after Tune before you key** from a foot switch or another program. If something keys within about 28 ms of Tune going off, a steady Tune carrier can go out in place of that one transmission. A program on TCI that sends both commands back to back is the likeliest cause. Letting go of the key, MOX or Space ends it, and so does the transmit time limit, but that is 10 minutes unless you change it, and it can be turned off.

The help lists the [other known transmit faults](docs/help/LYRA_GLASS.md#known-transmit-faults).

## What's unfinished

- PureSignal and the antenna sweep have not been tested on a radio in Lyra Glass.
- Radios other than the Hermes Lite 2 have not been tried.

## Credits and license

Lyra Glass is free software under the [GNU General Public License, version 3 or later](LICENSE), with no warranty. The Deep CW model has its own license, the [GNU Affero General Public License, version 3](third_party/deepcw/LICENSE).

**Rick Langford (N8SDR)** is the author of Lyra. **Brent Crier (N9BC)** makes Lyra Glass. It also builds on WDSP by Dr. Warren Pratt (NR0V), openHPSDR Thetis, fldigi, Deep CW by e04 and other open-source work. [CREDITS.md](CREDITS.md) lists everyone, and [NOTICE.md](NOTICE.md) has the copyright and license details.
