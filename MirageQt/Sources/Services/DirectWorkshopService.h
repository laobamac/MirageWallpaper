// Copyright © 2026 王孝慈. All rights reserved.
#pragma once

#include "Services/WorkshopModels.h"

#include <QByteArray>
#include <QDateTime>
#include <QHash>
#include <QJsonObject>
#include <QObject>
#include <QPointer>
#include <QProcess>
#include <QString>

#include <functional>

namespace Mirage {

// DirectWorkshopService — Qt host client for the optional private DirectWorkshop
// assembly (MirageDirectWorkshop.dll), mirroring macOS DirectWorkshopService.swift.
// Communicates via newline-delimited JSON over stdin/stdout using MirageSteamService's
// `--exec-assembly` entry point.
class DirectWorkshopService : public QObject {
    Q_OBJECT

public:
    using DownloadCallback = std::function<void(const DownloadState&)>;

    explicit DirectWorkshopService(QObject* parent = nullptr);
    ~DirectWorkshopService() override;

    bool isEnabled() const { return m_enabled; }
    bool isActivated() const { return m_activated; }
    bool isChecking() const { return m_checking; }
    bool isAvailable() const;
    bool isReady() const { return m_enabled && m_activated && isAvailable(); }
    bool blocksSteamCommunity() const { return m_enabled; }
    bool requestsDirectMode() const;

    QString deviceCode() const { return m_deviceCode; }
    QString errorMessage() const { return m_errorMessage; }
    QDateTime expiresAt() const { return m_expiresAt; }

    void refresh(bool enableAfterValidation = false);
    void activate(const QString& code);
    void setEnabled(bool enabled);
    void removeActivation();

    void download(const QString& workshopId, const QString& taskId,
                  const QString& outputRoot, DownloadCallback progress);
    void cancel(const QString& taskId);
    void shutdown();

    static QString messageForErrorCode(const QString& code);

signals:
    void stateChanged();

private:
    struct LaunchConfig {
        QString executable;
        QStringList arguments;
        QString runtimeRoot;
        bool valid() const { return !executable.isEmpty(); }
    };

    struct Job {
        QPointer<QProcess> process;
        QByteArray buffer;
        bool terminal = false;
        bool control = false;
        std::function<void(const QJsonObject&)> onEvent;
        std::function<void(const QString&)> onFailure;
    };

    LaunchConfig locateLaunchConfig() const;
    QString locateAssemblyPath() const;
    QString locateDotnetExecutable() const;

    void run(const QString& id, const QJsonObject& command, bool control,
             std::function<void(const QJsonObject&)> onEvent,
             std::function<void(const QString&)> onFailure);
    void consume(const QString& id, const QByteArray& chunk);
    void cancelJob(const QString& id);
    void stopAll();

    void setExpiryFromEvent(const QJsonObject& event);
    QString readCode() const;
    bool saveCode(const QString& code) const;
    bool deleteCode() const;
    void setError(const QString& message);
    void saveEnabledFlag(bool enabled) const;
    bool loadEnabledFlag() const;

    bool m_enabled = false;
    bool m_activated = false;
    bool m_checking = false;
    QString m_deviceCode;
    QString m_errorMessage;
    QDateTime m_expiresAt;
    QString m_activationCode;
    QString m_generation;
    QHash<QString, Job*> m_jobs;
};

} // namespace Mirage
