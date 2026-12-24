# Lyra Mac Edition

Lyra Mac Edition ("Lyra" for short) is a software-defined radio console for the Hermes-Lite 2. This glossary covers its MCP server (how an outside agent reads, controls and keys the radio, and how the operator decides what that agent may do) CW Skim (how Lyra finds and names the CW stations on the band by itself), how the console shows spots and its top bar, and spurs (the steady carriers made in the shack, and how Lyra cancels them).

## Language

### People and programs

**Operator**:
The licensed person at the Mac who owns the radio and every decision about what an MCP client may do with it.
_Avoid_: User, owner, admin

**MCP server**:
The part of Lyra that offers its tools to MCP clients on this Mac.
_Avoid_: API, agent server, Lyra MCP

**MCP client**:
A program on the same Mac that calls Lyra's tools, such as Claude Code or another agent.
_Avoid_: Agent, bot, AI, caller

### Tools

**Tool**:
One named thing an MCP client can ask Lyra to do or tell, such as `get_state` or `set_mox`.
_Avoid_: Command, function, endpoint

**Tool group**:
The family a tool belongs to: Read (looks only), Control (changes receive or transmit settings, never keys) or Transmit (keys the transmitter). `stop_transmit` belongs to no group.
_Avoid_: Kind, category, tier

**Group switch**:
The operator's master switch for a whole tool group: Allow control for Control, Allow transmit for Transmit. Read has none.
_Avoid_: Permission, master toggle

**Tool switch**:
The operator's switch for one tool. A tool runs only when its tool switch and its group switch are both on; every tool switch starts on, and `stop_transmit` has none.
_Avoid_: Tool toggle, per-tool permission, enable flag

**Turned-off tool**:
A tool whose tool switch is off. It stays listed to MCP clients, and a call to it is refused with the reason.
_Avoid_: Hidden tool, removed tool, disabled tool

### Transmitting

**Transmit guard**:
The rules every MCP key-down must pass before it starts and keeps passing while it lasts.
_Avoid_: TX lock, safety, interlock

**Key-down**:
One stretch of transmitting that an MCP client asked for, from keying to unkeying.
_Avoid_: Transmission, TX session, keying event

**Transmit limits**:
The operator's two bounds on every key-down: the time limit (the longest it may last) and the drive cap (the most drive it may use).
_Avoid_: TX caps, safety limits

**Stop**:
The operator ending MCP transmit at once; it stays stopped until the operator re-arms it.
_Avoid_: Kill, abort, emergency stop

**Re-arm**:
The operator letting MCP clients transmit again after a Stop.
_Avoid_: Reset, resume, unlock

### Settings

**Access token**:
The secret an MCP client must send when the operator has set one.
_Avoid_: Password, API key, bearer

**Never-restored setting**:
An MCP setting that a backup never carries and a restore never sets: the access token, Allow transmit and Run the server.
_Avoid_: Machine-specific key, excluded key, private setting

### CW Skim

**CW Skim**:
Lyra's built-in skimmer: it decodes every CW signal in the skim span at once with the Deep CW engine and turns the callsigns it hears into skim spots. It runs only on this Mac and feeds no outside network.
_Avoid_: CW Skimmer (another product's name), RBN, skimmer node

**CW Decoder**:
The panel that copies the one CW signal the operator has tuned, with either the Classic or the Deep CW engine. It is separate from CW Skim.
_Avoid_: Skimmer, CW Skim

**Deep CW**:
The neural CW decode engine (e04's model), used by both the CW Decoder and CW Skim.
_Avoid_: DeepCW engine, DeepFist (its retired predecessor), neural decoder

**CW segment**:
The CW part of the operator's current band, as Lyra's US band plan defines it, for example 7.000 to 7.125 MHz on 40 m.
_Avoid_: CW portion, CW sub-band, CW window

**Skim span**:
The part of the CW segment that the main receiver's span covers right now. It moves as the operator tunes and is empty when they tune outside the CW segment.
_Avoid_: Skim range, skim band, passband

**Skim spot**:
A spot made by CW Skim from a callsign it decoded on the air here. It is drawn in its own operator-chosen color, so it is never mistaken for a cluster or network spot.
_Avoid_: Decoded spot, skimmer spot, local spot

**CW Skim panel**:
The panel that shows CW Skim at work, with two tabs: Live (the signals being decoded now) and Spots (the skim spots).
_Avoid_: Skimmer window, skim list, decode panel

**Skim row**:
One signal CW Skim is following, shown on the Live tab at its frequency with its decoded text running live. It dims after 30 seconds of silence and goes away after 2 minutes; its skim spot, if any, lasts longer.
_Avoid_: Lane, channel, slot

**Known call**:
A callsign Lyra has already learned is real, from its learned-calls list.
_Avoid_: Verified call, good call, SCP call

### Console and spots

**Top bar**:
The strip across the top of the console: power and radio, profile, TX DSP, tools, apps, MCP badge, recorder, clocks and Settings.
_Avoid_: Top panels, header, toolbar

**Top bar layout**:
The operator's choice of which chips the top bar shows, set chip by chip in Settings, Visuals. It belongs to the Mac, not to a profile.
_Avoid_: Toolbar config, bar preset

**Panel**:
A tool's own window or dock, such as the Speech panel or the CW Skim panel, opened from the top bar.
_Avoid_: Top panel (that is the top bar)

**Console section**:
One block of the console window: Main VFO, Sub VFO, the VFO centre column, a column section such as Band, Filter or AGC, the display, or the transmit deck. The top bar and status bar are not sections.
_Avoid_: Card, tile, widget

**Floating section**:
A console section the operator has floated out of the console into its own widget-style window, to sit anywhere on the Mac desktop. Docking it puts it back in its place in the console.
_Avoid_: Widget (Apple's desktop widgets are something else), pop-out, Panel (that is a tool's window)

**Desktop layout**:
Where every floating section and open panel sits, and which panels are open, restored when Lyra starts. It belongs to the Mac, not to a profile.
_Avoid_: Arrangement, workspace, window layout

**Spot label**:
The chip drawn on the spectrum at a spot's frequency: a cluster spot, a skim spot, the operator's own spot, or a landmark.
_Avoid_: Spot chip, marker, tag

**Landmark**:
A fixed, named frequency shown as a spot label, such as an NCDXF beacon or a watering hole.
_Avoid_: Static spot, beacon spot

**Staircase**:
The steps, at most five, that spot labels step down into so that no two overlap. How many steps there are room for follows the spectrum's height.
_Avoid_: Rows, lanes, stacking

**Overflow count**:
The "+N" that stands in for spot labels the staircase has no room for; hovering over it names them.
_Avoid_: More badge, hidden spots

**SDRLogger+**:
The operator's logger, linked to Lyra over TCI. It is the only judge of what has been worked.
_Avoid_: SDRLoggerPlus, the logger, the log app

**Worked spot**:
A spot whose station SDRLogger+ says is already worked: a dupe while a contest is running, otherwise worked on this band. It is drawn dimmed and stays clickable.
_Avoid_: Logged spot, old spot

**Dupe**:
A station already worked in the running contest on this band (and mode, where the contest counts modes apart).
_Avoid_: Duplicate, repeat

### Engine

**Engine host**:
The engine object that builds every engine service, wires them, starts the radio layer and stops everything in the quit order.
_Avoid_: Composition root, app controller

**Quit order**:
The declared list of stop steps the engine host runs when Lyra quits; a step runs only if its start ran.
_Avoid_: Teardown handlers, shutdown sequence

### Spurs

**Spur**:
An unwanted steady carrier made near the radio (by the radio, the Mac, a power supply or other gear in the shack), not a signal on the air. A spur is still there with the antenna swapped for a dummy load.
_Avoid_: Birdie, DC spike, noise, interference, oscillation

**Spur comb**:
A family of spurs from one source, evenly spaced across the band, which all move together when the source drifts.
_Avoid_: Harmonics, spur family, spur train

**Suggested spur**:
A spur or spur comb Lyra found by itself and is offering to the operator. Lyra does nothing to it until the operator confirms it.
_Avoid_: Candidate, detected spur

**Confirmed spur**:
A spur or spur comb the operator has confirmed. Lyra follows it as it drifts and cancels it, until the operator forgets it.
_Avoid_: Known spur, saved spur, active spur

**Spur cancelling**:
Taking a confirmed spur out of what the radio receives while keeping a signal underneath it readable: a steady spur is subtracted, and a wobbling spur comb tooth gets a steered notch.
_Avoid_: Nulling, spur removal, spur notching

**Notch**:
Cutting out everything in a band of frequencies the operator chose, whatever is in it. It is not spur cancelling.
_Avoid_: Notch filter (when spur cancelling is meant)

**Steered notch**:
A narrow notch on one tooth of a spur comb that moves to wherever the comb's other teeth say that tooth is right now, so it follows the wobble. It is part of spur cancelling; the operator never places it.
_Avoid_: Tracking notch, moving notch, auto-notch

## Relationships

- An **Operator** runs one **MCP server**; any number of **MCP clients** may call it.
- Every **Tool** except `stop_transmit` is in exactly one **Tool group** and has one **Tool switch**.
- A **Tool** runs only when its **Tool switch** is on and its **Group switch** (if its group has one) is on.
- Turning a Transmit tool's **Tool switch** off refuses new calls but lets a running **Key-down** finish at its time limit or when the client stops it. Turning **Allow transmit** off ends any **Key-down** at once.
- Every **Key-down** passes the **Transmit guard** and is held to the **Transmit limits**.
- MCP settings belong to the Mac, not to a profile: loading a profile never changes them.
- **CW Skim** skims only the **Skim span**, so only the band in use and only while the operator is tuned in its **CW segment**.
- **CW Skim** pauses while the radio transmits and resumes on unkey.
- Every **Skim spot** comes from **CW Skim**; the **CW Decoder** makes none.
- A decoded callsign becomes a **Skim spot** at once if it is a **Known call**; otherwise only after it is heard twice on the same frequency within a few minutes, and only if its prefix is a real DXCC prefix in Lyra's prefix table.
- A **Skim spot** lasts 10 minutes after CW Skim last heard it. While it is heard it shows the skim color, even if a cluster spot names the same call.
- A **Spot label** for a cluster or skim spot shows its station's country flag left of the call; a call Lyra cannot place gets none. Own spots and **Landmarks** carry no flag.
- A **Spot label** takes the highest step of the **Staircase** where it fits. When no step has room, **Worked spots** give way first, then the oldest spots, to the **Overflow count**.
- Every chip can be hidden from the **Top bar layout** except power, and the MCP badge while an MCP client holds a **Key-down**. A hidden tool chip stays reachable from the Tools menu.
- The operator sets the most **Spot labels** shown at once; past that, **Worked spots** and then the oldest go to the **Overflow count**.
- Only **SDRLogger+** decides whether a spot is a **Worked spot**; Lyra keeps no log of its own for this.
- Lyra cancels only **Confirmed spurs**; a **Suggested spur** is never cancelled until the operator confirms it.
- A **Console section** is either docked in the console or a **Floating section**, never both. While it floats, the rest of its column closes up; docked again, it returns to its own place.
- Loading a profile never changes the **Desktop layout**.
- Minimising the console leaves every **Floating section** on the desktop; hiding Lyra hides them all.
- The console's keys (F1 to F12, tuning, MOX) work the same while a **Floating section** is the front window.
- A **Floating section** whose saved screen is gone at startup moves to the nearest screen still connected; it stays floating.
- A **Confirmed spur** stays confirmed across restarts and belongs to the station, not to a profile.
- **Spur cancelling** happens before everything else that listens, so the audio, the panadapter, the waterfall and **CW Skim** all receive the signal with the spur already gone.
- A signal that keys on and off, such as a CW station, is never a **Suggested spur**.

## Example dialogue

> **Dev:** "The operator turned off `set_band`. Will Claude Code still see it?"
> **Domain expert:** "Yes. It's a **Turned-off tool**: still listed, and a call to it is refused with 'turned off in Lyra's settings'."
> **Dev:** "And if Allow control is off but `set_band`'s **Tool switch** is on?"
> **Domain expert:** "Refused too. Both switches have to be on. The **Group switch** is the master."
> **Dev:** "Claude is keying with `set_tune` and the operator turns `set_tune` off. Does the radio drop?"
> **Domain expert:** "No. The **Key-down** runs to its time limit or until the client stops it; only new calls are refused. Turning **Allow transmit** off is what drops it at once, or pressing **Stop**."
> **Dev:** "Does restoring a backup turn transmit back on?"
> **Domain expert:** "Never. Allow transmit is a **Never-restored setting**, like the token and Run the server."

## Flagged ambiguities

- "Settings" was used for two things: the **MCP settings** (the switches, limits and token that decide what MCP clients may do) and the radio's own settings that Control tools change (frequency, mode, DSP and so on). Say "MCP settings" for the first and "radio settings" for the second.
- "Disabled" was used both for a **Turned-off tool** and for a group whose **Group switch** is off. A turned-off tool is about its own **Tool switch**; say "Allow control is off" or "Allow transmit is off" for the group.
- "Skimmer" was used for CW Skim, for the RBN network and for another program called CW Skimmer. Say **CW Skim** for Lyra's own.
- "Top panels" was used for the **Top bar**. The tool windows it opens are **Panels**.
- "Widget" was used for **Floating sections**. Apple's desktop widgets are refreshed snapshots that cannot tune or meter, so Lyra does not use them for this; say **Floating section**.
- "Worked" means a **Dupe** while a contest is running, and worked on this band otherwise.
- "DC spike" was used for spurs. A DC spike sits at the tuned frequency and moves with the dial; the spikes on Lyra's spectrum stay at their own frequencies on a dummy load, so they are **Spurs**.
