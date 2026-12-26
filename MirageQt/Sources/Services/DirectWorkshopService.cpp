// Copyright © 2026 王孝慈. All rights reserved.
#include "Services/DirectWorkshopService.h"

#include "Services/SecretService.h"

#include <QCoreApplication>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QSettings>
#include <QTimeZone>
#include <QTimer>
#include <QUuid>

#include <csignal>

namespace Mirage {
namespace {

constexpr const char* kEnabledSettingsKey = "DirectWorkshop/enabled";
constexpr const char* kSecretAccount = "direct-workshop:activation";
constexpr int kControlTimeoutMs = 15000;
constexpr int kMaxBufferBytes = 1024 * 1024;
constexpr int kMaxActivationCodeBytes = 2048;

} // namespace

DirectWorkshopService::DirectWorkshopService(QObject* parent)
    : QObject(parent) {
    if (loadEnabledFlag()) {
        QTimer::singleShot(0, this, [this] {
            if (loadEnabledFlag()) refresh(true);
        });
    }
}

DirectWorkshopService::~DirectWorkshopService() {
    shutdown();
}

bool DirectWorkshopService::isAvailable() const {
    return locateLaunchConfig().valid();
}

bool DirectWorkshopService::requestsDirectMode() const {
    return loadEnabledFlag() && isAvailable();
}

QString DirectWorkshopService::locateAssemblyPath() const {
    const QByteArray env = qgetenv("MIRAGE_DIRECT_WORKSHOP_DLL");
    if (!env.isEmpty()) {
        const QString path = QString::fromLocal8Bit(env);
        if (QFileInfo::exists(path)) return path;
    }
    const QStringList candidates = {
        QDir(QStringLiteral(MIRAGEQT_RUNTIME_DIR))
            .filePath(QStringLiteral("DirectWorkshop/MirageDirectWorkshop.dll")),
        QDir(QCoreApplication::applicationDirPath())
            .filePath(QStringLiteral("DirectWorkshop/MirageDirectWorkshop.dll")),
        QDir(QStringLiteral(MIRAGEQT_REPO_ROOT))
            .filePath(QStringLiteral("../MirageDirectWorkshopPrivate/dist/MirageDirectWorkshop.dll")),
    };
    for (const QString& candidate : candidates) {
        if (QFileInfo::exists(candidate)) return QDir::cleanPath(candidate);
    }
    return QString();
}

QString DirectWorkshopService::locateDotnetExecutable() const {
    const QByteArray env = qgetenv("MIRAGE_STEAM_SERVICE_PATH");
    if (!env.isEmpty()) {
        const QString path = QString::fromLocal8Bit(env);
        if (QFileInfo(path).isExecutable()) return path;
    }
    const QStringList candidates = {
        QDir(QStringLiteral(MIRAGEQT_RUNTIME_DIR))
            .filePath(QStringLiteral("SteamService/linux-x64/runtime/dotnet")),
        QDir(QCoreApplication::applicationDirPath())
            .filePath(QStringLiteral("SteamService/linux-x64/runtime/dotnet")),
        QDir(QStringLiteral(MIRAGEQT_REPO_ROOT))
            .filePath(QStringLiteral("SteamService/build/linux-x64/runtime/dotnet")),
    };
    for (const QString& candidate : candidates) {
        if (QFileInfo(candidate).isExecutable()) return candidate;
    }
    return QString();
}

DirectWorkshopService::LaunchConfig DirectWorkshopService::locateLaunchConfig() const {
    const QString assembly = locateAssemblyPath();
    if (assembly.isEmpty()) return {};
    const QString dotnet = locateDotnetExecutable();
    if (dotnet.isEmpty()) return {};

    QDir bundleRoot = QFileInfo(dotnet).dir(); // runtime/
    bundleRoot.cdUp();                         // linux-x64/
    const QString serviceAssembly = bundleRoot.filePath(QStringLiteral("app/MirageSteamService.dll"));
    if (!QFileInfo::exists(serviceAssembly)) return {};

    LaunchConfig config;
    config.executable = dotnet;
    config.arguments = { serviceAssembly, QStringLiteral("--exec-assembly"), assembly };
    config.runtimeRoot = bundleRoot.filePath(QStringLiteral("runtime"));
    return config;
}

void DirectWorkshopService::refresh(bool enableAfterValidation) {
    if (m_checking) return;
    if (!isAvailable()) {
        m_errorMessage = QStringLiteral("此版本未包含免登录下载组件");
        m_enabled = false;
        saveEnabledFlag(false);
        emit stateChanged();
        return;
    }

    const QString token = QUuid::createUuid().toString(QUuid::WithoutBraces);
    m_generation = token;
    m_checking = true;
    m_errorMessage.clear();
    emit stateChanged();

    const QString saved = readCode();
    QJsonObject command;
    if (saved.isEmpty()) {
        command.insert(QStringLiteral("command"), QStringLiteral("device"));
    } else {
        command.insert(QStringLiteral("command"), QStringLiteral("verify"));
        command.insert(QStringLiteral("activationCode"), saved);
    }

    run(token, command, true,
        [this, token, saved, enableAfterValidation](const QJsonObject& event) {
            if (m_generation != token) return;
            m_checking = false;
            const QString dev = event.value(QStringLiteral("deviceCode")).toString();
            if (!dev.isEmpty()) m_deviceCode = dev;
            m_activated = !saved.isEmpty();
            m_activationCode = saved;
            setExpiryFromEvent(event);
            if (saved.isEmpty()) {
                m_enabled = false;
                saveEnabledFlag(false);
            } else if (enableAfterValidation && m_activated) {
                m_enabled = true;
                saveEnabledFlag(true);
            }
            emit stateChanged();
        },
        [this, token](const QString& code) {
            if (m_generation != token) return;
            m_checking = false;
            m_activated = false;
            m_enabled = false;
            saveEnabledFlag(false);
            m_errorMessage = messageForErrorCode(code);
            emit stateChanged();

            if (m_deviceCode.isEmpty()) {
                const QString devToken = QUuid::createUuid().toString(QUuid::WithoutBraces);
                QJsonObject devCmd;
                devCmd.insert(QStringLiteral("command"), QStringLiteral("device"));
                run(devToken, devCmd, true,
                    [this](const QJsonObject& event) {
                        const QString dev = event.value(QStringLiteral("deviceCode")).toString();
                        if (!dev.isEmpty()) {
                            m_deviceCode = dev;
                            emit stateChanged();
                        }
                    },
                    [](const QString&) {});
            }
        });
}

void DirectWorkshopService::activate(const QString& code) {
    if (m_checking) return;
    const QString normalized = code.trimmed();
    const QByteArray utf8 = normalized.toUtf8();
    if (normalized.isEmpty() || utf8.size() > kMaxActivationCodeBytes) {
        setError(messageForErrorCode(QStringLiteral("ACTIVATION_INVALID")));
        return;
    }

    const QString token = QUuid::createUuid().toString(QUuid::WithoutBraces);
    m_generation = token;
    m_checking = true;
    m_errorMessage.clear();
    emit stateChanged();

    QJsonObject command;
    command.insert(QStringLiteral("command"), QStringLiteral("verify"));
    command.insert(QStringLiteral("activationCode"), normalized);

    run(token, command, true,
        [this, token, normalized](const QJsonObject& event) {
            if (m_generation != token) return;
            m_checking = false;
            if (!saveCode(normalized)) {
                setError(QStringLiteral("无法将激活信息保存到系统密钥环"));
                return;
            }
            m_activationCode = normalized;
            const QString dev = event.value(QStringLiteral("deviceCode")).toString();
            if (!dev.isEmpty()) m_deviceCode = dev;
            m_activated = true;
            setExpiryFromEvent(event);
            m_enabled = isAvailable();
            saveEnabledFlag(m_enabled);
            emit stateChanged();
        },
        [this, token](const QString& code) {
            if (m_generation != token) return;
            m_checking = false;
            setError(messageForErrorCode(code));
        });
}

void DirectWorkshopService::setEnabled(bool enabled) {
    if (enabled && !m_activated) {
        refresh(true);
        return;
    }
    m_errorMessage.clear();
    m_enabled = enabled && isAvailable() && m_activated;
    saveEnabledFlag(m_enabled);
    if (!m_enabled) stopAll();
    emit stateChanged();
}

void DirectWorkshopService::removeActivation() {
    m_generation = QUuid::createUuid().toString(QUuid::WithoutBraces);
    m_enabled = false;
    saveEnabledFlag(false);
    stopAll();
    m_checking = false;
    if (!deleteCode()) {
        setError(QStringLiteral("无法清除系统密钥环中的激活信息"));
        return;
    }
    m_activationCode.clear();
    m_activated = false;
    m_expiresAt = QDateTime();
    m_errorMessage.clear();
    emit stateChanged();
}

void DirectWorkshopService::download(const QString& workshopId, const QString& taskId,
                                     const QString& outputRoot, DownloadCallback progress) {
    auto emitFailed = [&progress](const QString& message) {
        if (!progress) return;
        DownloadState state;
        state.kind = DownloadStateKind::Failed;
        state.message = message;
        progress(state);
    };

    if (!isReady()) {
        emitFailed(QStringLiteral("请先激活并开启免登录下载"));
        return;
    }
    if (m_expiresAt.isValid() && m_expiresAt <= QDateTime::currentDateTimeUtc()) {
        m_activated = false;
        m_enabled = false;
        saveEnabledFlag(false);
        emit stateChanged();
        emitFailed(messageForErrorCode(QStringLiteral("ACTIVATION_EXPIRED")));
        return;
    }

    QJsonObject command;
    command.insert(QStringLiteral("command"), QStringLiteral("download"));
    command.insert(QStringLiteral("activationCode"), m_activationCode);
    command.insert(QStringLiteral("workshopId"), workshopId);
    command.insert(QStringLiteral("outputRoot"), outputRoot);

    run(taskId, command, false,
        [progress, outputRoot, workshopId](const QJsonObject& event) {
            if (!progress) return;
            const QString stateName = event.value(QStringLiteral("state")).toString();
            DownloadState state;
            if (stateName == QLatin1String("resolving") || stateName == QLatin1String("validating")) {
                state.kind = DownloadStateKind::Resolving;
                state.message = stateName == QLatin1String("validating")
                    ? QStringLiteral("正在校验下载内容…")
                    : QStringLiteral("正在解析下载信息…");
                progress(state);
            } else if (stateName == QLatin1String("completed")) {
                state.kind = DownloadStateKind::Completed;
                state.percent = 100.0;
                state.outputPath = event.value(QStringLiteral("outputPath")).toString(
                    QDir(outputRoot).filePath(workshopId));
                progress(state);
            } else if (stateName == QLatin1String("downloading")) {
                state.kind = DownloadStateKind::Downloading;
                state.bytesReceived = static_cast<qint64>(event.value(QStringLiteral("receivedBytes")).toDouble(0.0));
                state.totalBytes = static_cast<qint64>(event.value(QStringLiteral("totalBytes")).toDouble(0.0));
                state.bytesPerSecond = event.value(QStringLiteral("bytesPerSecond")).toDouble(0.0);
                if (state.totalBytes > 0) {
                    state.percent = static_cast<double>(state.bytesReceived) * 100.0 / static_cast<double>(state.totalBytes);
                }
                progress(state);
            }
        },
        [progress](const QString& code) {
            if (!progress) return;
            DownloadState state;
            state.kind = DownloadStateKind::Failed;
            state.message = messageForErrorCode(code);
            progress(state);
        });
}

void DirectWorkshopService::cancel(const QString& taskId) {
    cancelJob(taskId);
}

void DirectWorkshopService::shutdown() {
    stopAll();
}

void DirectWorkshopService::run(const QString& id, const QJsonObject& command, bool control,
                                std::function<void(const QJsonObject&)> onEvent,
                                std::function<void(const QString&)> onFailure) {
    const LaunchConfig config = locateLaunchConfig();
    if (!config.valid()) {
        if (onFailure) onFailure(QStringLiteral("COMPONENT_UNAVAILABLE"));
        return;
    }

    cancelJob(id);

    auto* job = new Job();
    job->control = control;
    job->onEvent = std::move(onEvent);
    job->onFailure = std::move(onFailure);

    auto* process = new QProcess(this);
    process->setProcessChannelMode(QProcess::SeparateChannels);
    process->setReadChannel(QProcess::StandardOutput);
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("DOTNET_ROOT"), config.runtimeRoot);
    env.insert(QStringLiteral("DOTNET_MULTILEVEL_LOOKUP"), QStringLiteral("0"));
    env.insert(QStringLiteral("DOTNET_EnableDiagnostics"), QStringLiteral("0"));
    process->setProcessEnvironment(env);
    job->process = process;
    m_jobs.insert(id, job);

    connect(process, &QProcess::readyReadStandardOutput, this, [this, id] {
        Job* current = m_jobs.value(id, nullptr);
        if (!current || !current->process) return;
        consume(id, current->process->readAllStandardOutput());
    });

    connect(process, &QProcess::finished, this, [this, id, job](int, QProcess::ExitStatus) {
        if (m_jobs.value(id, nullptr) != job) return;
        const bool wasTerminal = job->terminal;
        auto failure = job->onFailure;
        m_jobs.remove(id);
        if (job->process) job->process->deleteLater();
        delete job;
        if (!wasTerminal && failure) failure(QStringLiteral("DIRECT_DOWNLOAD_FAILED"));
    });

    process->start(config.executable, config.arguments);
    if (!process->waitForStarted(3000)) {
        auto failure = job->onFailure;
        m_jobs.remove(id);
        process->deleteLater();
        delete job;
        if (failure) failure(QStringLiteral("COMPONENT_UNAVAILABLE"));
        return;
    }

    QByteArray payload = QJsonDocument(command).toJson(QJsonDocument::Compact);
    payload.append('\n');
    process->write(payload);
    process->closeWriteChannel();

    if (control) {
        QTimer::singleShot(kControlTimeoutMs, this, [this, id, job] {
            if (m_jobs.value(id, nullptr) != job) return;
            cancelJob(id);
        });
    }
}

void DirectWorkshopService::consume(const QString& id, const QByteArray& chunk) {
    Job* job = m_jobs.value(id, nullptr);
    if (!job) return;
    job->buffer.append(chunk);
    if (job->buffer.size() > kMaxBufferBytes) {
        cancelJob(id);
        return;
    }

    while (true) {
        const int newline = job->buffer.indexOf('\n');
        if (newline < 0) break;
        const QByteArray line = job->buffer.left(newline);
        job->buffer.remove(0, newline + 1);
        if (job->terminal) continue;

        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(line, &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject()) continue;
        const QJsonObject obj = doc.object();
        const QString type = obj.value(QStringLiteral("type")).toString();
        if (type == QLatin1String("error")) {
            job->terminal = true;
            const QString code = obj.value(QStringLiteral("errorCode")).toString(QStringLiteral("DIRECT_DOWNLOAD_FAILED"));
            if (job->onFailure) job->onFailure(code);
        } else {
            if (type == QLatin1String("response") || obj.value(QStringLiteral("state")).toString() == QLatin1String("completed")) {
                job->terminal = true;
            }
            if (job->onEvent) job->onEvent(obj);
        }
    }
}

void DirectWorkshopService::cancelJob(const QString& id) {
    Job* job = m_jobs.take(id);
    if (!job) return;
    const bool wasTerminal = job->terminal;
    auto failure = job->onFailure;
    QPointer<QProcess> proc = job->process;
    delete job;
    if (proc && proc->state() != QProcess::NotRunning) {
        const qint64 pid = proc->processId();
        proc->terminate();
        QTimer::singleShot(2000, this, [proc, pid] {
            if (proc && proc->state() != QProcess::NotRunning) {
                if (pid > 0) ::kill(static_cast<pid_t>(pid), SIGKILL);
                proc->kill();
            }
        });
    }
    if (proc) proc->deleteLater();
    if (!wasTerminal && failure) failure(QStringLiteral("DOWNLOAD_CANCELLED"));
}

void DirectWorkshopService::stopAll() {
    const QStringList ids = m_jobs.keys();
    for (const QString& id : ids) cancelJob(id);
}

void DirectWorkshopService::setExpiryFromEvent(const QJsonObject& event) {
    const qint64 seconds = static_cast<qint64>(event.value(QStringLiteral("expiresAt")).toDouble(0.0));
    m_expiresAt = seconds > 0 ? QDateTime::fromSecsSinceEpoch(seconds, QTimeZone::utc()) : QDateTime();
}

QString DirectWorkshopService::readCode() const {
    QByteArray value;
    if (!SecretService::read(QString::fromLatin1(kSecretAccount), value)) return QString();
    return QString::fromUtf8(value);
}

bool DirectWorkshopService::saveCode(const QString& code) const {
    return SecretService::write(QString::fromLatin1(kSecretAccount), code.toUtf8());
}

bool DirectWorkshopService::deleteCode() const {
    return SecretService::remove(QString::fromLatin1(kSecretAccount));
}

void DirectWorkshopService::setError(const QString& message) {
    m_errorMessage = message;
    emit stateChanged();
}

void DirectWorkshopService::saveEnabledFlag(bool enabled) const {
    QSettings settings;
    settings.setValue(QString::fromLatin1(kEnabledSettingsKey), enabled);
}

bool DirectWorkshopService::loadEnabledFlag() const {
    QSettings settings;
    return settings.value(QString::fromLatin1(kEnabledSettingsKey), false).toBool();
}

QString DirectWorkshopService::messageForErrorCode(const QString& code) {
    if (code == QLatin1String("ACTIVATION_INVALID")) return QStringLiteral("激活码无效，请检查后重试");
    if (code == QLatin1String("ACTIVATION_DEVICE_MISMATCH")) return QStringLiteral("此激活码不适用于本机，请使用本机设备码领取");
    if (code == QLatin1String("ACTIVATION_EXPIRED")) return QStringLiteral("激活码已过期，请领取新的激活码");
    if (code == QLatin1String("DEVICE_UNAVAILABLE")) return QStringLiteral("无法读取本机设备标识");
    if (code == QLatin1String("COMPONENT_UNAVAILABLE")) return QStringLiteral("此版本未包含免登录下载组件");
    if (code == QLatin1String("DIRECT_UPSTREAM_UNAVAILABLE") || code == QLatin1String("MANIFEST_DOWNLOAD_FAILED")) {
        return QStringLiteral("免登录下载服务暂不可用，请稍后重试");
    }
    if (code == QLatin1String("WORKSHOP_DETAILS_UNAVAILABLE") ||
        code == QLatin1String("CONTENT_MANIFEST_MISSING") ||
        code == QLatin1String("WRONG_APP") ||
        code == QLatin1String("EMPTY_MANIFEST")) {
        return QStringLiteral("无法获取此创意工坊作品的下载内容");
    }
    if (code == QLatin1String("UNSAFE_PATH") ||
        code == QLatin1String("VALIDATION_FAILED") ||
        code == QLatin1String("PROJECT_JSON_MISSING") ||
        code == QLatin1String("INVALID_CONTENT_SIZE")) {
        return QStringLiteral("下载内容未通过安全或完整性校验");
    }
    if (code == QLatin1String("DOWNLOAD_CANCELLED")) return QStringLiteral("下载已取消");
    return QStringLiteral("免登录下载失败，请检查网络后重试");
}

} // namespace Mirage
