// Lyra — saved stretches of the band: the same float32 WAV and .json sidecar
// as every IQ capture of Lyra's (recorder/IqTap), and in the sidecar a list
// of marks: from which frame on the radio was where.
//
// None of this is for the main or the IQ thread: it reads and writes files.

#pragma once

#include "recorder/BandHistory.h"

#include <atomic>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace lyra::recorder {

using BandMarks = std::vector<std::pair<uint64_t, BandMark>>;   // by frame

struct BandSaved {
    std::string path;               // empty if it failed
    std::string error;              // a sentence for the operator
    double      seconds = 0.0;
};

// The blocks that hold frames [from, to) into a new file in dir.  Nothing is
// left behind, and nothing shows up half written, if it fails or `cancel`
// turns true.
BandSaved saveBand(const BandRing &ring, uint64_t from, uint64_t to, const std::string &dir,
                   const std::atomic<bool> *cancel = nullptr);

struct BandFile {
    std::string path;
    BandMark    start;              // dialHz 0 and mode -1 if not known
    double      seconds = 0.0;
    int         rate    = 0;
};

// What dir has to replay, newest first.
std::vector<BandFile> listBands(const std::string &dir);

// Where the radio was, from the sidecar, else from the name and the header.
// False if there is no centre.  *mirrored: from a program that keeps the
// usual spectrum sense; the HL2's is the reverse.
bool readBandMarks(const std::string &wavPath, BandMarks *marks, bool *mirrored);

} // namespace lyra::recorder
