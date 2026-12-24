// Lyra — IQ capture / playback session control (see IqSession.h).

#include "recorder/IqSession.h"
#include "recorder/IqTap.h"

#include "engine/RxControls.h"
#include "hl2_stream.h"
#include "wdsp_engine.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMetaObject>
#include <QTimer>

#include <algorithm>
#include <cmath>
#include <ctime>

namespace lyra::recorder {

namespace {
constexpr int kPollMs = 500;
constexpr int kSettleTicks = 4;     // 2 s of streaming before a capture starts
constexpr int kMaxRecordSec = 3600;
}

IqSession::IqSession(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *engine,
                     lyra::engine::RxControls *rx, QObject *parent)
    : QObject(parent), stream_(stream), engine_(engine), rx_(rx) {}

IqSession::~IqSession() { shutdown(); }

qint64 IqSession::currentCenterHz() const {
    if (!stream_) return 0;
    if (stream_->ctuneEnabled()) return stream_->ctuneCenterHz();
    return qint64(stream_->rx1FreqHz())
         + (stream_->ritEnabled() ? stream_->ritOffsetHz() : 0);
}

void IqSession::startFromEnvironment() {
    bool okSec = false;
    const int sec = qEnvironmentVariableIntValue("LYRA_IQ_RECORD_SEC", &okSec);
    playPath_ = qEnvironmentVariable("LYRA_IQ_PLAYBACK");
    loop_ = qEnvironmentVariable("LYRA_IQ_LOOP", QStringLiteral("1")) != QLatin1String("0");
    splitSec_ = std::max(0, qEnvironmentVariableIntValue("LYRA_IQ_SPLIT_SEC"));
    wantHz_ = qEnvironmentVariable("LYRA_IQ_RECORD_HZ").toLongLong();
    wantRate_ = qEnvironmentVariableIntValue("LYRA_IQ_RECORD_RATE");
    quitWhenDone_ = qEnvironmentVariableIntValue("LYRA_IQ_QUIT_WHEN_DONE") == 1;
    deepCw_ = qEnvironmentVariableIntValue("LYRA_IQ_DEEPCW") == 1;
    recordDir_ = qEnvironmentVariable("LYRA_IQ_RECORD_DIR");
    if (recordDir_.isEmpty())
        recordDir_ = QDir::homePath() + QStringLiteral("/Lyra/Recordings/IQ");

    if (!playPath_.isEmpty()) {
        if (okSec && sec > 0)
            qWarning("[iq] LYRA_IQ_PLAYBACK is set, so LYRA_IQ_RECORD_SEC is ignored");
        playTimer_ = new QTimer(this);
        connect(playTimer_, &QTimer::timeout, this, &IqSession::pollPlayback);
        playTimer_->start(kPollMs);
        qInfo("[iq] playback armed: %s (loop %s)", qPrintable(playPath_),
              loop_ ? "on" : "off");
        return;
    }
    if (okSec && sec > 0) {
        recordSec_ = std::min(sec, kMaxRecordSec);
        recordTimer_ = new QTimer(this);
        connect(recordTimer_, &QTimer::timeout, this, &IqSession::pollRecord);
        recordTimer_->start(kPollMs);
        qInfo("[iq] capture armed: %d s of RX1 IQ once the radio streams, "
              "split every %d s, tune %lld Hz, rate %d (0 = as is), to %s",
              recordSec_, splitSec_, static_cast<long long>(wantHz_), wantRate_,
              qPrintable(recordDir_));
    }
}

void IqSession::pollRecord() {
    const bool live = stream_ && stream_->isRunning() && engine_ && engine_->isRunning();
    streamingTicks_ = live ? streamingTicks_ + 1 : 0;
    if (streamingTicks_ < kSettleTicks) return;

    // Optional tune / rate for the capture, once; then settle again.
    if (!tuned_) {
        tuned_ = true;
        bool changed = false;
        if (wantRate_ > 0 && engine_->iqRate() != wantRate_ && rx_) {
            rx_->applySampleRate(wantRate_);
            qInfo("[iq] IQ rate set to %d sps for the capture", wantRate_);
            changed = true;
        }
        if (wantHz_ > 0 && currentCenterHz() != wantHz_) {
            stream_->setRx1FreqHz(quint32(wantHz_));
            qInfo("[iq] RX1 tuned to %lld Hz for the capture",
                  static_cast<long long>(wantHz_));
            changed = true;
        }
        if (changed) {
            streamingTicks_ = 0;
            return;
        }
    }
    recordTimer_->stop();
    if (!beginRecord())
        qWarning("[iq] capture did not start");
}

bool IqSession::beginRecord() {
    if (!QDir().mkpath(recordDir_)) {
        qWarning("[iq] can't create %s", qPrintable(recordDir_));
        return false;
    }
    const int rate = engine_->iqRate();
    const qint64 center = currentCenterHz();
    const int files = splitSec_ > 0 ? (recordSec_ + splitSec_ - 1) / splitSec_ : 1;
    filesLeft_ = files;
    const bool quit = quitWhenDone_;
    const bool ok = IqTap::instance().startRecord(
        recordDir_.toStdString(), rate, center, quint64(recordSec_) * quint64(rate),
        quint64(splitSec_) * quint64(rate), std::time(nullptr),
        [this, quit](const std::string &p, const std::string &c, uint64_t frames,
                     uint64_t dropped, bool good) {
            // Writer thread: log (and maybe quit) from the main thread.
            const QString qp = QString::fromStdString(p);
            const QString qc = QString::fromStdString(c);
            QMetaObject::invokeMethod(this, [this, quit, qp, qc, frames, dropped, good]() {
                qInfo("[iq] capture %s: %s (%llu frames, %llu dropped)",
                      good ? "saved" : "FAILED", qPrintable(qp),
                      static_cast<unsigned long long>(frames),
                      static_cast<unsigned long long>(dropped));
                if (qc.isEmpty())
                    qWarning("[iq] 16-bit copy was not written");
                else
                    qInfo("[iq] 16-bit copy saved: %s", qPrintable(qc));
                if (--filesLeft_ <= 0) {
                    qInfo("[iq] capture finished");
                    stopLabels();
                    if (quit) {
                        qInfo("[iq] LYRA_IQ_QUIT_WHEN_DONE: quitting");
                        QCoreApplication::quit();
                    }
                }
            }, Qt::QueuedConnection);
        });
    if (ok) {
        qInfo("[iq] capture started: %d s in %d file(s), %d sps, centre %lld Hz -> %s",
              recordSec_, files, rate, static_cast<long long>(center),
              qPrintable(recordDir_));
        armDeepCw();
        startLabels(QString::fromStdString(IqTap::instance().firstRecordPath()), false);
    }
    return ok;
}

void IqSession::pollPlayback() {
    // The WDSP channel opens a little after launch; feedIq drops IQ before.
    if (!engine_ || !engine_->isRunning()) return;
    playTimer_->stop();
    if (!beginPlayback())
        qWarning("[iq] playback did not start");
}

bool IqSession::beginPlayback() {
    auto reader = std::make_unique<IqWavReader>();
    std::string err;
    if (!reader->open(playPath_.toStdString(), &err)) {
        qWarning("[iq] can't play %s: %s", qPrintable(playPath_), err.c_str());
        return false;
    }
    const int rate = reader->sampleRate();
    const qint64 center = iqFileCenterHz(playPath_.toStdString());
    if (engine_->iqRate() != rate) {
        if (!rx_) {
            qWarning("[iq] file is %d sps but RX1 runs %d sps", rate, engine_->iqRate());
            return false;
        }
        rx_->applySampleRate(rate);
        qInfo("[iq] IQ rate set to %d sps to match the file", rate);
    }
    if (center > 0 && stream_) {
        stream_->setRx1FreqHz(quint32(center));
        stream_->setCtuneCenterHz(quint32(center));
        qInfo("[iq] RX1 tuned to the file centre %lld Hz, CTUN locked there",
              static_cast<long long>(center));
    } else {
        qWarning("[iq] no centre frequency in the sidecar or file name; "
                 "the dial readout will not match the recording");
    }
    lyra::dsp::WdspEngine *eng = engine_;
    const double secs = double(reader->frames()) / rate;
    const bool ok = IqTap::instance().startPlayback(
        std::move(reader),
        [eng](int n, const double *iq) { eng->feedIq(iq, n); },
        loop_);
    if (ok) {
        qInfo("[iq] playback started: %s (%.1f s, %d sps, loop %s); radio RX1 IQ "
              "is ignored while it plays", qPrintable(playPath_), secs, rate,
              loop_ ? "on" : "off");
        armDeepCw();
        startLabels(playPath_, true);
    }
    return ok;
}

QString IqSession::playbackPath() const {
    return IqTap::instance().playbackActive() ? playPath_ : QString();
}

QString IqSession::labelsPath() const {
    return labels_ ? labels_->fileName() : QString();
}

void IqSession::armDeepCw() {
    if (!deepCw_ || !engine_) return;
    engine_->setCwDecodeEnabled(true);
    engine_->setCwDecodeEngine(1);
    if (engine_->cwDecodeEngine() != 1) {
        qWarning("[iq] LYRA_IQ_DEEPCW: Deep CW did not engage: %s",
                 qPrintable(engine_->cwModelError()));
        return;
    }
    const QString m = engine_->mode().toUpper();
    if (m != QLatin1String("CWU") && m != QLatin1String("CWL"))
        qWarning("[iq] LYRA_IQ_DEEPCW: RX1 is in %s; the CW decoder runs only in CWU/CWL",
                 qPrintable(m));
    else
        qInfo("[iq] LYRA_IQ_DEEPCW: CW decoder on, Deep CW engine");
}

void IqSession::startLabels(const QString &wavPath, bool playback) {
    stopLabels();
    if (!engine_ || wavPath.isEmpty()) return;
    QString base = wavPath;
    if (base.endsWith(QLatin1String(".wav"), Qt::CaseInsensitive)) base.chop(4);
    labels_ = std::make_unique<QFile>(base + QStringLiteral(".deepcw.jsonl"));
    labelsPlayback_ = playback;
    // The file opens on the first text, so a run that decodes nothing leaves
    // no empty file behind.
    labelsConn_ = connect(engine_, &lyra::dsp::WdspEngine::cwDeepCwText, this,
                          &IqSession::writeLabel, Qt::QueuedConnection);
    qInfo("[iq] Deep CW labels -> %s (while Deep CW decodes)",
          qPrintable(labels_->fileName()));
}

void IqSession::writeLabel(const QString &text) {
    if (!labels_ || text.isEmpty()) return;
    if (!labels_->isOpen() && !labels_->open(QIODevice::Append | QIODevice::Text)) {
        qWarning("[iq] can't write Deep CW labels to %s", qPrintable(labels_->fileName()));
        disconnect(labelsConn_);
        labels_.reset();
        return;
    }
    IqTap &tap = IqTap::instance();
    QJsonObject o;
    o.insert(QStringLiteral("t_s"),
             std::round((labelsPlayback_ ? tap.playbackSeconds() : tap.recordedSeconds())
                        * 1000.0) / 1000.0);
    o.insert(QStringLiteral("pass"), labelsPlayback_ ? tap.playbackPass() : 1);
    o.insert(QStringLiteral("utc"),
             QDateTime::currentDateTimeUtc().toString(Qt::ISODateWithMs));
    if (stream_) o.insert(QStringLiteral("rx1_hz"), double(stream_->rx1FreqHz()));
    o.insert(QStringLiteral("cw_pitch_hz"), engine_->cwPitchHz());
    o.insert(QStringLiteral("text"), text);
    labels_->write(QJsonDocument(o).toJson(QJsonDocument::Compact) + '\n');
    labels_->flush();
}

void IqSession::stopLabels() {
    if (labelsConn_) disconnect(labelsConn_);
    labelsConn_ = {};
    if (labels_) labels_->close();
    labels_.reset();
}

void IqSession::shutdown() {
    if (recordTimer_) recordTimer_->stop();
    if (playTimer_) playTimer_->stop();
    IqTap::instance().stopPlayback();
    IqTap::instance().stopRecord();
    stopLabels();
}

} // namespace lyra::recorder
