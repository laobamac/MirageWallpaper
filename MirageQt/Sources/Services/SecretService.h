#pragma once

#include <QByteArray>
#include <QDBusArgument>
#include <QDBusObjectPath>
#include <QString>
#include <QStringList>
#include <QVariantMap>

namespace Mirage {

// SecretService — Linux 系统密钥环（org.freedesktop.secrets Secret Service
class SecretService {
public:
    static const char* kServiceName;

    // 密钥环可用性：会话总线存在 org.freedesktop.secrets 服务且
    // OpenSession 可建立 plain 会话。
    static bool available();

    // 写入/覆盖指定账户的凭据；密钥环不可用或集合锁定失败时返回 false。
    // 参数：account 为 attributes 的 account 值（如 "refresh-token:laobamac"）。
    static bool write(const QString& account, const QByteArray& value);

    // 读取指定账户凭据；不存在或失败返回 false 且不修改 value。
    static bool read(const QString& account, QByteArray& value);

    // 删除指定账户凭据；不存在视为成功，失败返回 false。
    static bool remove(const QString& account);

    // 列出本应用已保存的全部账户（account 值），用于恢复会话时枚举
    // 已登录用户名（对齐 macOS 枚举 keychain 查找 savedUsername）。
    static QStringList accounts();

private:
    static QString defaultCollectionPath();
    static bool openSession(QDBusObjectPath& session);
    static bool findItem(const QString& collection, const QString& account,
                         const QDBusObjectPath& session, QDBusObjectPath& item);
    static QDBusArgument secretArgument(const QDBusObjectPath& session,
                                        const QByteArray& value);
    static QVariantMap attributesFor(const QString& account);
    static QStringList itemAccounts(const QString& collection,
                                    const QDBusObjectPath& session);
};

} // namespace Mirage
