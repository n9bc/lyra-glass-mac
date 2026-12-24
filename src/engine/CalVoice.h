// Lyra — the PureSignal voice stimulus (moved from main.cpp, ticket 07).
//
// fillCalVoice() is the TX cal-noise processor registered with
// SendpTxCalNoise; setCalNoise() is what the TxControl's setCalNoise hook
// calls.  Flat noise is generated across the whole input rate, then the
// transmit filter keeps only the passband, so most of the power never leaves
// the radio.  The shaper puts the energy where a male voice sits.

#pragma once

namespace lyra::engine::calvoice {

// SendpTxCalNoise processor: fills nsamples complex pairs when on.  Called
// on the one pump thread that owns the filter state.
void fillCalVoice(int nsamples, double *buff, int rate);

// Turns the stimulus on or off at a linear magnitude (any thread).
void setCalNoise(bool on, double mag);

} // namespace lyra::engine::calvoice
