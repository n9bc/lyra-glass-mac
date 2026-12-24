# Credits — Lyra-cpp

## Lyra Mac Edition and Lyra Glass

**Both Mac apps are built on Lyra by Rick Langford (N8SDR), and
exist because of Rick's hard work.**  Rick created Lyra: the radio
engine, the receive and transmit design, and the features the Mac
apps carry over all began there.  The logbook is ported from
SDRLoggerPlus, also by Rick and contributors.

- **Rick Langford (N8SDR)** — creator and author of Lyra.
  https://github.com/N8SDR1/Lyra-SDR-cpp
- **Brent Crier (N9BC)** — the Mac versions: Lyra Mac Edition and
  Lyra Glass.

Everyone credited below for Lyra is credited for the Mac apps too.

---

## Project author

- **Rick Langford (N8SDR)** — project author, primary
  developer, bench operator.  Built Lyra-cpp on his Hermes
  Lite 2+ across daily bench cycles + field testing.

---

## Upstream open-source projects

Lyra-cpp would not be possible without these GPL-compatible
upstream open-source projects.  See [NOTICE.md](NOTICE.md)
for the full attribution detail.

### openHPSDR Thetis — TX baseline architecture

Lyra-cpp ports the TX baseline architecture (ChannelMaster
orchestration layer, audio mixer, TX interleave) from the
openHPSDR Thetis project.  Specific source: the **MI0BOT
OpenHPSDR-Thetis fork**, version 2.10.3.13, which bundles the
upstream ramdor mainline with Reid's HL2-specific modifications.

#### Core architecture & modern maintainers

- **Richie Samphire (ramdor)** — maintainer of the primary
  Thetis GitHub repository.  Responsible for the modern
  ongoing development, C-runtime optimizations, and software
  releases tailored for high-end transceivers (Apache Labs
  ANAN family etc.).
  https://github.com/ramdor/Thetis
- **Laurence Barker** — key developer for contemporary
  Thetis variants.  Author of the Thetis User Manual that
  ships with the application.

#### Hardware integration & branch maintainers

- **Reid (MI0BOT / GI8TME)** — maintainer of the mi0bot
  OpenHPSDR-Thetis fork.  Heavily modified and ported the
  upstream codebase to provide native functionality,
  firmware emulations, and I2C controls for the Hermes
  Lite 2 / 2+ open-hardware SDR ecosystem.  **Lyra-cpp's
  TX baseline ports specifically from this fork**, which
  is why Reid's HL2-specific work is foundational to
  Lyra-cpp's HL2/HL2+ TX path.
  https://github.com/mi0bot/OpenHPSDR-Thetis

#### Foundational DSP & base code contributors

- **Dr. Warren Pratt (NR0V)** — author of the foundational
  WDSP (Warren's Digital Signal Processing) library that
  drives the spectrum/FFT processing, filtering, and
  underlying DSP math the entire openHPSDR family
  (including Thetis and Lyra-cpp) relies on.  Also the
  author of the ChannelMaster core code (cmaster.c,
  aamix.c, ilv.c) that Lyra-cpp's TX baseline ports.
  Separately credited below as Lyra-cpp's RX DSP engine
  author.
- **The TAPR / OpenHPSDR development team** — the
  historical project group that maintained the transition
  from PowerSDR to OpenHPSDR-Thetis, providing the
  long-running open-source foundation.  TAPR (Tucson
  Amateur Packet Radio) hosts the openHPSDR project
  infrastructure.
  https://www.tapr.org/ — https://openhpsdr.org/

### WDSP — DSP algorithm library

- **Dr. Warren Pratt (NR0V)** — author of the WDSP DSP
  engine used by Lyra-cpp for the RX audio chain (NR,
  AGC, ANF, LMS, NB, AEPF, bandpass, demod, panel pan)
  and the TX audio chain (ALC, leveler, compressor,
  CFC, PHROT).  PureSignal (v0.3) will additionally port
  WDSP's calcc.c and iqc.c.  WDSP is GPL v3+.
  https://github.com/TAPR/OpenHPSDR-wdsp

### fldigi — CW (Morse) receive decoder

Lyra-cpp's RX CW decoder is a faithful, no-drift port of the
CW *receive* chain from **fldigi** (mixer → overlap-add FFT
low-pass → magnitude → decimate → adaptive slicer → timing
FSM → Morse lookup).  fldigi is GPL v3+.

- **Dave Freese (W1HKJ)** — author and maintainer of fldigi,
  including the CW modem (`cw.cxx`/`morse.cxx`), the
  overlap-add FFT filter (`fftfilt.cxx`), and the running-mean
  helpers (`filters.h`) that Lyra-cpp's decoder ports.
- **Lawrence Glaister (VE7IT)** — author of fldigi's adaptive
  CW speed-tracking algorithm, which Lyra-cpp ports verbatim.
  http://www.w1hkj.com/ — https://sourceforge.net/projects/fldigi/

### Deep CW — neural CW (Morse) decoder

Lyra-cpp's optional neural CW decode engine runs the **DeepCW**
model by **e04** (spectrogram → neural network → CTC), via
**ONNX Runtime** (Microsoft, MIT).  The model is AGPL-3.0-only and
is not part of Lyra's source tree — see [NOTICE.md](NOTICE.md).
  https://github.com/e04/web-deep-cw-decoder

- **e04** — author of DeepCW: the model, its training and the ONNX
  export Lyra loads.
- **Brent Crier (N9BC)** — Lyra's streaming front end around it
  (decimator, spectrogram, frame-timed commit, tone lock, speed
  estimate).

### SDRLoggerPlus — the logbook

Lyra's native logbook (`Observatory/LoggerCore/` and
`Observatory/LoggerUI/`) ports the behaviour of **SDRLoggerPlus**,
which is MIT licensed.  See [NOTICE.md](NOTICE.md) for its copyright
notice and license text.

- **Rick Langford (N8SDR)** and the SDRLoggerPlus contributors —
  authors of SDRLoggerPlus.
- **Brian Keating (EI6LF)** — author of Log4YM, the public-domain
  logger SDRLoggerPlus began from.
  https://github.com/brianbruff/Log4YM
- **Jim Reisert (AD1C)** — author of the Country Files data
  (`cty.dat`) that came with it.  https://www.country-files.com/

### NASA Blue Marble and Black Marble — the rotor globe, the 2D map and the Grid Tracker

The day and night maps on the logger's rotor globe are NASA Earth
Observatory images, which are in the public domain, as packaged by the
MIT-licensed three-globe project.

Close up, the 2D map and the Grid Tracker fetch the same images from NASA as
tiles. We acknowledge the use of imagery provided by services from NASA's
Global Imagery Browse Services (GIBS), part of NASA's Earth Science Data and
Information System (ESDIS).

---

## Reference projects (cross-checked, not source-incorporated)

These projects are referenced in Lyra-cpp's investigation
trail but **no code is incorporated from them**:

- **DeskHPSDR** (Heiko, DL1BZ) — first-class HPSDR host for
  Hermes Lite 2 / BrickSDR and Protocol 2.  Cross-checked
  for P2 RX/TX, Brick / Angelia DDC maps, PureSignal host
  dataflow, analog filter / Band Volts, and portable I/O.
  Lyra studies the published behaviour, then writes
  Lyra-native code — nothing is copied from DeskHPSDR.
- **pihpsdr** (John Melton, G0ORX) — used as a cross-
  reference for HL2 protocol verification during the
  PA-enable + ATT-on-TX reconcile work (see CLAUDE.md
  §15.26 for the cross-reference investigation trail).
  https://github.com/dl1ycf/pihpsdr
- **Quisk** — additionally cross-referenced for HL2 C&C
  register decoding during the same investigation.
  https://github.com/jimahlstrom/quisk
- **linHPSDR** — additionally cross-referenced for HL2
  protocol fidelity verification.
- **Hermes Lite 2 gateware** (Steve Haynal, KF7O +
  community) — the HL2 FPGA gateware itself.  Lyra-cpp
  reads the gateware RTL (`hl2b5up_ak4951v4` variant) as
  ground truth for HL2+ AK4951 wire-byte semantics; no
  gateware code is ported into Lyra-cpp (Lyra-cpp is the
  host software, not the gateware).
  https://github.com/softerhardware/Hermes-Lite2

---

## Testers and field operators

- **Rick Langford (N8SDR)** — primary tester and bench operator.
- **Brent Crier (N9BC)** — co-contributor and tester (Python
  predecessor through the C++ rebuild).
- **Timmy Davis (KC8TYK)** — tester (v0.1 tester flight).
- **W5UDX** — DSP2024P Plate Reverb presets and verification.

Anyone who contributes field reports or bench data will be
credited here with their consent.

---

## Special thanks

- **Heiko (DL1BZ)** — again, and especially: DeskHPSDR is
  the working Protocol 2 / Brick reference we keep coming
  back to, and Heiko has been generous with time, builds,
  and straight talk whenever Lyra needed a sanity check.
- **Anton (linoobs)** — BrickSDR / Brick3SDR FPGA images
  and flash help so operators can run Protocol 2 (the
  layout Lyra actually transmits on).
- The **openHPSDR community** — for keeping HPSDR Protocol
  alive and documented over many years.
- **TAPR** — for hosting the openHPSDR project
  infrastructure and the Thetis source repositories.
- **Dr. Warren Pratt (NR0V)** — for WDSP itself + the
  ChannelMaster core code, which together form the DSP
  and TX-orchestration heart of every modern HPSDR-class
  SDR application.
- **Reid (MI0BOT / GI8TME)** — for the HL2-specific work
  that makes Hermes Lite 2 / 2+ first-class on every
  HPSDR app including this one.
- **Richie Samphire (ramdor)** — for maintaining and
  modernizing Thetis, which provides the proven TX
  baseline Lyra-cpp ports.
- **Laurence Barker** — for contemporary Thetis
  development and the Thetis User Manual.
- **Hermes Lite 2 community** — for the open hardware
  that this project transmits on.
