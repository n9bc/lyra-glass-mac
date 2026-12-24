# MCP server: Lyra's tools for MCP clients

**Status:** BUILT, not yet benched (2026-11-29, branch `mcp-server`;
review fixes 2026-11-30; tool switches and the MCP settings page
2026-12-04, branch `mcp-settings`).
Operator-requested.  Transmit has to be benched into a dummy load before it
is used on the air.

Lyra runs an MCP server (Model Context Protocol, the protocol Claude Code,
Claude Desktop and other agents use to call tools) inside the engine.  A
client can read the radio, tune it, set its DSP and, when the operator allows
it, key the transmitter for a short, guarded time.

Tool names and arguments are the same as those of the Arcturus MCP server
wherever Lyra has the same feature, so prompts and agents written for one
carry over to the other.  Lyra adds transmit tools that Arcturus does not
have, behind the guard described below.

---

## 1. Where it lives

| File | What |
|---|---|
| `src/mcp/McpTool.{h,cpp}` | `Tool`, `ToolKind` (Read, Control, Transmit, Stop), `ToolResult`, `ToolRegistry`, the JSON Schema builders and `validateArguments` |
| `src/mcp/McpHttp.{h,cpp}` | A small HTTP/1.1 parser and writer, and `admit()`: the Host, Origin, Content-Type and token checks |
| `src/mcp/McpProtocol.{h,cpp}` | JSON-RPC 2.0 and MCP: `initialize`, `ping`, `tools/list`, `tools/call` |
| `src/mcp/McpServer.{h,cpp}` | The listener, the operator's switches (QSettings `mcp/`), the call log |
| `src/mcp/McpTxGuard.{h,cpp}` | The transmit guard: every MCP key-down is decided and watched here |
| `src/mcp/McpEngine.h`, `McpEngineCommon.cpp` | `EngineServices` and the helpers the tool files share |
| `src/mcp/McpEngineInstall.cpp` | `installEngineTools`: builds the guard, its engine port and the CW transcript, registers every tool, wires the TX signals to the guard |
| `src/mcp/McpToolsRead.cpp` | The read tools |
| `src/mcp/McpToolsTuning.cpp` | Frequency, offsets, mode, filter, band, receivers, view, sample rate, run, spots |
| `src/mcp/McpToolsDsp.cpp` | Audio, DSP, notches, RX EQ, recording, transmit settings |
| `src/mcp/McpToolsTransmit.cpp` | `EngineTxPort` (the guard's view of the radio) and the transmit tools |
| `src/mcp/McpCwTranscript.{h,cpp}` | The CW decoder's text, kept for `list_decodes` |

`EngineHost` builds the server last, after every service it reaches exists
(`EngineHost.cpp`, the end of the constructor), and stops it in
`shutdownServices` before TCI.  `EngineHost` also owns the console's
`TxController` now (it used to be built lazily by the facade), so MCP and the
console key through the same object.  Both are `KEEP owner=host` in
`composition_parity.txt`.  Nothing in `src/mcp` uses Qt Widgets or QML.
Everything runs on the main thread.

---

## 2. The transport

Streamable HTTP, the plain-JSON form:

- `POST /mcp` with one JSON-RPC message.  A request is answered with
  `200 application/json`; a notification or a response with `202`.
- No event stream and no sessions: no `Mcp-Session-Id` is issued, and `GET`
  and `DELETE` answer `405` with `Allow: POST`.
- `MCP-Protocol-Version`, when sent, must be one Lyra speaks (2025-11-25,
  2025-06-18, 2025-03-26, 2024-11-05), else `400`.
- A tool's own failure (bad arguments, a refusal, the radio not running) is
  a normal result with `isError: true` and `{"error": code, "message": ...}`
  as its text, the same shape Arcturus uses.  An unknown tool is JSON-RPC
  `-32602`.
- Keep-alive and pipelining work.  At most 16 connections; an idle one is
  closed after two minutes.  Bodies up to 1 MB; no chunked bodies (`501`).
- A body may hold a batch (2025-03-26; later versions send none) of at most
  16 messages, else `400` with `-32600`.  Its messages run in order until
  their answers pass 4 MB; the rest are not run, and each is answered with
  `-32600` saying so.
- The server runs on the main thread beside the radio, so it handles one
  request per event-loop pass (a client pipelining many cannot hold the
  thread), reads a connection only as far as one request needs, and stops
  reading it while more than 8 MB of its answers wait to be sent.  A request
  must arrive whole within 30 s of its first byte, else `408` and closed.  A
  connection told to close that has not gone 5 s later (its client is not
  reading) is aborted.
- A client's name and version from `initialize` are kept as printable text
  (no line breaks or control characters), at most 80 and 40 characters.
  Calls from a connection that never initialized are logged as
  `unnamed client`, never under another connection's name.

### The door

The server only listens on `127.0.0.1` (and `[::1]` where the system has
it), so no other machine can reach it.  Every request is also checked, so a
web page in a browser on the same Mac cannot use it either:

| Check | Answer when it fails | Why |
|---|---|---|
| `Host` is `127.0.0.1`, `localhost` or `[::1]` with Lyra's port | `421`, closed | DNS rebinding: a page whose name now points at 127.0.0.1 |
| `Origin`, when sent, is a loopback origin | `403`, closed | a page on another site |
| `Content-Type` is `application/json` | `415`, closed | blocks the "simple" cross-site POSTs browsers send without asking |
| `Authorization: Bearer <token>`, when the operator set a token | `401`, closed | another local program or user |

The token is compared in constant time.

---

## 3. The operator's switches

Settings, MCP: a page of its own (`Observatory/Settings/McpSettingsPane.swift`)
with three cards.

- **Server and access**: Run the MCP server, the port, the endpoint, the
  access token (with New token) and the client command, and Allow control.
- **Transmit**: Allow transmit (it asks first), the time limit, the drive
  cap, and the TX state line with Stop while MCP is keyed and Re-arm while
  MCP transmit is stopped.
- **Tools**: one switch per tool, under Read, Control and Transmit, built
  from the server's registry (a new tool shows up without a Swift change).
  While Allow control or Allow transmit is off, its group is dimmed with a
  note saying none of its tools run.

The Network page no longer has an MCP card.

Kept in QSettings under `mcp/`:

| Key | Default | What |
|---|---|---|
| `mcp/enabled` | off | listen at all |
| `mcp/port` | 47810 | 1024 to 65535 |
| `mcp/allow_control` | on | the group switch for Control tools; reads always work |
| `mcp/allow_transmit` | off | the group switch for Transmit tools, which key through the guard.  Turning it on asks first |
| `mcp/token` | empty | when set, every request needs it |
| `mcp/tx_max_seconds` | 30 | the longest MCP key-down, 1 to 120 |
| `mcp/tx_max_drive_pct` | 25 | the most drive MCP may key at, 0 to 100 |
| `mcp/tools/<name>` | on | one tool's switch; written only once the operator changes it |

### Tool switches

Every tool but `stop_transmit` has a switch.  A tool runs only while its
own switch and its group switch are on; Read tools have no group switch,
and `stop_transmit` has neither and always runs.

- A turned-off tool stays in `tools/list`.  A call to it gets the normal
  `isError` result, `{"error": "tool_disabled", "message": "turned off in
  Lyra's settings"}`, before its arguments reach the handler.  The tool
  switch is checked first, then Allow control (`not_allowed`); Allow
  transmit is the guard's (section 5, rule 1).
- `get_transmit`'s `why_refused` gives that message for a turned-off
  `set_mox`, `set_tune`, `set_two_tone` or `send_cw`, and `get_state`'s
  `mcp.tools_off` lists every turned-off tool.
- Turning a Transmit tool's switch off while it is keyed does **not** unkey:
  only new calls are refused, and the key-down ends at its time limit or
  when the client stops it (`stop_transmit`).  Turning Allow transmit off
  still unkeys at once, as before.  None of the guard's rules (section 5)
  change.

### The settings page keys

The page's keys (`src/bridge/settings_page_mcp.cpp`) are `mcp.enabled`,
`mcp.port`, `mcp.allowControl`, `mcp.allowTransmit`, `mcp.txMaxSeconds`,
`mcp.txMaxDrivePct` and `mcp.token` (empty, or the RFC 6750 token
characters, so the client command is safe to paste), and read-only
`mcp.status`, `mcp.listening`, `mcp.endpoint`, `mcp.clientCommand`,
`mcp.txState`, `mcp.txKeyed` and `mcp.txStopped`, with the actions
`mcp.stopTransmit` and `mcp.rearm` (the same guard calls the console badge
makes).  `mcp.tool.<name>` reads and writes one tool's switch (a family of
keys found by prefix, since the names come from the registry at run time),
and the action `mcp.tools` lists every tool that has a switch as `{name,
title, group, description, on}`, in registry order, the description cut to
its first sentence.  A new port is tried at once when the server is on,
even if the old one could not be had.  The pages' general `qs:<path>` key cannot write
any `mcp/` key, nor read `mcp/token` (`src/bridge/settings_qs_guard.h`):
MCP settings change only through these entries and `McpServer`'s setters.

### Backup and profiles

MCP settings belong to the Mac, not to a profile.

- `mcp/token`, `mcp/allow_transmit` and `mcp/enabled` are never exported or
  restored (`isMachineSpecificKey` in `src/backup.cpp`), so a restore can
  neither turn MCP transmit on nor plant a token.  An older backup that
  holds them is filtered the same way.
- Every other `mcp/` key, the tool switches among them, is the "MCP server"
  row of the restore checklist.
- Every backup, manual or automatic, carries each of those settings at its
  current value, even one still at its default that QSettings never held
  (`McpServer::restorableSettings`, installed with
  `backup::setExportExtras` in `EngineHost`).  So a restore always puts them
  all back.  An older backup without some of them leaves those as they are.
- Restoring the "MCP server" row takes effect at once: the Backup page's
  restore calls `McpServer::reloadRestorableSettings`, which applies each
  value through its setter (logged, clamped, and a new port restarts the
  listener), leaving the token, Run and Allow transmit alone.  A restore of
  that row alone asks for no restart.
- Loading or saving a profile never changes an `mcp/` key.

### Connecting a client

Claude Code:

```
claude mcp add --transport http lyra http://127.0.0.1:47810/mcp
```

With a token, add `--header "Authorization: Bearer <token>"`.  The Server
and access card shows the exact line with a Copy button.  Any client that speaks
Streamable HTTP connects the same way.

---

## 4. The tools

Every tool has a JSON Schema with `additionalProperties: false`; arguments
are checked before the tool runs (types, ranges, enums, unknown names), and
numbers and booleans sent as strings are accepted.  Annotations: Read tools
are `readOnlyHint`; Control tools are not destructive and say whether they
are idempotent; Transmit tools are `destructiveHint` and `openWorldHint`.

Frequencies are in Hz.  A receiver's `vfo_hz` is what the console's VFO
readout shows, and what `set_frequency`'s `hz` takes: in CW that is the
carrier, a pitch from the receiver's DDS (`dial_hz`).  Under split, RX2's
VFO is VFO B.  Left out, `receiver` is the one the console shows selected.

While transmitting, MCP never moves the transmit frequency, even inside a
band: `set_frequency` on the VFO that transmits, and `set_offsets` for
split, VFO B or XIT, are refused.  Nor does it change the TX filter:
`set_transmit`'s `tx_filter_*`, and `set_filter` while the bandwidth lock
ties the TX filter to the receive one.  The band check reads both, and
would only see a segment edge after the signal had crossed it.  A VFO move
that leaves the transmit frequency where it is (RX2, RIT, VFO A under split)
is refused only across a band edge, by the engine's own rule (bands, the
gaps between them, transverter slots), so the engine's guard (which unkeys)
is never reached.  Band, mode, sample rate, profile and stream changes are
refused while transmitting too.  "Transmitting" here is anything keyed or
armed to key: MOX, TUNE, 2-Tone or noise, QSK CW, a key-down still inside
its TR delay, a console CW message from the moment its keyer starts, or an
MCP key-down.  Every check runs before any engine call.

Frequencies the tools take run from 1 to 2,147,483,647 Hz.  A transverter
readout above that (13 cm and up) is reported but cannot be written back;
`tune_to_spot` refuses a spot above it (a QO-100 spot, for one) rather
than let the 32-bit VFO wrap.

Values a tool reports can be sent back under the same key and scale:
`get_state`'s `agc` is `Off`, `Fast`, `Medium` or `Slow`, and its
`squelch_level` is 0 to 100, as `set_dsp` and `set_audio` take them.

A receiver's `s_meter_dbm` and `snr_db` are null unless the radio streams
and the meter reads above -140 dBm: with no stream the meter holds its last
value or its floor.  `list_decodes`'s `wpm` is what the console's WPM
readout shows, from whichever engine drives it (Classic or Deep CW).
Its `decoder.deep_cw` says whether the Deep CW model loaded (and why
not) and the blank penalty in use.  Its `source` says where RX1's IQ
comes from: `radio` (with `iq_recording` while a capture runs) or
`iq_playback` (the file, `position_s` into it and the loop `pass`), so
copy read during an `LYRA_IQ_PLAYBACK` replay can be lined up with the
file.  `labels_file` names the Deep CW labels JSONL being written, if
any.  `get_transmit`'s
`band_plan_warning` is the guard's own check (section 5, rule 9), so it
names what the guard refuses on.

### Read

| Tool | What |
|---|---|
| `get_state` | The radio and both receivers: frequency, mode, filter, offsets, front end, DSP, audio, telemetry, a transmit summary, MCP's own state, station, profile, recording |
| `get_transmit` | Transmit's settings and state: drive, tune drive, mic, TX filter, protections, the rack, the TX frequency and band plan warning, meters while keyed, the guard's state and why each transmit tool would be refused now |
| `get_puresignal` | PureSignal as it stands, read only |
| `list_signals` | Signals found in a receiver's spectrum, strongest first, with SNR over the floor |
| `get_spectrum` | The spectrum as `[hz, level]` points |
| `list_dx_cluster` | The DX cluster feed's state and its spots; nothing is sent to the node |
| `list_decodes` | The CW decoder's text, engine (Classic / Deep CW), IQ source and the QSO it is following |
| `get_propagation` | Solar data and each band's rating |
| `list_radios` | What discovery knows; never starts a scan |
| `get_log` | The end of the app's log, filtered, with the MCP token, passwords and email addresses redacted.  The search runs newest first for at most 50 ms (`searched_lines` says how far it got); a `pattern` runs under PCRE2's match limits, and one starting with `(*` (which could lift them) is refused |

### Control (refused when the operator turns control off, or the tool's own switch)

| Tool | What |
|---|---|
| `set_frequency` | A receiver's VFO (as its readout shows it), the panadapter centre, RX1's CTUN |
| `set_offsets` | RIT, XIT (±9999 Hz), split, VFO B |
| `set_mode` | A receiver's mode |
| `set_filter` | A receiver's passband, by width or by edges from the dial (no presets: they live in the Swift console) |
| `set_band` | A receiver's band, from band memory; 6 m only on a Protocol 2 rig, as the console offers it |
| `set_receiver` | RX2 on or off |
| `select_receiver` | Which receiver the console's controls act on |
| `set_view` | RX1's panadapter zoom, 1 to 16 |
| `set_sample_rate` | The IQ rate, 96, 192 or 384 kHz (the stream restarts) |
| `set_running` | Start or stop receiving, as the console's Start/Stop does (without its network scan) |
| `tune_to_spot` | Tune to a kept spot by call: the one `list_dx_cluster` lists, even while the display shows RBN's |
| `set_audio` | Volume and mute per receiver; AF gain, pan, squelch and binaural, which both receivers share |
| `set_dsp` | AGC, noise blanker, SNB, noise reduction (classic methods or neural), auto notch, APF; one setting for both receivers |
| `set_notches` | RX1's manual notches by RF frequency, at most 64; an empty call answers the list |
| `set_eq` | The receive EQ (one curve for both receivers): on, preamp, 10 bands at ±15 dB; an empty call answers it |
| `set_recording` | The session recorder, as its record button does |
| `set_transmit` | Transmit's settings: drive, tune drive, mic gain, monitor, TX filter, profile, the rack.  It never keys.  Drive above MCP's drive cap is refused, and SWR protection and ATT-on-TX can be turned on but never off.  A profile load is refused while transmitting, over unsaved changes, when the profile would have TUNE key above the cap (and above where it keys now), or when it would turn the TX timeout off or lengthen it; it never starts the profile's companion program, which only the operator's own pick does |

### Transmit (refused unless the operator allows MCP transmit and the tool's own switch is on)

| Tool | What |
|---|---|
| `set_mox` | `{on, seconds?}`: MOX for at most the limit |
| `set_tune` | `{on, seconds?}`: TUNE, at the tune drive |
| `set_two_tone` | `{on, seconds?}`: the 2-Tone test |
| `send_cw` | `{text}` sends CW at the keyer's speed; `{stop: true}` aborts |
| `stop_transmit` | Releases whatever is keyed, whoever keyed it, and leaves VOX alone.  Never refused |

Each answers at once with the guard's state (`requested`, then `on_air`
once the radio shows it), or a refusal with a code.  `get_transmit` shows
how it goes.

### Left out

The logbook, satellites, decoders other than CW, diversity and
`take_picture`: Lyra does not have them, or has them only in the Swift
console, where the engine cannot reach them.

---

## 5. The transmit guard

`TxGuard` decides every key-down and watches every one it grants.  It
reaches the radio only through `TxPort` (`EngineTxPort` in the app, a fake
in `scratch/test_mcp_tx_guard.cpp`), and keys only through the console's own
path: `TxController::press` for MOX, TUNE and 2-Tone, `HL2Stream::sendCw`
for CW.  Unkeying is `press(PttUp)` (an unconditional key-up, which also
catches a key-down still inside the TR delay), then `releaseKeys()`, then
`abortCw()`; VOX is left as it is.  On the air, `releaseKeys()` leaves TUNE
and 2-Tone to the engine, which disarms them on the MOX-off edge after the
keyup's tail: disarming them sooner would cut the tone and move the carrier
with the transmitter still keyed, and pass mic audio at the main drive for
that tail.  A key-down released inside the TR delay has no such edge
coming, so `releaseKeys()` disarms it at once; otherwise the next MOX would
key the tune carrier.

When another source (a PTT, TCI, serial) keys MOX over MCP's key-down, the
radio is theirs: the guard ends its key-down and blocks, but does not unkey
that source, whose PTT acts on edges and would not key again.  Only what
MCP armed is released (`TxPort::releaseOwn`: TUNE or 2-Tone disarmed, its
CW aborted).

A P2 rig's keyer raises MOX itself while it sends CW, as a Manual-source
key, so MOX from the Manual source does not end MCP's CW; MOX from any other
source does.

### Before a key-down, all of these must hold

1. The operator allows MCP transmit, and has not stopped it since.
2. The server is running.
3. The radio streams and data flows.
4. The console's TX switch is on.  It is off at every launch and never saved.
5. Nothing else is keyed or armed to key: MOX, TUNE, 2-Tone, the noise
   generator, CW or PTT from any source.
6. VOX is off.  It would key on voice under MCP's key-down.  MCP never
   changes VOX itself.
7. No TX inhibit, SWR trip or TX lockout.  A key or foot switch still held
   after TX comes on counts as a lockout.
8. The mode suits the tool: `send_cw` CWL or CWU, `set_mox` not CW,
   `set_two_tone` an SSB or data mode.
9. The band plan has no warning for where and how it would transmit: the
   same check as the console's out-of-band banner, with the TX passband
   edges, split, XIT and transverters; in SSB and data the carrier on the
   dial too (TUNE's zero-beat), in CW the carrier the keyer keys, and for
   2-Tone its tones as well (700 and 1900 Hz from the carrier, made after
   the TX filter, so a narrow filter does not hold them in).  MCP enforces
   it even when the operator has turned the console's banner off, and with
   the band plan region NONE it holds to the US table.
10. The drive it would key at is at most MCP's drive cap: the drive for MOX
   and 2-Tone; for TUNE the tune drive (while TUNE is armed, also what it
   really keys at); for CW the power it keys at, as the voice drive of the
   same power.  On the Hermes-Lite 2 (Protocol 1) voice, TUNE and 2-Tone
   go through the IQ fixed gain as well as the drive byte, so their RF goes
   as the square of the drive scale, while the keyed CW carrier skips that
   gain: CW at drive d is as hot as voice at sqrt(93.75 d) %.  At the
   default 25 % cap, MCP CW keys at no more than about 6.7 % drive.  On
   Protocol 2 both go through the drive byte alone.
11. A second has passed since the last MCP key-down ended.
12. `send_cw`: at most 200 characters the keyer can send, short enough to
    finish within the limit at the keyer's speed and weight (a heavier
    weight lengthens the marks), plus half a second for its PTT lead and
    hang.

### While keyed (checked on every TX signal and every 100 ms)

It unkeys at once when:

- the time is up.  The limit counts from key-down; asking again for the same
  kind sets a new end from now, never past the limit;
- the drive rises above the cap;
- the band plan objects, because the frequency or mode changed;
- the operator turns MCP transmit off, or the server stops;
- the key-down is not seen within 1.5 s.

It unkeys and blocks MCP transmit until the operator re-arms when:

- the radio stops streaming, or the console's TX switch goes off;
- TX inhibit, an SWR trip or a lockout acts;
- VOX comes on, or another source keys or arms a test signal (another
  source's MOX is left keyed, as above);
- the transmitter drops without MCP asking (the TX timeout, PTT);
- the operator presses MOX, TUN, 2-Tone, VOX or PTT on the console;
- the operator presses Stop on the console's MCP badge.

`TxController::pressed` reaches the guard on a direct connection, so the
guard can tell its own presses from the operator's.  Every other TX signal
reaches `poll()` queued, so a check never runs inside the engine's own
setter.

### Known limits

- A console CW message sent while MCP's CW is sending goes to the same
  keyer.  The guard cannot tell the two apart: it ends when the keyer goes
  idle or at its limit, and aborting at the limit stops the console's
  message too.
- A program that keys as the console's own (Manual) source, such as CAT,
  while MCP is keyed is not seen as another source: the guard sees only the
  MOX it already holds.  That program's key-up then ends MCP's key-down and
  blocks MCP transmit.
- The CW drive equivalence (rule 10) is exact at a neutral PA gain; at
  another per-band PA gain it is approximate.

### What the operator sees

The console's top bar has an MCP badge: hidden when the server is off,
`MCP` when it runs, amber `MCP TX ARMED` when transmit is allowed and the TX
switch is on, red `MCP ON AIR <kind> <n>s` with a Stop button while keyed,
and `MCP TX STOPPED` with Re-arm while blocked.

### The log

Every call is logged as `[mcp] client tool args -> ok (N ms)` or
`-> refused: code - message`.  Every request, key-down and key-up is logged
as `[mcp-tx] ...`.  `get_transmit` keeps the last 20 guard events.

---

## 6. Tests

| Test | What |
|---|---|
| `test_mcp_core` | The HTTP parser, the door, JSON-RPC and MCP, argument checking, the batch limits, client names kept printable |
| `test_mcp_tx_guard` | Every refusal, the limits, extension, cooldown, CW timing by speed and weight, CW held to the cap at its keyed power, 2-Tone's tones in the band check, every way a key-down ends, another source's PTT taking over, blocking and re-arming, the destructor unkeying |
| `test_mcp_server` | The server end to end over loopback: the door, the protocol, pipelining, each call named by its own connection's client, the switches reaching the guard, the tool switches (refused but listed, group switch as master, a transmit tool turned off mid key-down left keyed), persistence, the backup's settings and a restore applied live |
| `test_settings_qs_guard` | No `mcp/` key written, nor `mcp/token` read, through the settings pages' `qs:` key |
| `test_backup_mcp` | The never-restored keys left out of export and restore, the "MCP server" section, settings at their defaults exported and restored, older backups, profiles leaving `mcp/` alone |
| `McpBadgeTests` (Swift) | Every state of the console's badge |
| `McpSettingsPaneTests` (Swift) | The MCP page's tool list, its grouping, the dimmed-group notes, the token helpers |

None of them keys a radio.

### Bench before use

`tools/mcp_bench.py` (Python standard library only) is the bench client:
`python3 tools/mcp_bench.py state` summarises get_state and get_transmit,
`call <tool> '<json>'` runs one read or control tool, `tune --seconds N`
keys one TUNE, and `sweep --from A --to B --step S --seconds N
[--stop-watts W]` keys TUNE at each tune drive from A to B percent.  It keys
only through `set_tune`, never in CWL/CWU, and only when `why_refused.tune`
is clear.  It polls once a second, calls `stop_transmit` on a read error, an
SWR trip or a key-down past its seconds + 2, and ends every keying command by
checking nothing is keyed.  A token, if set, comes from `LYRA_MCP_TOKEN`
(or `--token-env NAME`) and is never printed.

1. Into a dummy load, with a wattmeter.  Allow MCP transmit, turn the
   console's TX switch on, and from the client run `set_tune {on: true,
   seconds: 5}`.  Check the badge counts down and TUNE drops at 5 s.
2. `set_mox` with no `seconds`: drops at the time limit.
3. While MCP is keyed, press MOX on the console: TX drops and the badge
   shows `MCP TX STOPPED`.  Every further MCP key-down is refused until
   Re-arm.
4. Set the drive slider above MCP's cap: `set_mox` is refused.  Raise it
   while keyed: TX drops.
5. Tune outside the band: refused.  Tune across the edge while keyed: TX
   drops.
6. `send_cw {text: "TEST"}` in CWU: sends and ends by itself.
   `send_cw {stop: true}` aborts a long one.
7. Turn off "Allow MCP clients to transmit" while keyed: TX drops.
8. Quit Lyra while keyed: TX drops.
9. While MCP's TUNE is on, press the foot switch: the tune carrier stops,
   the radio stays keyed until the foot switch is released, and the badge
   shows `MCP TX STOPPED`.
10. In CWU at 10 % drive, `send_cw` is refused (as hot as 31 % voice
    drive); at 6 % it sends.  On the wattmeter, CW at 6 % should read about
    what TUNE reads at a 24 % tune drive.
11. In USB with the TX filter's high edge at 1500 Hz and the dial 1700 Hz
    below the band's upper edge, `set_two_tone` is refused (its 1900 Hz tone
    would fall outside the band) while `set_mox` is allowed.
12. While MCP's `set_tune {on: true, seconds: 10}` is keyed, turn `set_tune`
    off in Settings, MCP, Tools: TUNE stays on until its 10 s, and the next
    `set_tune` is refused with `tool_disabled`.
