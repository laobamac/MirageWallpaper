#pragma once

#include <QList>
#include <QObject>
#include <QPointer>
#include <QProcess>
#include <QStringList>
#include <QTimer>

namespace Mirage {

// Monitors Linux host state for playback rules
class LinuxSystemMonitor final : public QObject {
    Q_OBJECT

public:
    explicit LinuxSystemMonitor(QObject* parent = nullptr);
    ~LinuxSystemMonitor() override;

    void start();
    void stop();
    void setAudioMonitoringEnabled(bool enabled);

    bool onBattery() const { return m_onBattery; }
    bool displayAsleep() const { return m_displayAsleep; }
    bool otherAppPlayingAudio() const { return m_otherAppPlayingAudio; }

signals:
    void onBatteryChanged(bool onBattery);
    void displayAsleepChanged(bool asleep);
    void otherAppPlayingAudioChanged(bool playing);

private slots:
    void onUPowerPropertiesChanged(const QString& interfaceName,
                                   const QVariantMap& changedProperties,
                                   const QStringList& invalidatedProperties);
    void onPrepareForSleep(bool goingToSleep);
    void onScreenSaverActiveChanged(bool active);
    void pollAudioState();

private:
    struct SinkInputCandidate {
        QString index;
        QString clientId;
        qint64 pid = 0;
    };

    void refreshBatteryState();
    void setOnBattery(bool value);
    void setDisplayAsleep(bool value);
    void setOtherAppPlayingAudio(bool value);
    void probePactlClients(const QString& pactl, const QList<SinkInputCandidate>& candidates);
    void cancelAudioProbe();
    static QList<SinkInputCandidate> parsePactlSinkInputs(const QByteArray& output,
                                                         bool* hasUnidentifiedStream);
    static QList<SinkInputCandidate> filterOtherActiveSinkInputs(
        const QByteArray& clientsOutput, const QList<SinkInputCandidate>& candidates);
    static bool hasPlayingAudioCandidate(const QList<SinkInputCandidate>& candidates);
    static bool parseWpctlStatus(const QByteArray& output);

    bool m_started = false;
    bool m_audioMonitoringEnabled = false;
    bool m_onBattery = false;
    bool m_displayAsleep = false;
    bool m_otherAppPlayingAudio = false;
    QTimer* m_audioTimer = nullptr;
    QPointer<QProcess> m_audioProbe;
};

} // namespace Mirage
