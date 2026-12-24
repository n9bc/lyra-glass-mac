// Lyra — IqSource: what IqTap's player plays into RX1: a WAV, or the band
// history (recorder/BandSource).

#pragma once

namespace lyra::recorder {

class IqSource {
public:
    virtual ~IqSource() = default;
    // Up to maxFrames frames into out (2 * maxFrames doubles).  Returns the
    // frames read; 0 at the end.  Player thread.
    virtual int  read(double *out, int maxFrames) = 0;
    virtual bool rewind() = 0;
    virtual int  sampleRate() const = 0;
    virtual bool ready() const { return true; }
};

} // namespace lyra::recorder
