// Lyra — startup snapshot lines: "[txsafety]" and "[compose]".
//
// Once at launch, main.cpp gathers every setting that can key the radio or
// limit transmit ([txsafety]) and how the engine is wired ([compose]), and
// logs one line for each.  Phase 1 moves services out of MainWindow; these
// lines, compared byte for byte before and after, prove the move changed
// nothing.
//
// The format is frozen (key order, 0/1 booleans, doubles to two places, "-"
// for an empty string).  The formatter is pure: it reads only the structs it
// is given, never settings or live state, and its number formatting ignores
// the locale.  The gathering lives at the composition site (main.cpp).

#pragma once

#include <QString>

namespace lyra::engine {

struct SerialSnap { bool enabled = false; bool running = false; QString port; };
struct CatSnap    { bool enabled = false; bool running = false; bool tcp = false;
                    QString port; QString host; int tcpPort = 0; };
struct TciSnap    { bool enabled = false; bool running = false; QString host; int port = 0; };

struct TxSafetySnap {
    int timeoutSec = 0; bool timeoutBypass = false; bool inhibit = false;
    bool swrProtect = false; double swrLimit = 0; bool swrDuringTune = false; int swrAction = 0; int foldMinPct = 0;
    int moxDelayMs = 0, rfDelayMs = 0, spaceMoxDelayMs = 0, pttOutDelayMs = 0, txStopDelayMs = 0;
    bool pa = false; double capW = 0; bool capArmed = false; int driveRaw = 0; int maxDrivePct = 0;
    bool attOnTx = false; int attOnTxDb = 0;
    bool vox = false; double voxThrDbfs = 0; int voxOpenMs = 0; int voxHangMs = 0; bool antiVox = false; double antiVoxDbfs = 0;
    bool hwPtt = false; bool spacePtt = false; bool split = false; bool rpt = false;
    SerialSnap serialPtt; SerialSnap serialCw; CatSnap cat[3]; TciSnap tci;
};

struct ComposeSnap { bool xvtrRegistered = false, agcFloorProvider = false, rackEq = false, rackSpeech = false,
                     rackCombinator = false, rackPlate = false; int meterModels = 0; };

QString txSafetySnapshotLine(const TxSafetySnap &s);  // "[txsafety] …", no trailing newline
QString composeSnapshotLine(const ComposeSnap &s);    // "[compose] …"

} // namespace lyra::engine
