# Lyra Glass Help

## Getting started

1. Click **Connect** in the top left corner. It says **Disconnect** while the radio is running.
2. Open the cards you want from **View**, in the menu bar or at the right of the title bar.
3. Drag the cards where you like. Lyra Glass remembers them.
4. Set your call and grid in **Settings**, on the **Call and Location** page.

### No sound?

- On the **Levels** card, check that **Mute** is off, then raise **Vol** and **AF**.
- Choose the speaker in **Settings**, on the **Speaker and Sound** page.
- Or click **What's wrong?** in the title bar and pick **No sound**.

### The title bar

- **Connect**: start or stop the radio.
- **Overload light**, beside Connect: the receiver is getting too much signal. Amber means it happened a moment ago, red that it keeps happening. Turn the LNA down or turn on Auto. With Auto on only the red light shows; if it stays on, reduce the signal from the antenna.
- **Audio**: hear the last 15 seconds again. Press it again for 15 more, up to a minute. **Stop** goes back to the live audio.
- **Band**: go back 15 seconds on the whole band. See Rewinding the band.
- **Video**: record this window with its sound, for 15 or 30 seconds. A red countdown shows while it records. **Stop** ends it early and keeps the video so far. Videos are kept in Movies, in the Lyra Glass folder.
- **What's wrong?**: find the cause of a problem. In a narrower window it is a question mark, and in a very narrow one it is only in the Help menu.
- **View**: every card, layout and color scheme.
- **The gear**: Settings.

## Cards

- **Open or close**: pick the card in **View**. A tick means it is open. The X on a card closes it.
- **Move**: drag the card by the small bar at its top.
- **Resize**: drag a side, the bottom or a corner.
- **Right-click a card** for Small, Medium, Large and Full Width, and to pop it out or hide it.
- **Pop out**: the card gets its own window, which you can put anywhere on your Mac. The pin keeps it above other windows.
- **Put back**: right-click the card and choose Put Back in Lyra, or click its empty place in the Lyra window.
- **Tidy Up Cards**, in View, packs all the cards together again.

Closing the Lyra window quits the program, popped-out cards included. Minimize it to keep only those cards on screen.

## Layouts and colors

A layout remembers which cards are open, where they are and how big. There are none until you save one. Find yours in **View**, under **Layouts**. The first nine have the keys Option-Command-1 to 9.

- **Save These Cards as a Layout**: keeps the cards as they are now. Use the same name to replace one.
- **Also set the radio when I load it**: the layout then sets the mode, filter and noise reduction too. It never changes your frequency, your drive or the TX switch.
- **Undo the Last Layout Change**: puts back the cards you had before you loaded a layout.
- **Delete a Layout**: the cards on screen stay as they are.
- **Spots and map layers** belong to the layout too. A layout brings back the ones that were showing when you saved it. If you change them by hand, they stay that way until you load another layout.

To pick the colors, use **View**, **Color Scheme**.

## Tuning and the spectrum

- **Click** the spectrum or waterfall to tune there. **Drag** to move along the band.
- **Scroll** to tune one step at a time. Set the size with **Step**, under the waterfall.
- **Zoom** with the Full to 16× buttons, or hold Command and scroll.
- **Filter**: drag either edge of the filter in the spectrum, or use the Filter card. Its RX and TX buttons choose which width you set.
- **Noise floor** raises or lowers the trace. **Smooth** calms it.
- **Notch**: right-click the spectrum to add or remove one. Drag it to move it, and scroll over it to change its width.
- **Spectrum and waterfall**: drag the frequency scale between them to give one of them more room. Double-click it for the usual split.
- **CTUN** holds the spectrum still while you tune, and the marker moves instead. Drag along the top edge to move the spectrum itself. You can't change CTUN while the band replays.
- **Exact Tuning**, in the Step menu: clicks land on whole 100 Hz, and the wheel never moves less than 100 Hz. Turn it off to use the finer steps.
- **Peak** keeps the highest level seen on the spectrum. **Hold** keeps it until you choose Clear, a time lets it fall after that long, and **Live** follows the trace.
- **Lock**, on the Frequency card, stops the frequency from changing.
- **Split** transmits on another frequency: 1 kHz up on CW, 5 kHz up on voice. Click the TX frequency to have the step buttons move it.
- **Width lock**, the link button between RX and TX on the Filter card, keeps the transmit width the same as the receive width, never below 1000 Hz. After a mode change they can differ: the button goes dark, and a click matches them again. It doesn't show on CW or FM.

### Hearing a signal before you tune to it

Turn on **Listen**, under the waterfall, then rest the pointer on a signal in the spectrum or waterfall. After about half a second you hear that signal, and the dial stays where it is. A sign by the pointer shows its frequency. If the spectrum is popped out, click the bar at the top of its card once first.

- **Your own frequency** turns low meanwhile, so you still notice a caller. It comes back when you move the pointer off the spectrum.
- **Another signal**: move the pointer to it.
- **Clicking, scrolling, tuning or switching to another window** ends it. Move the pointer to start again.
- **It sounds** as that spectrum's mode, filter and volume make it, without noise reduction, squelch, notches or the receive equalizer.
- **It never plays** while you transmit, while that receiver is muted, or while the band replays.
- **Recordings, decoders and other programs** still get your own frequency.

### Listening on two frequencies

Turn on **RX2** to hear VFO B as well.

- **Choose a VFO**: click its frequency on the Frequency card or the Second Receiver card. The arrow keys, band buttons and mode buttons then work on that one, shown in the accent color.
- **On a spectrum**, clicks, drags and the wheel always tune its own VFO: A on Spectrum, B on Second Spectrum. Option-click the main spectrum to put VFO B there.
- **Filter 2** sets how wide you hear VFO B.
- **With Split on you transmit on B**, so moving B moves your transmit frequency.

The logbook always logs VFO A.

### Transverters

Set one up in **Settings**, on the **Transverters** page: its band, its oscillator, and whether it may transmit. Each one that is on gets a button on the **More Bands** card.

The radio's amplifier stays off on that band unless you allow it, but low-level drive is still sent unless you choose **Receive only**. Lyra asks again if you move a transverter that can transmit to another band or change its oscillator.

### Rewinding the band

Missed a call? Lyra Glass keeps the last three minutes of the band while the radio runs, except what was sent while you transmitted.

- **Go back**: click **Band** in the title bar for 15 seconds, and again for 15 more, up to three minutes. The spectrum and the waterfall go back too.
- **Tune around**: tune, change the mode or the filter as usual. You can reach everything the radio received at that time. Zoom out to see all of it.
- **Live** goes back to now. Your frequency, mode and filter are then as you left them.
- **You can't transmit** while the band replays, from the program, a key, a paddle or a foot switch. Click **Live** first.
- **The Band Rewind card**, under Main Cards in View, has a timeline to pick any moment.
- **Save** the last 30 seconds, 1, 2 or 3 minutes on that card, or **From here** for the part from the moment you hear up to now. Three minutes take between 140 and 550 MB, depending on the sample rate.
- **Replay** a recording from the list, or use **Open a File** for one from somewhere else. It opens at the frequency it was made on, and at its end you are live again.

Recordings are in your home folder, under Lyra, Recordings, IQ. Changing the sample rate or stopping the radio clears the three minutes in memory, but not your recordings.

### Noise reduction

Click a button on the **DSP** card to switch it on or off. Right-click it for its settings.

## Transmitting

Lyra Glass always starts with TX off, and nothing Lyra controls can transmit until you click **TX off** on the Transmit card to turn it on. That includes the foot switch and the KEY jack on the radio. If one is down when you turn TX on, let go and press it again. Some radios always report the key as pressed. On those, a key held down on the plug's ring contact transmits as soon as TX comes on, so let go of it first.

To use a foot switch or a hand microphone's button, first turn on **Hardware PTT input** in **Settings**, on the **Transmit Safety** page.

- **PA**, on the Transmit Meters card, switches the radio's own amplifier. It is off until you turn it on, and an HL2 sends almost nothing without it.
- **MOX** transmits until you press it again.
- **TUNE** sends a steady carrier. Use it on LSB or USB: on CW an HL2 makes no power with it.
- **2-TONE** sends a test signal.
- **Voice** picks one of your saved voices, with its microphone, EQ and compression settings.
- **Drive** sets the power, for TUNE too. Lyra remembers it for each band, and it starts at 0% on a band you haven't used before. With **Drive** at 0% an HL2 sends no CW, from the KEY jack either: raise it first.
- **Tune** sets the power of TUNE only after you open **Settings**, **Microphone and Drive**, and set **TUN transmits at** to **Use Tune slider**.
- **Microphone**: click **Mic** on the Levels card to choose one.
- **An amber frequency** on the Transmit card means you would transmit outside the band. On the small strip, MOX has an amber edge instead.
- **Transmit Meters** also shows the radio's supply voltage and what its amplifier draws. A dash means the radio did not report it.
- **S-Meter**: choose its face in **Settings**, on the **Meters** page. With any face but Lyra Glass, it shows the transmit reading you picked while you transmit.

Lyra stops a transmission after 10 minutes. You can change that to between 1 and 20 minutes, or turn it off, in **Settings**, on the **Transmit Safety** page.

On 11 meters Lyra Glass only receives.

### When it won't transmit

When the radio refuses to transmit, or stops while it sends, a message says why and what to do. It shows on the Transmit and Transmit Meters cards. The Keyer card shows it for a few seconds after you press a button. The CW Console, Voice Keyer, PureSignal and Contest Entry cards show it too. CW text the radio refused stays in the CW Console's box, so you can send it again. If no open card has room for it, it shows in the title bar. On the small strip, MOX gets a red edge. Rest the pointer on it to read why.

When TX is off, TX Inhibit is on or the band is receive only, the message goes after a few seconds and comes back at the next press. The Transmit card keeps showing TX Inhibit. A held key, a high SWR and a CW stop stay until they are over.

- **Release the key or foot switch, then press it again**: it was already down when you turned TX on. Let go first.
- **A key is held down at the radio**: the radio sees a pressed key, so MOX, TUNE and sent CW do nothing. Let go of the key, then press again. If nothing is pressed, check the key and its cable. After a stop it can show for less than a second, with no key down.
- **CW is stopped and the key still reads as pressed**: Lyra stopped your CW, and the key has not come up since. Let go of it. If the message stays, check the key and its cable.
- **Stopped**: the SWR, the power or the time limit ended your CW. The message says what to do before you key again.

### What TX off can't stop

TX off keeps the radio's power amplifier off. It can't stop what the radio does by itself. With TX off, a key or foot switch can still switch the radio's relay and the line that keys an external amplifier, and a very weak signal can still come out. If you use an amplifier, put it in standby when it must not key.

### Known transmit faults

These are not fixed yet. Try transmitting into a dummy load first, and stay at the radio while it sends.

- **CW marks** from the CW Console are 16 to 20 ms too long at 21 and 30 words per minute, the speeds measured, and the gaps are too short by about as much. At 30 words per minute the gaps are only half as long as they should be. Only the first dit or dah of a message comes out short.
- **Band edges**: Lyra warns you, but it doesn't stop you from transmitting outside the band.
- **A crash or a lost connection**: Lyra can't stop the radio then. The radio has to stop by itself, and how long that takes has not been measured.
- **SWR protection** needs about a third of a second to act, and sometimes longer. It ignores power below about 1 watt.
- **A key or foot switch that is already down** when Lyra connects can transmit if TX is on. Turn TX off before you connect again.
- **After TUNE**, wait a second before you key from a foot switch or another program. If something keys within about 28 ms of TUNE going off, a steady carrier can go out in place of that one transmission. Letting go of the key, MOX or Space ends it, and so does the transmit time limit.
- **TUNE with Drive at 0%**: a key that closes while TUNE is on can transmit.
- **Changing mode** doesn't end a voice transmission. Press MOX first.
- **Changing the pitch or a transverter's settings while you transmit** next to a transverter's edge can bring the radio's amplifier back on. Stop first.
- **Drive in split** is remembered for VFO A's band, not for the band you transmit on. Check **Drive** before you send.
- **After SWR protection or Max output cuts the power**, a connected program can leave **Drive** lower than you set it. Check it.
- **Max output** (in **Settings**, the amplifier limit) can stop you a little early on voice peaks, and doesn't act again on TUNE after it has cut the power.
- **Any connected program can end TUNE**, whoever started it.
- **CW** has no sidetone on the Mac, and the receiver isn't muted while you send. A button can still show that it is sending after a stop.

### FM repeaters

In FM the Transmit card gets repeater buttons. Choose **−** or **+** to transmit below or above the frequency you hear, and pick the offset and tone beside them. The card always says where you will transmit. **Simplex** goes back to the frequency you hear.

The offset stays the same as you tune. If it would take you outside the band, Lyra ends the shift, says so on the card, and transmits on the frequency you hear.

### When an AI agent transmits

While an AI agent has the radio on the air, a red warning stays above every window, even if Lyra Glass is hidden. **Stop** takes the radio off the air at once and keeps AI agents from transmitting. Press **Re-arm** there, or in **Settings** on the **Control by AI Agents** page, to let them transmit again.

## CW

- **CW Decoder** reads the signal you are tuned to, and starts when its card opens. Double-click a call to use it in the CW Console.
- **CW Skim** reads the CW signals the receiver covers in the CW part of the US band plan, and lists the calls it hears. Turn it on with the switch on its card.
- **CW Skim speed**: the menu at the top right of its Live tab. **Same as Spectrum** keeps pace with the main waterfall. Choose **Fastest** to see single dits and dashes at slower sending speeds.
- **CW Skim picture**: a strong station is drawn narrow, and weaker ones beside it stay visible. One very close to a very strong station can still be partly covered. Wide streaks around a station are key clicks it is really sending.
- **CW Console** sends your messages. It can only send while TX is on.
- **Keyer** has your messages, or your voice clips on voice modes, on buttons and on the keys F1 to F12.
- **QSO Tracker** fills in the other station's call, name and report as they are decoded.

### Message sets and tokens

Keep more than one set of CW messages, for contests and everyday contacts. The menu at the top of the **CW Console** shows the set in use: pick another, or add, copy, rename or delete one. Shift-Command-M goes to the next set.

- **The Keyer card and F1 to F12** always send from the set in use.
- **Your tokens, serial number and contact** are shared by every set.
- **You can't change sets while CW is being sent**, and changing sets turns Repeat off.
- **The CWT set**: choose **New**, then **CWT**, in the set menu. Then fill in {ME} with your name, and {CWOPS} with your member number, your state, or CWA.
- **A blank or unknown token**, or a { or } left over, stops the message from going out, and the card says why.
- **Tokens also work in the free-hand line.** With Auto on, a token goes out once you type its closing brace.
- **{LOG}** logs the contact only if the message could be sent.
- **Repeat** ends when you delete any message or change the text of the one it is sending.
- **A backup made before message sets** comes back as a set called Restored. Your other sets stay as they were.

Pitch, paddles and break-in are in **Settings**, on the **CW Keyer** page.

## Logging

Type a call in **Log** or **Log Entry** and press Return to log it. The frequency, band and mode come from the radio. Escape clears it.

- **Log** is the quick card. **Log Entry** is the full form.
- **QRZ Profile** shows the station you typed, once your QRZ login is in Settings, on the **Callsign Lookup** page.
- **Log History** has every contact. Double-click one to edit it. Right-click it to edit it, delete it or put its call in Log Entry.
- **ADIF Import and Export** brings in or saves a log file.
- **QSL Uploads and Confirmations** sends contacts to QRZ, LoTW, eQSL, Club Log and HRDLog, and fetches confirmations. Set the logins on the **Uploads and QSLs** page of Settings.
- **Log Care and Backups** checks the log for mistakes and restores a backup. Backups are set up on the **Backups** page of Settings.
- **WSJT-X Decodes** follows WSJT-X, JTDX or MSHV and logs the contacts you make in them.

### Super Check Partial

As you type a call in **Log Entry** or **Contest Entry**, Lyra Glass offers calls that contain those letters. They come from the Super Check Partial list of stations active in contests, and from your own log. A green mark means the station is in your log. Click a call to use it. In Log Entry the up and down arrows choose one.

A call that is not on the list can still be right. The list updates about once a month. Its date and **Update now** are in **Settings**, on the **Callsign Lookup** page.

## Contesting

1. Open **Contest Entry** and choose your contest.
2. Type the call and press Space to go to the exchange.
3. Press Return to log it. Escape clears it.

A station you have already worked in this contest is marked **dupe** in red.

### Contest messages on CW

With the cursor in a box of Contest Entry, **F1 to F6** send the messages shown on the card. You can also click them. Anywhere else, the F keys send your Keyer messages.

- **One message goes out at a time.** Press another key while one is going out and nothing is sent.
- **Escape or Stop** ends a message at once. Press Escape again to clear the call.
- **In Run**, F2 sends the other station's call and your exchange. **In Search**, F2 sends TU and your exchange.
- **A message also stops** if you change bands, click a station on the band map, close or hide the card, or end or change the contest.
- **Sending a message never logs the contact.** Return does that.
- **The keyer did not start**: press the key again.

### The weekly CWops test

Choose **CWops CWT**, and enter your name and your member number, or your state, province or country prefix. Each different call you work counts once as a multiplier.

Start a new CWops CWT for each session, so stations from the last one are not marked dupe. If no contact is logged for more than an hour, Contest Entry asks whether to go on with the session or end it. If you press Return first, the contact is not logged yet and what you typed is kept. Answer, then press Return again.

### Score and rate

- **Contest Score**: your contacts, multipliers and score.
- **Rate**: beside the score, contacts a minute over the last ten minutes, and the same per hour. Duplicates don't count.
- **Rate graph**: a bar for the contacts of each 5 or 10 minutes; click **5** or **10** to choose. The paler bar on the right is still running. If you don't see the graph, make Contest Entry or Contest Score taller.
- **Multipliers**: the ones you have and the ones you still need.
- **Contests**: what is on now and what is coming up.

## Spots, maps and conditions

### Band Conditions

Each band has two ratings, from what stations within about 500 miles of you are hearing right now:

- **Nearby** (house): stations within 500 miles.
- **Distant** (globe): stations farther away.

The reports come from PSK Reporter, at most once every five minutes. Most of them are FT8, which gets through when voice can't, so Good doesn't promise a busy voice band. **Forecast** means too few stations reported, and the rating comes from the sun's activity instead. Click a band to go there.

### 2D Map and rotor

- **Scroll** to zoom in and out.
- **Layers**: day and night, gray line, lightning, aurora, worked grids, grid lines, spots, RBN spots, POTA, PSK hears me, RBN hears me and antenna.
- **RBN spots** shows the CW stations the Reverse Beacon Network (RBN) hears on your band in place of the radio's own spots, on the map and the spectrum. Switch it off and the radio's own spots come back. If RBN is off in Settings, a note says so.
- **PSK hears me** and **RBN hears me** show who heard you, so they are empty until you transmit.
- **Click a spot** to see how its place is known. Without a grid it can be only the middle of the call area or the country.
- **While Antenna is on, a click on the map turns your antenna to that place.** Turn that layer off to click without moving it.
- **Stop**, on the Rotor and Satellites card, stops the antenna where it is. It is on the map too while the antenna turns.

### Finding stations

- **Spots**: tune to a spotted station and put it in Log Entry. Clicking a CW spot keeps the sideband you are using, CWU or CWL, and puts the station on your pitch. From any other mode it goes to CWU.
- **During a contest**, spots are marked worked or needed from that contest's contacts.
- **DX cluster**: if it can't be reached, **Settings**, on the **Spots** page, says why and when Lyra tries again. **Reconnect** tries at once.
- **Hot List and DX News**: calls and countries to watch for, and the DXpeditions on the way.
- **DX Coach and Talk Points**: who is worth calling now, and things to talk about. Click a chance in DX Coach to tune to it and put it in Log Entry, the same as a click in Spots.
- **Last time**, above the talk points, says when you last worked the station in Log Entry and shows your newest remarks and notes on it. It comes from your log alone, without the AI.
- **Talk points** come from the AI you choose in **Settings**. They use the station's QRZ biography, name and place, and your earlier contacts and remarks, unless you switch those off there. Notes from the log's private notes field go only to an AI on this Mac. If there is no biography, a line under the points says why.
- **Who Hears Me**: stations that heard your signal.
- **Band Openings**: bands that have just opened near you.
- **Grid Tracker**, **Awards** and **Statistics**: what you have worked and confirmed.

## Settings

There is one Settings window for the radio and the logbook. Open it with the gear, or with Command-Comma. Type in its search box if you don't know which page you need: old page names work too.

- **My Station**: call and location, radio connection, rotor and station gear, weather alerts.
- **Receive**: speaker, spectrum, band plan, meters, noise profiles, recordings, frequency calibration.
- **Transmit**: microphone and drive, safety, voice-activated transmit, CW keyer, power on each band, tuner memory, saved radio setups.
- **Logbook**: callsign lookup, uploads and QSLs, spots, digital programs, contests, DX Coach and AI.
- **Programs and Backups**: other programs, AI agents and backups.

## Keyboard and mouse

These keys work when you are not typing in a box.

- **Left and Right**: tune 1 kHz.
- **Up and Down**: tune 10 Hz.
- **Space**: transmit while you hold it. TX must be on. To stop Space from transmitting, turn off **Space bar keys PTT** in **Settings**, on the **Transmit Safety** page.
- **F1 to F12**: send a keyer message. TX must be on. In a box of Contest Entry, F1 to F6 send the contest messages.
- **R**: hear the last 15 seconds again.

These work anywhere in Lyra Glass.

- **Command-R**: hear the last 15 seconds again.
- **Shift-Command-R**: go back 15 seconds on the whole band.
- **Command-K**: connect or disconnect the radio.
- **Shift-Command-M**: next set of CW messages.
- **Option-Command-1 to 9**: load a layout.
- **Command-Comma**: Settings.
- **Command-Question Mark**: this help.

In the spectrum:

- **Click**: tune there.
- **Scroll**: tune by the step.
- **Command-scroll**: zoom.
- **Right-click**: add or remove a notch.

## If something goes wrong

### What's wrong?

Click **What's wrong?** in the title bar, or pick it in the Help menu. Then pick the problem: no sound, no power out, CW won't send, weak or distorted receive, or no spectrum. Lyra Glass looks at its settings and readings, and says what it finds and how to put it right. It changes nothing itself and never transmits.

- **This is stopping it**, or **This is causing it**, comes first. Start there.
- **Worth checking** lists settings that can cause the problem, but may be just as you want them.
- **Check these yourself** shows when Lyra finds nothing that is surely the cause. It lists what Lyra can't see, such as the antenna, the speaker and the amplifier.
- A button under a cause shows the card, or opens the page of Settings, where you can change it. A cause goes away soon after you put it right.

### Other help

- **It won't transmit**: check that TX is on, and that no red **Live** button shows in the title bar: click it. If a message shows on the Transmit card or in the title bar, that is the reason.
- **It won't connect**: only one program can use the radio at a time. Quit any other one first.
- **I lost a card**: pick it in View. If a layout changed your cards, use Undo the Last Layout Change.
- **Wrong time on contacts**: use Check This Mac's Clock, in the Radio menu.
- **Reporting a problem**: Show Diagnostic File in Finder, in the Radio menu, finds the file that says what the program was doing. It is not your logbook.
- **Looking for a new version**: Lyra Glass on GitHub, in the Lyra Glass menu, opens the program's page in your browser.
