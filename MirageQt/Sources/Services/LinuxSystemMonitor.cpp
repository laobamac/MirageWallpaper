#include "Services/LinuxSystemMonitor.h"

#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusInterface>
#include <QDBusReply>
#include <QDBusVariant>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QProcessEnvironment>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QStringList>

#include <cstdlib>

namespace Mirage {
namespace {

bool isRendererName(const QString& name) {
    const QString lower = name.toLower();
    return lower.contains(QStringLiteral("videowallpaper"))
        || lower.contains(QStringLiteral("webwallpaper"))
        || lower.contains(QStringLiteral("scenewallpaper"));
}

bool isSelfAudioName(const QString& name) {
    const QString lower = name.toLower();
    return lower.contains(QStringLiteral("mirageqt"))
        || isRendererName(lower)
        || lower.contains(QStringLiteral("wavsen"));
}

QString extractQuotedProperty(const QString& block, const QString& key) {
    const QRegularExpressionMatch match =
        QRegularExpression(QRegularExpression::escape(key)
                           + QStringLiteral("\\s*=\\s*\"([^\"]+)\""))
            .match(block);
    return match.hasMatch() ? match.captured(1) : QString{};
}

QString processComm(qint64 pid) {
    QFile file(QStringLiteral("/proc/%1/comm").arg(pid));
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) return {};
    return QString::fromUtf8(file.readAll()).trimmed();
}

QString processExeBaseName(qint64 pid) {
    const QString target = QFileInfo(QStringLiteral("/proc/%1/exe").arg(pid)).symLinkTarget();
    return target.isEmpty() ? QString{} : QFileInfo(target).fileName();
}

qint64 parentProcessId(qint64 pid) {
    QFile file(QStringLiteral("/proc/%1/stat").arg(pid));
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) return 0;
    const QByteArray data = file.readAll();
    const qsizetype closeParen = data.lastIndexOf(')');
    if (closeParen < 0) return 0;
    const QList<QByteArray> fields = data.mid(closeParen + 1).trimmed().split(' ');
    if (fields.size() < 2) return 0;
    bool ok = false;
    const qint64 ppid = fields.at(1).toLongLong(&ok);
    return ok ? ppid : 0;
}

bool isSelfProcessId(qint64 pid) {
    if (pid <= 1) return false;
    if (pid == QCoreApplication::applicationPid()) return true;
    qint64 current = pid;
    for (int depth = 0; depth < 8 && current > 1; ++depth) {
        const QString comm = processComm(current);
        const QString exe = processExeBaseName(current);
        if (depth == 0) {
            if (isSelfAudioName(comm) || isSelfAudioName(exe)) return true;
        } else {
            // Only match wallpaper renderers on ancestors so an external app
            // spawned from MirageQt (e.g. a browser) is never ignored as self.
            if (isRendererName(comm) || isRendererName(exe)) return true;
        }
        const qint64 next = parentProcessId(current);
        if (next <= 1 || next == current) break;
        current = next;
    }
    return false;
}

qint64 extractProcessId(const QString& block) {
    bool ok = false;
    const qint64 pid =
        extractQuotedProperty(block, QStringLiteral("application.process.id")).toLongLong(&ok);
    return ok ? pid : 0;
}

bool isSelfBlock(const QString& block) {
    const QString appName = extractQuotedProperty(block, QStringLiteral("application.name"));
    const QString binaryName =
        extractQuotedProperty(block, QStringLiteral("application.process.binary"));
    if (isSelfAudioName(appName) || isSelfAudioName(binaryName)) return true;
    const qint64 pid = extractProcessId(block);
    return pid > 0 && isSelfProcessId(pid);
}

QHash<qint64, bool> queryMprisPlayingByPid() {
    QHash<qint64, bool> playingByPid;
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) return playingByPid;
    QDBusConnectionInterface* iface = bus.interface();
    if (!iface) return playingByPid;

    const QDBusReply<QStringList> namesReply = iface->registeredServiceNames();
    if (!namesReply.isValid()) return playingByPid;

    for (const QString& service : namesReply.value()) {
        if (!service.startsWith(QStringLiteral("org.mpris.MediaPlayer2."))) continue;
        const QDBusReply<uint> pidReply = iface->servicePid(service);
        if (!pidReply.isValid() || pidReply.value() == 0) continue;

        QDBusInterface props(service,
                             QStringLiteral("/org/mpris/MediaPlayer2"),
                             QStringLiteral("org.freedesktop.DBus.Properties"),
                             bus);
        if (!props.isValid()) continue;
        const QDBusReply<QDBusVariant> statusReply = props.call(
            QStringLiteral("Get"),
            QStringLiteral("org.mpris.MediaPlayer2.Player"),
            QStringLiteral("PlaybackStatus"));
        if (!statusReply.isValid()) continue;
        const QString status = statusReply.value().variant().toString();
        const bool isPlaying = (status == QStringLiteral("Playing"));
        const qint64 pid = static_cast<qint64>(pidReply.value());
        playingByPid[pid] = playingByPid.value(pid, false) || isPlaying;
    }
    return playingByPid;
}

bool lookupMprisPlayingForProcess(qint64 pid,
                                  const QHash<qint64, bool>& playingByPid,
                                  bool* hasMprisMatch) {
    *hasMprisMatch = false;
    if (pid <= 1 || playingByPid.isEmpty()) return false;
    qint64 current = pid;
    for (int depth = 0; depth < 8 && current > 1; ++depth) {
        auto it = playingByPid.constFind(current);
        if (it != playingByPid.constEnd()) {
            *hasMprisMatch = true;
            return it.value();
        }
        const qint64 next = parentProcessId(current);
        if (next <= 1 || next == current) break;
        current = next;
    }
    return false;
}

} // namespace

LinuxSystemMonitor::LinuxSystemMonitor(QObject* parent)
    : QObject(parent)
    , m_audioTimer(new QTimer(this)) {
    m_audioTimer->setInterval(2000);
    connect(m_audioTimer, &QTimer::timeout, this, &LinuxSystemMonitor::pollAudioState);
}

LinuxSystemMonitor::~LinuxSystemMonitor() {
    stop();
}

void LinuxSystemMonitor::start() {
    if (m_started) return;
    m_started = true;

    QDBusConnection sysBus = QDBusConnection::systemBus();
    if (sysBus.isConnected()) {
        sysBus.connect(
            QStringLiteral("org.freedesktop.UPower"),
            QStringLiteral("/org/freedesktop/UPower"),
            QStringLiteral("org.freedesktop.DBus.Properties"),
            QStringLiteral("PropertiesChanged"),
            this,
            SLOT(onUPowerPropertiesChanged(QString,QVariantMap,QStringList)));
        sysBus.connect(
            QStringLiteral("org.freedesktop.login1"),
            QStringLiteral("/org/freedesktop/login1"),
            QStringLiteral("org.freedesktop.login1.Manager"),
            QStringLiteral("PrepareForSleep"),
            this,
            SLOT(onPrepareForSleep(bool)));
        refreshBatteryState();
    }

    QDBusConnection sesBus = QDBusConnection::sessionBus();
    if (sesBus.isConnected()) {
        sesBus.connect(
            QStringLiteral("org.freedesktop.ScreenSaver"),
            QStringLiteral("/ScreenSaver"),
            QStringLiteral("org.freedesktop.ScreenSaver"),
            QStringLiteral("ActiveChanged"),
            this,
            SLOT(onScreenSaverActiveChanged(bool)));
        sesBus.connect(
            QStringLiteral("org.kde.screensaver"),
            QStringLiteral("/ScreenSaver"),
            QStringLiteral("org.freedesktop.ScreenSaver"),
            QStringLiteral("ActiveChanged"),
            this,
            SLOT(onScreenSaverActiveChanged(bool)));
    }

    if (m_audioMonitoringEnabled) {
        m_audioTimer->start();
        pollAudioState();
    }
}

void LinuxSystemMonitor::stop() {
    if (!m_started) return;
    m_started = false;
    m_audioTimer->stop();
    cancelAudioProbe();
    QDBusConnection sysBus = QDBusConnection::systemBus();
    sysBus.disconnect(
        QStringLiteral("org.freedesktop.UPower"),
        QStringLiteral("/org/freedesktop/UPower"),
        QStringLiteral("org.freedesktop.DBus.Properties"),
        QStringLiteral("PropertiesChanged"),
        this,
        SLOT(onUPowerPropertiesChanged(QString,QVariantMap,QStringList)));
    sysBus.disconnect(
        QStringLiteral("org.freedesktop.login1"),
        QStringLiteral("/org/freedesktop/login1"),
        QStringLiteral("org.freedesktop.login1.Manager"),
        QStringLiteral("PrepareForSleep"),
        this,
        SLOT(onPrepareForSleep(bool)));
    QDBusConnection sesBus = QDBusConnection::sessionBus();
    sesBus.disconnect(
        QStringLiteral("org.freedesktop.ScreenSaver"),
        QStringLiteral("/ScreenSaver"),
        QStringLiteral("org.freedesktop.ScreenSaver"),
        QStringLiteral("ActiveChanged"),
        this,
        SLOT(onScreenSaverActiveChanged(bool)));
    sesBus.disconnect(
        QStringLiteral("org.kde.screensaver"),
        QStringLiteral("/ScreenSaver"),
        QStringLiteral("org.freedesktop.ScreenSaver"),
        QStringLiteral("ActiveChanged"),
        this,
        SLOT(onScreenSaverActiveChanged(bool)));
}

void LinuxSystemMonitor::setAudioMonitoringEnabled(bool enabled) {
    if (m_audioMonitoringEnabled == enabled) return;
    m_audioMonitoringEnabled = enabled;
    if (!enabled) {
        m_audioTimer->stop();
        cancelAudioProbe();
        setOtherAppPlayingAudio(false);
        return;
    }
    if (m_started) {
        m_audioTimer->start();
        pollAudioState();
    }
}

void LinuxSystemMonitor::refreshBatteryState() {
    QDBusInterface props(QStringLiteral("org.freedesktop.UPower"),
                         QStringLiteral("/org/freedesktop/UPower"),
                         QStringLiteral("org.freedesktop.DBus.Properties"),
                         QDBusConnection::systemBus());
    if (!props.isValid()) return;
    const QDBusReply<QDBusVariant> reply = props.call(
        QStringLiteral("Get"),
        QStringLiteral("org.freedesktop.UPower"),
        QStringLiteral("OnBattery"));
    if (reply.isValid()) {
        setOnBattery(reply.value().variant().toBool());
    }
}

void LinuxSystemMonitor::onUPowerPropertiesChanged(const QString& interfaceName,
                                                   const QVariantMap& changedProperties,
                                                   const QStringList& /*invalidatedProperties*/) {
    if (interfaceName != QStringLiteral("org.freedesktop.UPower")) return;
    if (changedProperties.contains(QStringLiteral("OnBattery"))) {
        setOnBattery(changedProperties.value(QStringLiteral("OnBattery")).toBool());
    }
}

void LinuxSystemMonitor::onPrepareForSleep(bool goingToSleep) {
    setDisplayAsleep(goingToSleep);
}

void LinuxSystemMonitor::onScreenSaverActiveChanged(bool active) {
    setDisplayAsleep(active);
}

void LinuxSystemMonitor::pollAudioState() {
    if (!m_audioMonitoringEnabled) return;
    if (m_audioProbe && m_audioProbe->state() != QProcess::NotRunning) return;

    const QString pactl = QStandardPaths::findExecutable(QStringLiteral("pactl"));
    const bool usePactl = !pactl.isEmpty();
    const QString program = usePactl
                                ? pactl
                                : QStandardPaths::findExecutable(QStringLiteral("wpctl"));
    if (program.isEmpty()) {
        setOtherAppPlayingAudio(false);
        return;
    }

    auto* probe = new QProcess(this);
    m_audioProbe = probe;
    connect(probe, qOverload<int, QProcess::ExitStatus>(&QProcess::finished),
            this, [this, probe, usePactl, program](int exitCode, QProcess::ExitStatus exitStatus) {
        const QByteArray output = probe->readAllStandardOutput();
        probe->deleteLater();
        if (m_audioProbe == probe) m_audioProbe = nullptr;
        if (!m_audioMonitoringEnabled) return;
        if (exitStatus != QProcess::NormalExit || exitCode != 0) {
            setOtherAppPlayingAudio(false);
            return;
        }
        if (!usePactl) {
            setOtherAppPlayingAudio(parseWpctlStatus(output));
            return;
        }
        bool hasUnidentifiedStream = false;
        const QList<SinkInputCandidate> candidates =
            parsePactlSinkInputs(output, &hasUnidentifiedStream);
        if (hasUnidentifiedStream) {
            setOtherAppPlayingAudio(true);
            return;
        }
        if (candidates.isEmpty()) {
            setOtherAppPlayingAudio(false);
            return;
        }
        // Sink inputs from native PipeWire clients (e.g. libmpv inside
        // VideoWallpaper) report the backend name ("mpv") on the stream itself
        // and only carry the real host identity on the owning Client entry.
        probePactlClients(program, candidates);
    });
    probe->setProgram(program);
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C"));
    env.insert(QStringLiteral("LANG"), QStringLiteral("C"));
    probe->setProcessEnvironment(env);
    probe->setArguments(usePactl
                            ? QStringList{QStringLiteral("list"), QStringLiteral("sink-inputs")}
                            : QStringList{QStringLiteral("status")});
    probe->start();
}

void LinuxSystemMonitor::cancelAudioProbe() {
    if (m_audioProbe) {
        QProcess* probe = m_audioProbe;
        m_audioProbe = nullptr;
        probe->disconnect(this);
        if (probe->state() != QProcess::NotRunning) {
            probe->kill();
        }
        probe->deleteLater();
    }
}

void LinuxSystemMonitor::probePactlClients(const QString& pactl,
                                           const QList<SinkInputCandidate>& candidates) {
    if (!m_audioMonitoringEnabled) return;
    if (m_audioProbe && m_audioProbe->state() != QProcess::NotRunning) return;

    auto* probe = new QProcess(this);
    m_audioProbe = probe;
    connect(probe, qOverload<int, QProcess::ExitStatus>(&QProcess::finished),
            this, [this, probe, candidates](int exitCode, QProcess::ExitStatus exitStatus) {
        const QByteArray output = probe->readAllStandardOutput();
        probe->deleteLater();
        if (m_audioProbe == probe) m_audioProbe = nullptr;
        if (!m_audioMonitoringEnabled) return;
        if (exitStatus != QProcess::NormalExit || exitCode != 0) {
            setOtherAppPlayingAudio(true);
            return;
        }
        const QList<SinkInputCandidate> otherSinkInputs =
            filterOtherActiveSinkInputs(output, candidates);
        if (otherSinkInputs.isEmpty()) {
            setOtherAppPlayingAudio(false);
            return;
        }
        // Avoid opening capture/monitor streams (e.g. parec --monitor-stream)
        setOtherAppPlayingAudio(hasPlayingAudioCandidate(otherSinkInputs));
    });
    probe->setProgram(pactl);
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("LC_ALL"), QStringLiteral("C"));
    env.insert(QStringLiteral("LANG"), QStringLiteral("C"));
    probe->setProcessEnvironment(env);
    probe->setArguments(QStringList{QStringLiteral("list"), QStringLiteral("clients")});
    probe->start();
}

QList<LinuxSystemMonitor::SinkInputCandidate> LinuxSystemMonitor::parsePactlSinkInputs(
    const QByteArray& output, bool* hasUnidentifiedStream) {
    if (hasUnidentifiedStream) *hasUnidentifiedStream = false;
    QList<SinkInputCandidate> candidates;
    const QString text = QString::fromUtf8(output);
    const QStringList blocks = text.split(QRegularExpression(QStringLiteral("(?m)^Sink Input #")),
                                          Qt::SkipEmptyParts);
    for (const QString& block : blocks) {
        const bool corked = block.contains(QRegularExpression(QStringLiteral("(?m)^\\s*Corked:\\s*yes\\b")));
        const bool muted = block.contains(QRegularExpression(QStringLiteral("(?m)^\\s*Mute:\\s*yes\\b")));
        if (corked || muted) continue;
        if (isSelfBlock(block)) continue;

        const QRegularExpressionMatch indexMatch =
            QRegularExpression(QStringLiteral("^(\\d+)\\b")).match(block);
        const QRegularExpressionMatch clientMatch =
            QRegularExpression(QStringLiteral("(?m)^\\s*Client:\\s*(\\d+)\\b")).match(block);
        if (!indexMatch.hasMatch() || !clientMatch.hasMatch()) {
            if (hasUnidentifiedStream) *hasUnidentifiedStream = true;
            return {};
        }
        candidates.append(SinkInputCandidate{
            indexMatch.captured(1),
            clientMatch.captured(1),
            extractProcessId(block),
        });
    }
    return candidates;
}

QList<LinuxSystemMonitor::SinkInputCandidate> LinuxSystemMonitor::filterOtherActiveSinkInputs(
    const QByteArray& clientsOutput, const QList<SinkInputCandidate>& candidates) {
    QHash<QString, bool> isSelfByClientId;
    QHash<QString, qint64> pidByClientId;
    QStringList candidateClientIds;
    for (const SinkInputCandidate& candidate : candidates) {
        if (!candidateClientIds.contains(candidate.clientId)) {
            candidateClientIds.append(candidate.clientId);
        }
    }

    const QString text = QString::fromUtf8(clientsOutput);
    const QStringList blocks = text.split(QRegularExpression(QStringLiteral("(?m)^Client #")),
                                          Qt::SkipEmptyParts);
    for (const QString& block : blocks) {
        const QRegularExpressionMatch idMatch =
            QRegularExpression(QStringLiteral("^(\\d+)\\b")).match(block);
        if (!idMatch.hasMatch()) continue;
        const QString clientId = idMatch.captured(1);
        if (!candidateClientIds.contains(clientId)) continue;

        isSelfByClientId.insert(clientId, isSelfBlock(block));
        const qint64 pid = extractProcessId(block);
        if (pid > 0) {
            pidByClientId.insert(clientId, pid);
        }
    }

    QList<SinkInputCandidate> otherCandidates;
    for (SinkInputCandidate candidate : candidates) {
        if (!isSelfByClientId.value(candidate.clientId, false)) {
            if (candidate.pid <= 0) {
                candidate.pid = pidByClientId.value(candidate.clientId, 0);
            }
            otherCandidates.append(candidate);
        }
    }
    return otherCandidates;
}

bool LinuxSystemMonitor::hasPlayingAudioCandidate(const QList<SinkInputCandidate>& candidates) {
    const QHash<qint64, bool> playingByPid = queryMprisPlayingByPid();
    for (const SinkInputCandidate& candidate : candidates) {
        bool hasMprisMatch = false;
        const bool mprisPlaying =
            lookupMprisPlayingForProcess(candidate.pid, playingByPid, &hasMprisMatch);
        if (hasMprisMatch) {
            if (mprisPlaying) return true;
            continue;
        }
        // Without MPRIS metadata, fall back to the open uncorked/unmuted stream state.
        return true;
    }
    return false;
}

bool LinuxSystemMonitor::parseWpctlStatus(const QByteArray& output) {
    const QString text = QString::fromUtf8(output);
    bool inStreams = false;
    const QStringList lines = text.split('\n');
    for (const QString& line : lines) {
        const QString trimmed = line.trimmed();
        if (trimmed.contains(QStringLiteral("Streams:"))) {
            inStreams = true;
            continue;
        }
        if (inStreams && (trimmed.startsWith(QStringLiteral("Video"))
                          || trimmed.startsWith(QStringLiteral("Settings")))) {
            break;
        }
        if (!inStreams) continue;
        if (!trimmed.contains(QStringLiteral("[active]"))) continue;
        if (isSelfAudioName(trimmed)) continue;
        return true;
    }
    return false;
}

void LinuxSystemMonitor::setOnBattery(bool value) {
    if (m_onBattery == value) return;
    m_onBattery = value;
    emit onBatteryChanged(value);
}

void LinuxSystemMonitor::setDisplayAsleep(bool value) {
    if (m_displayAsleep == value) return;
    m_displayAsleep = value;
    emit displayAsleepChanged(value);
}

void LinuxSystemMonitor::setOtherAppPlayingAudio(bool value) {
    if (m_otherAppPlayingAudio == value) return;
    m_otherAppPlayingAudio = value;
    emit otherAppPlayingAudioChanged(value);
}

} // namespace Mirage
