// DisplayBrokerService — hosts the mirage-display broker socket so desktop

#pragma once

#include <QObject>
#include <QString>
#include "Services/DisplayOutputModel.h"
#include <mirage_display_broker.h>

#include <atomic>
#include <cstdint>
#include <thread>

namespace Mirage {

class DisplayBrokerService final : public QObject {
    Q_OBJECT

public:
    explicit DisplayBrokerService(QObject* parent = nullptr);
    ~DisplayBrokerService() override;

    bool start(QString* error = nullptr);
    void stop();

    [[nodiscard]] static QString defaultSocketPath();

signals:
    // Desktop window facts reported by a display adapter (stable output id +
    // WINDOW_STATE flags + coverage percent in 0..100). Emitted from the
    // broker dispatch thread; receivers on the main thread get a queued delivery.
    void windowStateChanged(const QString& stableId, quint32 flags,
                            quint32 coveragePercent);
    void outputAdded(const Mirage::DisplayOutputSnapshot& output);
    void outputUpdated(const Mirage::DisplayOutputSnapshot& output);
    void outputRemoved(const QString& stableId);

private:
    static void onWindowState(void* userData, const char* stableId, uint32_t flags,
                              uint32_t coveragePercent);
    static void onOutputAdded(void* userData, const md_output_info_t* output);
    static void onOutputUpdated(void* userData, const md_output_info_t* output);
    static void onOutputRemoved(void* userData, const char* stableId);

    md_broker_t* m_broker = nullptr;
    QString m_socketPath;
    std::atomic_bool m_running { false };
    std::thread m_thread;
};

} // namespace Mirage
