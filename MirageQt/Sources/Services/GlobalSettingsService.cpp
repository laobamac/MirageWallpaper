#include "Services/GlobalSettingsService.h"

#include "Services/LinuxSystemIntegration.h"
#include "Services/Paths.h"

#include <QCoreApplication>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>

namespace Mirage {
namespace {

QString settingsPath();

QString value(const QJsonObject& object, const char* key, const QString& fallback) {
    return object.value(QString::fromLatin1(key)).toString(fallback);
}

bool value(const QJsonObject& object, const char* key, bool fallback) {
    return object.value(QString::fromLatin1(key)).toBool(fallback);
}

int value(const QJsonObject& object, const char* key, int fallback) {
    return object.value(QString::fromLatin1(key)).toInt(fallback);
}

double value(const QJsonObject& object, const char* key, double fallback) {
    return object.value(QString::fromLatin1(key)).toDouble(fallback);
}

QJsonObject toJson(const GlobalSettings& s) {
    QJsonObject object;
    object["otherApplicationFocused"] = s.otherApplicationFocused;
    object["otherApplicationFullscreen"] = s.otherApplicationFullscreen;
    object["otherApplicationPlayingAudio"] = s.otherApplicationPlayingAudio;
    object["displayAsleep"] = s.displayAsleep;
    object["laptopOnBattery"] = s.laptopOnBattery;
    object["pauseOnCoverage"] = s.pauseOnCoverage;
    object["coverageThreshold"] = s.coverageThreshold;
    object["antiAliasing"] = s.antiAliasing;
    object["postProcessing"] = s.postProcessing;
    object["textureResolution"] = s.textureResolution;
    object["reflections"] = s.reflections;
    object["fps"] = s.fps;
    object["wallpaperLoadSource"] = s.wallpaperLoadSource;
    object["enableHDR"] = s.enableHDR;
    object["autoStart"] = s.autoStart;
    object["hideTrayIcon"] = s.hideTrayIcon;
    object["monochromeTrayIcon"] = s.monochromeTrayIcon;
    object["developerMode"] = s.developerMode;
    object["safeMode"] = s.safeMode;
    object["language"] = s.language;
    object["appearance"] = s.appearance;
    object["audioOutput"] = s.audioOutput;
    object["reloadWhenChangingOutputDevice"] = s.reloadWhenChangingOutputDevice;
    object["masterVolume"] = s.masterVolume;
    object["globalMuted"] = s.globalMuted;
    object["enableSpectrum"] = s.enableSpectrum;
    object["videoFramework"] = s.videoFramework;
    object["processPriority"] = s.processPriority;
    object["pauseOnVRAMExhausted"] = s.pauseOnVRAMExhausted;
    object["restartAfterCrashing"] = s.restartAfterCrashing;
    object["logLevel"] = s.logLevel;
    object["verboseLog"] = s.verboseLog;
    object["autoRefresh"] = s.autoRefresh;
    object["steamAPIEndpoint"] = s.steamAPIEndpoint;
    object["steamAPIKey"] = s.steamAPIKey;
    object["customWorkshopDirectory"] = s.customWorkshopDirectory;
    object["customImportedDirectory"] = s.customImportedDirectory;
    return object;
}

GlobalSettings fromJson(const QJsonObject& object) {
    GlobalSettings s;
    s.otherApplicationFocused = value(object, "otherApplicationFocused", s.otherApplicationFocused);
    s.otherApplicationFullscreen = value(object, "otherApplicationFullscreen", s.otherApplicationFullscreen);
    s.otherApplicationPlayingAudio = value(object, "otherApplicationPlayingAudio", s.otherApplicationPlayingAudio);
    s.displayAsleep = value(object, "displayAsleep", s.displayAsleep);
    s.laptopOnBattery = value(object, "laptopOnBattery", s.laptopOnBattery);
    s.pauseOnCoverage = value(object, "pauseOnCoverage", s.pauseOnCoverage);
    s.coverageThreshold = value(object, "coverageThreshold", s.coverageThreshold);
    s.antiAliasing = value(object, "antiAliasing", s.antiAliasing);
    s.postProcessing = value(object, "postProcessing", s.postProcessing);
    s.textureResolution = value(object, "textureResolution", s.textureResolution);
    s.reflections = value(object, "reflections", s.reflections);
    s.fps = value(object, "fps", s.fps);
    s.wallpaperLoadSource = value(object, "wallpaperLoadSource", s.wallpaperLoadSource);
    s.enableHDR = value(object, "enableHDR", s.enableHDR);
    s.autoStart = value(object, "autoStart", s.autoStart);
    s.hideTrayIcon = value(object, "hideTrayIcon", s.hideTrayIcon);
    s.monochromeTrayIcon = value(object, "monochromeTrayIcon", s.monochromeTrayIcon);
    s.developerMode = value(object, "developerMode", s.developerMode);
    s.safeMode = value(object, "safeMode", s.safeMode);
    s.language = value(object, "language", s.language);
    s.appearance = value(object, "appearance", s.appearance);
    s.audioOutput = value(object, "audioOutput", s.audioOutput);
    s.reloadWhenChangingOutputDevice = value(object, "reloadWhenChangingOutputDevice", s.reloadWhenChangingOutputDevice);
    s.masterVolume = value(object, "masterVolume", s.masterVolume);
    s.globalMuted = value(object, "globalMuted", s.globalMuted);
    s.enableSpectrum = value(object, "enableSpectrum", s.enableSpectrum);
    s.videoFramework = value(object, "videoFramework", s.videoFramework);
    s.processPriority = value(object, "processPriority", s.processPriority);
    s.pauseOnVRAMExhausted = value(object, "pauseOnVRAMExhausted", s.pauseOnVRAMExhausted);
    s.restartAfterCrashing = value(object, "restartAfterCrashing", s.restartAfterCrashing);
    s.logLevel = value(object, "logLevel", s.logLevel);
    s.verboseLog = value(object, "verboseLog", s.verboseLog);
    s.autoRefresh = value(object, "autoRefresh", s.autoRefresh);
    s.steamAPIEndpoint = value(object, "steamAPIEndpoint", s.steamAPIEndpoint);
    s.steamAPIKey = value(object, "steamAPIKey", s.steamAPIKey);
    s.customWorkshopDirectory = value(object, "customWorkshopDirectory", s.customWorkshopDirectory);
    s.customImportedDirectory = value(object, "customImportedDirectory", s.customImportedDirectory);
    return s;
}

GlobalSettings sanitized(GlobalSettings settings) {
    const QSet<QString> playback = {QStringLiteral("keepRunning"), QStringLiteral("mute"),
                                    QStringLiteral("pause"), QStringLiteral("stop")};
    const QSet<QString> runningMutePause = {QStringLiteral("keepRunning"), QStringLiteral("mute"),
                                            QStringLiteral("pause")};
    const QSet<QString> runningPauseStop = {QStringLiteral("keepRunning"), QStringLiteral("pause"),
                                            QStringLiteral("stop")};
    auto validOr = [](QString value, const QSet<QString>& accepted, const QString& fallback) {
        return accepted.contains(value) ? value : fallback;
    };
    settings.otherApplicationFocused = validOr(settings.otherApplicationFocused, runningMutePause, QStringLiteral("keepRunning"));
    settings.otherApplicationFullscreen = validOr(settings.otherApplicationFullscreen, playback, QStringLiteral("keepRunning"));
    settings.otherApplicationPlayingAudio = validOr(settings.otherApplicationPlayingAudio, runningMutePause, QStringLiteral("keepRunning"));
    settings.displayAsleep = validOr(settings.displayAsleep, runningPauseStop, QStringLiteral("keepRunning"));
    settings.laptopOnBattery = validOr(settings.laptopOnBattery, runningPauseStop, QStringLiteral("keepRunning"));
    settings.antiAliasing = validOr(settings.antiAliasing,
                                    {QStringLiteral("none"), QStringLiteral("msaa_x2"), QStringLiteral("msaa_x4"), QStringLiteral("msaa_x8")},
                                    QStringLiteral("msaa_x2"));
    settings.postProcessing = validOr(settings.postProcessing,
                                      {QStringLiteral("disabled"), QStringLiteral("enabled"), QStringLiteral("ultra")},
                                      QStringLiteral("disabled"));
    if (settings.textureResolution == QStringLiteral("original"))
        settings.textureResolution = QStringLiteral("highQuality");
    settings.textureResolution = validOr(settings.textureResolution,
                                         {QStringLiteral("highQuality"), QStringLiteral("automatic"), QStringLiteral("highPerformance")},
                                         QStringLiteral("automatic"));
    settings.appearance = validOr(settings.appearance,
                                  {QStringLiteral("light"), QStringLiteral("dark"), QStringLiteral("followSystem")},
                                  QStringLiteral("followSystem"));
    settings.steamAPIEndpoint = validOr(settings.steamAPIEndpoint,
                                        {QStringLiteral("official"), QStringLiteral("mirror")},
                                        QStringLiteral("official"));
    settings.fps = qBound(10, settings.fps, 120);
    settings.coverageThreshold = qBound(1, settings.coverageThreshold, 100);
    settings.wallpaperLoadSource = validOr(settings.wallpaperLoadSource,
                                           {QStringLiteral("disk"), QStringLiteral("memory")},
                                           QStringLiteral("disk"));
    settings.masterVolume = qBound(0.0, settings.masterVolume, 1.0);
    settings.steamAPIKey = settings.steamAPIKey.trimmed();
    return settings;
}

bool writeSettings(const GlobalSettings& settings, QString* error) {
    QSaveFile file(settingsPath());
    if (!file.open(QIODevice::WriteOnly)) {
        if (error) *error = file.errorString();
        return false;
    }
    const QByteArray bytes = QJsonDocument(toJson(settings)).toJson(QJsonDocument::Indented);
    if (file.write(bytes) != bytes.size() || !file.commit()) {
        if (error) *error = file.errorString();
        return false;
    }
    return true;
}

QString settingsPath() {
    return Paths::configDir() + "/settings.json";
}

} // namespace

GlobalSettingsService::GlobalSettingsService(QObject* parent)
    : QObject(parent) {
    qRegisterMetaType<Mirage::GlobalSettings>();
    reload();
}

const GlobalSettings& GlobalSettingsService::settings() const {
    return m_settings;
}

bool GlobalSettingsService::setSettings(const GlobalSettings& settings, QString* error) {
    const GlobalSettings next = sanitized(settings);
    if (!writeSettings(next, error)) return false;
    const bool autoStartChanged = next.autoStart != m_settings.autoStart;
    m_settings = next;
    if (autoStartChanged) {
        LinuxSystemIntegration::setAutoStartEnabled(
            m_settings.autoStart, QCoreApplication::applicationFilePath());
    }
    emit settingsChanged(m_settings);
    return true;
}

bool GlobalSettingsService::save(QString* error) const {
    return writeSettings(m_settings, error);
}

void GlobalSettingsService::reload() {
    QFile file(settingsPath());
    if (file.open(QIODevice::ReadOnly)) {
        const auto doc = QJsonDocument::fromJson(file.readAll());
        if (doc.isObject()) {
            const bool migrateResolution =
                doc.object().value(QStringLiteral("textureResolution")).toString() == QStringLiteral("original");
            m_settings = sanitized(fromJson(doc.object()));
            file.close();
            if (migrateResolution) writeSettings(m_settings, nullptr);
        }
    }
    emit settingsChanged(m_settings);
}

QString GlobalSettingsService::normalizedSteamAPIKey() const {
    return m_settings.steamAPIKey.trimmed();
}

bool GlobalSettingsService::hasValidCustomSteamAPIKey() const {
    static const QRegularExpression re(QStringLiteral("^[A-Fa-f0-9]{32}$"));
    return re.match(normalizedSteamAPIKey()).hasMatch();
}

QString GlobalSettingsService::steamAPIBaseUrl() const {
    return m_settings.steamAPIEndpoint == "mirror"
        ? QStringLiteral("https://steams.524228.xyz/")
        : QStringLiteral("https://api.steampowered.com/");
}

} // namespace Mirage
