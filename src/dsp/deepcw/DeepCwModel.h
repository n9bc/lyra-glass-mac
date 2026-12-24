// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md
//
// Lyra — Deep CW neural CW decoder: ONNX model engine.
//
// Runs the Deep CW model (e04/deepcw-engine, AGPL-3.0-only, © e04; in
// third_party/deepcw — see "Where the model comes from" below) under ONNX
// Runtime (MIT, Microsoft): owns the session, the token table and the
// spectrogram front-end, and decodes a window of 3200 Hz audio to CTC
// log-probs.  Only the model's published metadata (model.onnx.json) is used;
// this file contains none of Deep CW's code.
//
// The model, per that metadata: input "spectrogram" float32 [1, 1, time, 65]
// (log1p STFT magnitude, 400-1200 Hz, see DeepCwSpectrogram), output
// "log_probs" float32 [1, time, classes], tokens from "chars" with the CTC
// blank at "blank_index" (41 of 42).  Raw audio goes in; nothing conditions it.
//
// Where the model comes from: <dir>/deepcw.onnx + deepcw.onnx.json, copied
// from the deepcw-engine checkout's model.onnx / model.onnx.json (see
// WdspEngine::ensureCwModel for the directories searched).
#pragma once

#include <memory>
#include <string>
#include <vector>

#include "dsp/deepcw/CwToneTracker.h"
#include "dsp/deepcw/DeepCwSpectrogram.h"

namespace lyra::dsp {

class DeepCwModel {
public:
    // The file stem the model is loaded by: <dir>/deepcw.onnx + .onnx.json.
    static constexpr const char* kFileStem = "deepcw";

    DeepCwModel();
    ~DeepCwModel();

    DeepCwModel(const DeepCwModel&)            = delete;
    DeepCwModel& operator=(const DeepCwModel&) = delete;

    // Load <modelDir>/<stem>.onnx (+ its .json sidecar).  Lyra installs the
    // model as deepcw.onnx; a deepcw-engine checkout names it model.onnx.
    // Returns false on any failure (missing file, bad model); lastError()
    // says why, and the caller stays on the classic engine.
    bool load(const std::string& modelDir, const std::string& stem = kFileStem);

    bool ready() const { return ready_; }

    // Decode one window of mono audio already at 3200 Hz.  Returns the decoded
    // text (may be empty).  Safe to call only when ready().
    std::string decode3200(const float* audio, int n);

    // Run the model on a 3200 Hz window and expose the raw CTC log-probs
    // (row-major [T][C], one batch, the blank moved to class 0 to match
    // tokens()).  Lets the streaming decoder do its own frame-timed commit.
    // Returns false on failure.  Safe only when ready().
    bool infer(const float* audio, int n,
               std::vector<float>& logits, int& T, int& C);

    // The tone to follow for this window.  Compute it once per window and pass
    // it to keying() so everything looks at the same station.
    float lockTone(const float* audio, int n,
                   const CwToneTracker::ToneSearch& s = {}) {
        return tone_.detectTone(audio, n, s);
    }

    // The window's keying at `toneHz`: the activity ratio the streamer gates
    // on so the model doesn't hallucinate on dead air / steady carriers, the
    // speed and the key-down runs (see CwToneTracker::analyse).
    CwToneTracker::Keying keying(const float* audio, int n, float toneHz) const {
        return tone_.analyse(audio, n, toneHz);
    }

    const std::vector<std::string>& tokens() const { return tokens_; }
    const std::string& lastError() const { return lastError_; }

private:
    struct Impl;                        // hides the ONNX Runtime types
    std::unique_ptr<Impl> impl_;

    CwToneTracker            tone_;
    DeepCwSpectrogram        fe_;
    std::vector<std::string> tokens_;   // id -> text, blank ("") at id 0
    int                      blankIndex_ = 0;  // the model's own blank class
    std::vector<float>       specScratch_;
    std::vector<float>       tmScratch_;  // time-major copy of the tile
    bool                     ready_ = false;
    std::string              lastError_;
};

}  // namespace lyra::dsp
