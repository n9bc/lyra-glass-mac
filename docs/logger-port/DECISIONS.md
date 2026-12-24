# Logger port: decisions

Choices made while porting SDRLoggerPlus into Lyra, and where the port departs from it on purpose.
The spec is the "Build brief for Claude Code"; where a line here is silent, the reference's behaviour was copied.

## M0 Skeleton

- **Work happens in `../Lyra-logger`**, a separate git worktree, so the main checkout's branch and uncommitted work are untouched.
- **One Swift module.** CMake compiles all of Observatory as one module, so "LoggerCore imports nothing of Lyra's" is a rule, not a compiler boundary. A test checks the imports, and LoggerCore is type-checked on its own (`swiftc -typecheck`) at each milestone.
- **Log mode.** Lyra's LSB/USB log as `SSB`, with the sideband in the ADIF `SUBMODE` extra field. DIGL/DIGU log as the mode the digital program reports, else `DATA`.
- **Tuning** uses `tuneLandmark(hz:mode:)`, which takes a dial frequency. `tuneCarrier` is on the display axis and would be off by the CW pitch.

## M1 Store and shared pieces

- **One concrete `QsoStore` actor, no repository protocol.** Tests run against the real SQLite code
  on an in-memory database, so a stand-in would only add a second behaviour to keep in step.
- **Each contact is one row holding the whole record as JSON**, beside indexed columns for sorting
  and searching. A new field needs no schema change as long as it is optional. Dates are whole
  milliseconds, so a stored contact reads back equal to itself.
- **`fullfsync` is on.** On a Mac an ordinary `fsync` can leave data in the drive's cache; the
  "durable before it says logged" rule needs the stronger call.
- **A bulk write is all or nothing.** The reference commits in blocks of 500 because LiteDB needed
  it. SQLite does not, so a failed import leaves the log exactly as it was.
- **Services write through `mutate`**, which re-reads the row inside the write. That is the
  reference's field-level write, as one function.
- **Searching by name or entity also looks at the station record**, as the lists display it. The
  reference searches only the top-level copy.
- **The reference's `ExistsAsync` (call, day, TimeOn text, band, mode) is not ported.** It is the
  comparison its own `QsoIdentity` replaced. `find` uses the identity rule.
- **Settings are JSON with no secrets in it.** Passwords and keys are `LoggerSecret` cases in the
  Keychain, readable only while the Mac is unlocked. A test fails if a settings key looks like one.
- **Skipped C# tests:** LiteDB specifics (mapper warm-up, connection timing, lifecycle, query plans
  of its own engine, credential encryption at rest) and the multi-operator schema (M15).
- **Moved C# tests:** `QsoFrequencyUnitTests` checks the uploaders' ADIF, so it is ported with M9;
  the ADIF import half of `QsoIdentityTests` with M5; `QsoServiceUtcWriteTests` has no equivalent,
  because a Swift `Date` is an instant and carries no "local" or "unspecified" kind to get wrong.

## The logger's look (Brent, 2026-12-21: "Mac Liquid glass iOS style", "Use the card style")

- Logger windows are see-through glass holding bold iOS-style cards, not Lyra's neon console panels. This replaces
  the brief's "SwiftUI panels in Lyra's design system". Source designs: 10 (Mac glass) and 11 (iOS cards) in the
  project files, `gui-ideas-r3/`. A combined mockup was still in progress when this was built.
- Every colour, radius and control is in `LoggerUI/LoggerCards.swift`, so matching the final mockup is one file.
- Logger windows follow the system's light or dark look. The console and Lyra's other tool windows are unchanged.
- `Tests/Logger/PanelPictures.swift` draws panels to PNG when `LOGGER_PICTURES` names a folder.

## M2: callsign reference

- A call listed exactly in `cty.dat`, and a prefix's zone overrides, apply everywhere: 3D2CCC is Conway Reef and
  KC4AAA Antarctica. SDRLoggerPlus's cluster lookup says Fiji and United States.
- `cty.dat` carries no DXCC numbers, so `DxccNumbers.swift` holds our own table, made from AD1C's `cty.csv`.
- "West Virginia" in a QTH gives WV (SDRLoggerPlus gives VA).
- Phone is USB on 60 m (5.25 to 5.45 MHz) and when the frequency is unknown, as in SDRLoggerPlus.
- Kept from SDRLoggerPlus though debatable: W1AW/4 has the WPX prefix "4", W1AW/KH6 stays United States, and /MM
  keeps the home entity. **For Brent to decide.**
- An updated country file goes in `~/Library/Application Support/Lyra/Logger/Reference` and wins over the bundled one.
- `master.scp` is SDRLoggerPlus's small seed list. The full download comes with contests (M11).

## M3: Log Entry

- Phone is logged as MODE SSB with SUBMODE USB or LSB, as ADIF asks. SDRLoggerPlus stores "USB" in MODE.
- In DIGU/DIGL the radio does not say which digital mode is running, so the form has a picker (starting at DATA).
- While following the radio, frequency, band and mode are read at the moment of logging and never copied into the form.
- Callbook details replace what an earlier lookup filled in, never what the operator typed.
- Known-call suggestions show as chips under the call, with a green dot on calls already in the log. Arrow keys
  choose, Return takes the chosen one, and Return with none chosen logs.
- A contact made under another station call is never offered to the operator's own upload services.
- The Upload-on-log mark is stored in the same write as the contact, so a crash mid-upload is found and retried.
- If the log file cannot be opened, every logger window says so and takes no contacts.

## M4: lookups

- The logger's settings have their own glass-and-card window (Log Settings) rather than a page in Lyra's Settings
  window, so the logger keeps one look. A blank call or grid there falls back to Lyra's Hardware settings.
- The QRZ login is sent by POST, so the password never sits in an address. HamQTH documents only GET, over HTTPS.
  Error texts from either service have the password removed.
- For a call operating from another country ("F/HB9GUX") the home town, state, county and grid are dropped as well
  as the position. SDRLoggerPlus kept them and could log a home grid for a portable station.
- The country logged is QRZ's `land` (the DXCC entity), not `country` (the mailing address).
- Contacts logged by another program get the callbook's state and town only when the grid sent over the air agrees
  with the callbook's.
- Answers, including "not in the callbook", are remembered for ten minutes. Failures are not.
- QRZ biographies are fetched only for the AI helper (M14).

## M5: ADIF

- Import reads the file from memory-mapped data and adds contacts 1,000 at a time. A batch that fails is tried again one
  contact at a time, so one bad row does not take its neighbours with it.
- Copies of one contact inside a file are folded together (most specific mode wins, every confirmation is kept) unless
  "Skip contacts already in the log" is off, when each record is added as it is.
- Checking for a duplicate and adding are one step in the store, so a watched file, UDP and WSJT-X cannot log the same
  contact twice. SDRLoggerPlus uses a lock in the web controller instead.
- "Replace the whole log" copies the log to `Backups/before-import-…` first, then deletes and writes in one transaction.
  SDRLoggerPlus deletes first, so a failed write there leaves an empty log. The tick clears itself after each import.
- A file with no usable contact never replaces the log. ADX (XML) is not read, as in SDRLoggerPlus.
- Watched files are read only up to the last complete `<EOR>`, so a record still being written waits. SDRLoggerPlus can
  read half a record. If saving fails, the same bytes are read again.
- UDP takes contacts only from this Mac unless a switch is turned on, because a datagram does not prove who sent it.
  SDRLoggerPlus listens to the whole network.
- Contacts from a watched file or UDP arrive unconfirmed and not uploaded, whatever the record says, so a forged or
  stale record cannot mark a contact confirmed or sent. QSL and upload fields Lyra does not read itself are dropped too.
- What standard ADIF has no field for goes out in `APP_LYRA_` fields. A county without a state goes to `APP_LYRA_COUNTY`,
  never to CNTY.
- SDRLoggerPlus's own reference export (63 contacts) is a test fixture: every field of it comes back.
- Confirmation reports (used by M9) match by call and band, then exact mode, then ADIF family, within 26 hours.
  They change nothing on a contact but its confirmation.
- Not ported: the 200,000 record memory test, which needs a switch there too; a 20,000 record one runs here every time.

## M6: Log History

- The table reads the whole log from the store's cache rather than a page at a time, because sorting by QSL badges or
  any column needs every row. 25,000 contacts sort and filter in a test; a closed window does no work.
- Deleting always asks with a count. Undo Delete brings contacts back with their ids and times until Lyra quits.
- An edit writes only the fields that changed, so an untouched "40M" stays as it was stored.
- The name filter searches the contact's own name first, as the table shows it.
- Import opens the ADIF window; export of a selection uses the ADIF writer.
- Not done yet: country flags, per-column AND/OR filters (columns use "contains"), contest names (shows the id until
  M11 is merged), push and confirmation buttons (M9), editing notes or clearing a frequency.

## M8: WSJT-X, JTDX and MSHV

- Contacts are logged from the "QSO Logged" message only; the ADIF copy that follows it is ignored, so nothing is logged
  twice. A program that sends only ADIF is not logged by this link (the ADIF UDP feed covers it).
- Unicast listens on 127.0.0.1. Multicast joins the group on lo0 only unless "Accept other computers" is on, because macOS
  tags a local program's en0 multicast the same as a packet from the network. WSJT-X on this Mac must then send on lo0.
  A socket that has not joined on an interface hears none of its multicast, even when another socket on the port has
  (tested), so a failed join leaves the link deaf, not open.
- At most 30 new contacts a minute per program; alerts remember at most 2,000 calls.
- A busy unicast port shows an error and is tried again every 5 s.
- Exchange, power and propagation mode go to ADIF extras. "Call" is offered only on CQs.
- US call areas leave out AM to AZ and non-US calls with /n, unlike SDRLoggerPlus.
- Not done: storing the program's own call and operator; a contact whose callbook lookup is still running when Lyra quits
  is lost, as in SDRLoggerPlus.
- Merged before M7, because M7 gives WSJT-X its worked and new-entity answers.

## M7: Spots against the log

- One worked index over the log, rebuilt off the main actor when the log is reset or a contact changes, added to in place
  when a contact is logged. WSJT-X decodes and spots ask it; a lookup is a few set reads.
- New setting "Needed until": worked (default), or confirmed by any QSL or by LoTW/card. A station worked on a band stays
  "worked" either way, so its spot is still dimmed.
- DIGU/DIGL say nothing about the mode, so such spots get no "new mode"; CWU/CWL count as CW, USB/LSB as SSB.
- Lyra's spots: SpotStore gained `setLogStatus` (0 none, 1 new DXCC, 2 new band, 3 worked, per call and band), kept apart
  from the Combo link's worked marks so switching that off clears nothing. The facade gives every spot with its comment
  and takes the status; the panadapter draws needed spots red or green. The logger sends only changes and clears the
  mark of a spot that is gone, so the engine never holds more marks than spots.
- Hot List: calls and DXCC entities (by cty.dat name), each call said at most once per cooldown; at most 1,000 calls
  remembered.
- Feeds: POTA every 60 s while the Spots window shows POTA; NG3K, DX-World and the contest calendar every 30 min while
  the Hot List window is open. Each read is limited to 2 MB and 15 s; a failed read waits for the next interval.
- NG3K: the DXCC pattern stops at the next field, and a date with only an end year takes its start year from it, so a
  December to January trip is not shown as running all year. Contest dates more than half a year back roll forward.
- Not done: POTA self-spotting (it publishes and needs an account), park map positions, ComboWorked's TCI messages
  (each spot is judged in its own mode here instead). A first build that fails is tried again on the next log change.

## M9: QSL uploads and confirmations

- Each new personal contact goes to every service that is on (QRZ Logbook, LoTW through TQSL, eQSL, Club Log,
  HRDLog); each outcome is written to the contact. Contacts made under another station's call never go to the
  operator's accounts.
- Retries: 5 min, 15 min, 1 h, 4 h, 12 h, at most 8 attempts. A pass runs 2 min after launch and then every 3 min, at most
  20 uploads a pass. A refused login is never retried on its own; Club Log's stop is kept until the token or call changes.
- A duplicate reply counts as success. TQSL exit codes 8 and 9 (duplicates) are success; 11 (LoTW unreachable) and a
  time-out are retried, with one TQSL run for every contact due.
- Every service's record comes from one ADIF writer, so date, time and FREQ always agree. BAND is in capitals.
- Lyra never gives TQSL a password: TQSL takes one only as `-p` on its command line, which other users of the Mac can
  read. A protected certificate must be unlocked in TQSL itself. TQSL runs by argument list, never through a shell.
- LoTW's report and eQSL's inbox take the login only in the address; it goes over HTTPS and is removed from every error.
- Satellite contacts: the LoTW record has PROP_MODE SAT, SAT_NAME, FREQ/BAND for the uplink and FREQ_RX/BAND_RX for the
  downlink, working BAND_RX out from FREQ_RX when missing (tested). This settles M13's question for uploads.
- "Send again" also sends contacts never sent and skips ones already uploaded. A QRZ contact edited after upload is not
  sent again on its own.
- Confirmations are fetched every 15 min when on, and merge through the M5 matcher, touching nothing but the confirmation.
- Not done: the multi-operator outbox (M15), the grid-map half of the grid rule tests (maps are left out).
- M9 to M14 were built side by side, each from the last finished milestone, and merged here in order. Their windows
  and settings pages are wired in one step at M14, because the wiring for all of them lives in the same three files.

## M10: awards

- One switch picks the confirmation rule for every award except FFMA, USA-CA and POTA, which have their own rules.
  It starts on "LoTW or card"; "Any confirmation" is what SDRLoggerPlus uses for DXCC, IOTA and satellites. SDRLoggerPlus
  has the switch for VUCC only.
- The DXCC Challenge leaves out 60 m, bands above 6 m and deleted entities.
- An entity logged by number, by name or as a WAE area counts once.
- A "To" date includes the whole day.
- WAS, WAZ, WPX and WAC show confirmed totals too; 5-Band DXCC and 5-Band WAS sit inside DXCC and WAS.
- Answers are kept until the log, the station call or cty.dat changes; 25,000 contacts take under 0.1 s an award.
- As in SDRLoggerPlus, DXCC skips contacts with no country, and the panel says how many. US calls without a stored zone
  mostly count as zone 5, cty.dat's default.
- Log Entry shows what the typed call's entity still needs, by band and mode.
- Not done: the grid map (maps are left out), the 5-band union count, a hunted/activated filter for POTA.

## M11: contests

- Every seed contest, scoring, sessions, Cabrillo export, N1MM-style call history and the super check partial list.
- A contest contact stores its operating call only when it differs from the operator's, so a contest worked under the
  operator's own call is a personal contact and uploads on log. SDRLoggerPlus never uploads contest contacts on log.
- Serial numbers are saved before the contact: a gap is possible after a crash, a repeat is not.
- Missing required exchange fields warn once; Return again logs anyway.
- Rates and the stale-session check use contact times, not the clock.
- Only ARRL sections get spelling advice; a wrong two-letter state blocks logging.
- Not done: an editor for custom contests (JSON files in Contests/ only), editable F1 to F6 messages, a keyer link (the
  message keys send nothing), live spots in the band map, multi-op.

## M12: log care, backups and the live copy

- Each health check is also its repair's preview. Every repair makes a checked safety copy first and changes nothing
  if that fails; repairs re-read each contact as stored and do not count as edits for uploads.
- Duplicates are merged into the copy that is kept (nothing either copy holds is lost) before the others are removed.
- A backup folder `Lyra-yyyy-MM-dd_HHmmss` holds the log, an ADIF export and the settings, never the passwords. Old
  folders are pruned by the time in their name. Each copy is opened read-only, checked and counted.
- Safety copies (`before-restore-…`, `before-repair-…`, `before-import-…`) go in Backups; the newest 10 of each are kept.
- A restore copies a backup's contents into the open log in one transaction, after a safety copy, and refuses a file that
  fails its integrity check or has another log version.
- The live ADIF copy, `lyra-live.adi`, is never half-written under its name, appends included.
- "Back up when Lyra quits" holds the quit for at most 20 s.
- "Repair times" fixes every lost time, in batches of 200 with progress, behind one safety copy.
- Compacting (Log Care, "Compact") takes a checked `before-compact-…` copy, then VACUUMs and checkpoints the WAL
  (TRUNCATE) and reports the size on disk (log plus WAL) before and after. A log with no free pages is left alone,
  with no copy. VACUUM is one transaction on the open log; contacts logged meanwhile wait on the store's actor.
- Long whole-log jobs register with `QsoStore.jobs` (`LogJobs`): compacting and restoring run alone and are refused
  while an import (which registers in `AdifImporter.run`) or the other runs.
- A log that fails to open with SQLITE_CORRUPT or NOTADB, or fails `PRAGMA quick_check` at launch, is moved whole
  (with its -wal and -shm, names kept) into `Damaged/log-<time>/` with a `rescue.json`, never deleted, and an empty
  log opens. No permission, another program, or a newer Lyra's log still stops the logger with the file in place.
  Log Care opens by itself and offers the newest copy that passes `LogFileCheck`, a recovery, or keeping the new
  log; contacts logged since the launch are added back after either.
- macOS's SQLite has no recovery extension (`sqlite3_recover`), so recovery works on a copy of the damaged file:
  `VACUUM INTO` if that reads back whole, else row by row, finding ids through every index, keeping rows whose
  record still decodes. The result goes to `recovered-<time>.sqlite` beside the damaged file.
- Settings restore is opt-in in the restore sheet, from backup folders Lyra made only, and shows what would change
  first; it applies exactly the previewed file (refused if its bytes changed). It is an allowlist: station, entry,
  spots, Hot List, alerts, awards, coach, voice, account names, hidden contests, rotator presets and RBN choices.
  Every path, host, port and URL, network inputs, upload and AI switches and the whole backup setup stay as they are
  here. The settings in use are saved first (`before-restore-settings-…json`, 0600). Secrets are never in settings.
- Backups go to the first folder (`destination`, blank = beside the log; old files read unchanged) plus
  `extraDestinations`. Each run writes to every reachable folder (it exists, or its parent does: only the last part
  is ever created, so a missing drive is not made on the startup disk), keeps each folder's retention, and reports
  per folder; it succeeds when any folder got a backup.
- A restore copies only real tables whose columns match the log's, by name; every connection runs with
  `trusted_schema` off.
- Backups, safety copies, settings copies and the live copy are 0600, folders Lyra creates for them 0700; a folder
  the operator chose keeps its mode. Log copies are written in a fresh 0700 work folder and renamed into place
  (this SQLite refuses `VACUUM INTO` an existing empty file); other files are opened O_EXCL|O_NOFOLLOW at 0600,
  the mode checked on the descriptor, fsynced and renamed.

## M13: station devices

- Rotator (rotctld or GS-232A over TCP), 4O3A Antenna Genius, Tuner Genius XL and Power Genius XL, and the CSN S.A.T.
  satellite controller.
- A heading shows blank until the rotator answers; a command to a device that is not connected fails visibly.
- Reconnects back off from 1 to 30 s; three unanswered polls count as a lost link.
- A 4O3A device that announces a different address is not followed there; satellite contacts are taken only from the
  controller's own address. A first device heard on the network is still trusted, and UDP can be forged on the network.
- Repeated satellite contacts within 60 s are ignored; a failed save is shown and can be sent again.
- Turning satellite control off by hand lasts until the pass ends.
- Not done: the satellite map and TLE tracking, releasing the rig while S.A.T. drives it, the controller's own web page,
  simulated amplifier readings.
- Open question: SDRLoggerPlus stores a satellite contact's downlink as FREQ/BAND and uplink as FREQ_RX. ADIF says FREQ is
  the transmit side, and Log Entry stores the uplink as FREQ. M9 checks what LoTW receives.

## M14: AI helper, who hears me, band openings, DX coach

- One RBN session feeds both "who hears me" and band openings, logged in with the station's call (the reference ran
  two, one as MONITOR). Reconnects back off from 15 s to 300 s; a link silent for 5 min is dropped. A call with anything
  but letters, digits or "/" is never typed into the session.
- The spot parser also reads negative reports and lines with no speed field.
- Each AI provider has its own key in the Keychain. A key never goes over plain http to another computer and is removed
  from errors. Text from other people (QRZ biographies, spot comments) has every < and > escaped before it reaches the
  model, so it cannot close or open a tag in the prompt.
- The QRZ email is not sent to the AI, unlike the reference. "Include contact history" is honoured.
- No streaming: the transport returns whole answers. The 3 MB biography limit is checked after the download.
- Sunrise and sunset use the UTC day. Openings speak through the same announcer as WSJT-X alerts.
- The coach takes the radio's spot list each time the spot list reads it (the list changed or the log did). Lyra's
  engine now keeps each spot's spotter (cluster and SpotHole; the comment is unchanged) and whether its own CW Skim
  hears it, and hands both through the facade to `BoardSpot`. Needs come from the worked log, the DX's place and zone
  from cty.dat. A spotter is placed only by cty.dat (its country's middle), so it counts for "heard on your continent",
  never "heard near you"; callbook lookups per spotter were left out. A spot the radio's CW Skim hears counts as heard
  here (0 km). A spot with no spotter (TCI, CW Skim alone) is judged by the forecast and the operator's own reports.
- The coach's voice says the best new DXCC or zone that just came up, through the band openings' announcer: one pick
  per update (SDRLoggerPlus said up to three), each at most once in 10 minutes, only from a spot under 3 minutes old;
  what is listed when the voice comes on is not read out.
- "Include spot comments" (off by default) sends the comments on the radio's spots of the call, at most five of 200
  characters, inside the escaped data block. SDRLoggerPlus had the setting but never used it.
- PSK Reporter (off by default, a switch in Who hears me) is asked for the operator's call over 15 minutes, never more
  than once every 5 minutes for the whole app, failures included, as "LyraLogger/1.0". Its reports join RBN's and reach
  the coach. A report needs only the receiver's grid (SDRLoggerPlus also wanted the sender's, for a map path). Answers
  over 2 MB or 500 reports are cut; XML entities are never resolved.
- Not done: ionosonde calibration (Lyra has no source).
- The coach also takes the solar flux, K index and dial band from the radio reading (the console's propagation panel)
  when nothing else sets them.

## Security review fixes
- Frequencies from files, feeds, programs and typed fields go through `SafeFrequency` (finite, > 0, below 300 GHz, exact `Int64`); anything else is no frequency. One `FREQ:5>1e300` in a watched file used to crash Lyra at every launch.
- The satellite controller's contacts arrive like other UDP contacts: QSL and upload claims dropped (`AdifImporter.forgetQsl`), and not uploaded as they are logged.
- WSJT-X: a program name stays bound to its first address until that address misses three heartbeats (45 s) or closes. Another computer holds at most two talking names, other computers four places in all, four are kept for this Mac, and a live program is never evicted. Halt TX goes to every address heard with the name in 30 s (4 ports per machine, 64 in all) and to programs turned away; its one notice says "sent", and warns when an address may have been missed.
- UDP listeners buffer the newest 1024 datagrams and hold at most 256 senders (idle 60 s let go, least recent evicted), cancelling every connection dropped. Local-only listeners bind 127.0.0.1, because this Mac's own network address also arrives over loopback.
- Device line readers (rotator, radio link, Genius) drop lines over 8 KB. The ADIF parser is linear on crafted files: record ends, long space runs and UTF-16 counts are indexed once, and tag names over 128 bytes or lengths over 12 digits are not tags.
- Contest ids must match `^[a-z0-9-]+$` on load and before delete; slugs fold accents to ASCII.
- The web transport follows a redirect only to the same host and port and never from https to http, so a key or Authorization header cannot follow it elsewhere. Kept LoTW upload files are 0600. The eQSL inbox address is no longer force-unwrapped.
