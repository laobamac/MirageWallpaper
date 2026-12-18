module;

#include <rstd/macro.hpp>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <compression.h>
#endif

module sr.pkg_fs;
import sr.core;
import rstd;
import rstd.log;
import rstd.cppstd;

import sr.fs;

using namespace sr;
using namespace sr::fs;

namespace
{
std::optional<std::string> ReadSizedString(IBinaryStream& f, usize max_len) {
    idx ilen = f.ReadInt32();
    if (ilen < 0) return std::nullopt;

    usize len = (usize)ilen;
    if (len > max_len) return std::nullopt;
    std::string result;
    result.resize(len);
    if (f.Read(result.data(), len) != len) return std::nullopt;
    return result;
}

bool IsPkgVersionStamp(std::string_view stamp) {
    constexpr std::string_view kPrefix = "PKGV";
    return stamp.size() > kPrefix.size() && stamp.substr(0, kPrefix.size()) == kPrefix;
}

// WE pkgs were authored on Windows where NTFS is case-insensitive; some
// shaders reference `effects/foo` while the pkg stores `Effects/foo`. Lower
// every path going through the map so lookups match regardless of case.
std::string LowerPath(std::string_view p) {
    std::string s(p);
    for (auto& c : s) {
        if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
    }
    return s;
}

// Builds the rooted component path used as the pkg map key. `..` is resolved
// by popping the previous component instead of being preserved, so `a/../b`
// and `b` name the same entry and a leading `..` cannot walk out of the
// package (pop() is a no-op once we are back at "/"). Resolving rather than
// dropping keeps producer and consumer consistent: both the keys stored from
// the pkg header and the keys built from lookup paths go through here.
std::string RootedComponentPath(RstdPath path) {
    auto out        = rstd::path::PathBuf::from("/");
    auto components = path.components();
    while (true) {
        auto component = components.next();
        if (component.is_none()) break;
        if ((*component).is_root_dir() || (*component).is_cur_dir()) continue;
        if ((*component).is_parent_dir()) {
            (void)out.pop();
            continue;
        }
        out.push(RstdPath((*component).as_os_str()));
    }
    return ToStdString(out.as_path());
}

std::string PkgLookupKey(RstdPath path) { return LowerPath(RootedComponentPath(path)); }
} // namespace

std::unique_ptr<WPPkgFs> WPPkgFs::CreatePkgFs(std::string_view pkgpath,
                                              bool load_from_memory) {
    std::shared_ptr<std::vector<uint8_t>> memory_data;
    std::shared_ptr<IBinaryStream> ppkg;
    if (load_from_memory) {
        auto disk = fs::CreateCBinaryStream(pkgpath);
        if (! disk || disk->Size() < 0) return nullptr;
        memory_data = std::make_shared<std::vector<uint8_t>>((usize)disk->Size());
        if (disk->Read(memory_data->data(), memory_data->size()) != memory_data->size()) {
            return nullptr;
        }
        ppkg = std::make_shared<SharedMemBinaryStream>(memory_data);
        rstd_info("loaded pkg into memory: {} ({} bytes)", pkgpath, memory_data->size());
    } else {
        ppkg = fs::CreateCBinaryStream(pkgpath);
        if (! ppkg) return nullptr;
    }

    auto& pkg       = *ppkg;
    auto  maybe_ver = ReadSizedString(pkg, 64);
    if (! maybe_ver || ! IsPkgVersionStamp(*maybe_ver)) return nullptr;
    std::string ver = std::move(*maybe_ver);
    rstd_info("pkg version: {}", ver);

    const isize signed_size = pkg.Size();
    if (signed_size < 0) return nullptr;
    const u64 file_size = static_cast<u64>(signed_size);

    std::vector<PkgFile> pkgfiles;
    i32                  entryCount = pkg.ReadInt32();
    if (entryCount < 0) return nullptr;
    // On disk every entry costs at least a 4 byte path length, one path byte
    // and the 4 byte offset/length pair, so a pkg of this size cannot possibly
    // describe more than file_size/13 entries. Without this bound a ~20 byte
    // pkg claiming 0x7FFFFFFF entries makes us push_back two billion structs
    // before any read fails (ReadInt32 returns 0 at EOF and ReadSizedString
    // happily yields an empty string).
    constexpr u64 kMinEntrySize = 4 + 1 + 4 + 4;
    if (static_cast<u64>(entryCount) > file_size / kMinEntrySize) {
        rstd_error("pkg declares {} entries, too many for a {} byte pkg", entryCount, file_size);
        return nullptr;
    }
    // The count is bounded by the file size now, but a big pkg could still
    // name millions of entries, so reserve a fixed amount rather than the
    // declared one; the vector grows on its own if the entries are real.
    constexpr usize kInitialEntryReserve = 1024;
    pkgfiles.reserve(std::min<usize>(static_cast<usize>(entryCount), kInitialEntryReserve));
    for (i32 i = 0; i < entryCount; i++) {
        auto maybe_path = ReadSizedString(pkg, 4096);
        if (! maybe_path) return nullptr;
        std::string path   = RootedComponentPath(ToPath(*maybe_path));
        idx         offset = pkg.ReadInt32();
        idx         length = pkg.ReadInt32();
        if (offset < 0 || length < 0) return nullptr;
        pkgfiles.push_back({ path, offset, length });
    }
    auto pkgfs           = std::unique_ptr<WPPkgFs>(new WPPkgFs());
    pkgfs->m_pkgPath     = pkgpath;
    pkgfs->m_pkgData     = std::move(memory_data);
    pkgfs->m_pkg_version = std::move(ver);
    idx headerSize       = pkg.Tell();
    if (headerSize < 0) return nullptr;
    for (auto& el : pkgfiles) {
        // Entry offsets are relative to the end of the header. Check the
        // absolute [begin, end) range against the real file size; offset and
        // length are non-negative i32 and headerSize <= file_size, so the u64
        // sum cannot overflow.
        const u64 begin = static_cast<u64>(headerSize) + static_cast<u64>(el.offset);
        const u64 end   = begin + static_cast<u64>(el.length);
        if (end > file_size) {
            rstd_error("pkg entry \"{}\" range [{}, {}) outside the {} byte pkg",
                       el.path,
                       begin,
                       end,
                       file_size);
            return nullptr;
        }
        el.offset += headerSize;
        pkgfs->m_files.insert({ LowerPath(el.path), el });
    }
    return pkgfs;
}

bool WPPkgFs::Contains(RstdPath path) const { return m_files.count(PkgLookupKey(path)) > 0; }

std::optional<std::string> WPPkgFs::FindUniqueByBasename(std::string_view basename) const {
    std::optional<std::string> result;
    for (const auto& [_, file] : m_files) {
        const auto separator = file.path.find_last_of("/\\");
        const auto candidate = std::string_view(file.path).substr(
            separator == std::string::npos ? 0 : separator + 1);
        if (candidate != basename) continue;
        if (result) return std::nullopt;
        result = file.path;
    }
    return result;
}

std::shared_ptr<IBinaryStream> WPPkgFs::Open(RstdPath path) {
    auto it = m_files.find(PkgLookupKey(path));
    if (it != m_files.end()) {
        if (m_pkgData) {
            return std::make_shared<SharedMemBinaryStream>(
                m_pkgData, it->second.offset, it->second.length);
        }
        auto pkg = fs::CreateCBinaryStream(m_pkgPath);
        if (! pkg) return nullptr;
        return std::make_shared<LimitedBinaryStream>(pkg, it->second.offset, it->second.length);
    }
    return nullptr;
}

std::shared_ptr<IBinaryStreamW> WPPkgFs::OpenW(RstdPath) { return nullptr; }

namespace
{
template<typename T>
bool ReadLe(const uint8_t* base, usize total, usize& cursor, T& out) {
    if (cursor > total || total - cursor < sizeof(T)) return false;
    std::memcpy(&out, base + cursor, sizeof(T));
    cursor += sizeof(T);
    return true;
}
} // namespace

MpakFs::~MpakFs() {
    if (m_mapped != nullptr && m_mapped_size > 0) {
        ::munmap(const_cast<uint8_t*>(m_mapped), m_mapped_size);
    }
}

std::unique_ptr<MpakFs> MpakFs::Create(std::string_view mpak_path) {
    const std::string path_str(mpak_path);
    const int fd = ::open(path_str.c_str(), O_RDONLY);
    if (fd < 0) return nullptr;
    struct stat st {};
    if (::fstat(fd, &st) != 0 || ! S_ISREG(st.st_mode) || st.st_size < 16) {
        ::close(fd);
        return nullptr;
    }
    const usize total = static_cast<usize>(st.st_size);
    void*       addr  = ::mmap(nullptr, total, PROT_READ, MAP_PRIVATE, fd, 0);
    ::close(fd);
    if (addr == MAP_FAILED) return nullptr;

    auto fs           = std::unique_ptr<MpakFs>(new MpakFs());
    fs->m_mapped      = static_cast<const uint8_t*>(addr);
    fs->m_mapped_size = total;

    if (std::memcmp(fs->m_mapped, "MPAK0001", 8) != 0) return nullptr;
    usize    cursor      = 8;
    uint32_t entry_count = 0;
    uint32_t reserved    = 0;
    if (! ReadLe(fs->m_mapped, total, cursor, entry_count) ||
        ! ReadLe(fs->m_mapped, total, cursor, reserved) || reserved != 0) {
        return nullptr;
    }
    constexpr usize kMinEntryBytes = 4 + 1 + 8 + 4 + 4 + 4;
    if (static_cast<u64>(entry_count) > static_cast<u64>(total) / kMinEntryBytes) return nullptr;
    fs->m_entries.reserve(entry_count);

    for (uint32_t i = 0; i < entry_count; ++i) {
        uint32_t path_len = 0;
        if (! ReadLe(fs->m_mapped, total, cursor, path_len) || path_len == 0 || path_len > 4096 ||
            cursor > total || total - cursor < path_len) {
            return nullptr;
        }
        std::string raw_path(reinterpret_cast<const char*>(fs->m_mapped + cursor), path_len);
        cursor += path_len;
        Entry entry;
        entry.path = RootedComponentPath(ToPath(raw_path));
        if (! ReadLe(fs->m_mapped, total, cursor, entry.offset) ||
            ! ReadLe(fs->m_mapped, total, cursor, entry.stored_size) ||
            ! ReadLe(fs->m_mapped, total, cursor, entry.raw_size) ||
            ! ReadLe(fs->m_mapped, total, cursor, entry.flags)) {
            return nullptr;
        }
        if (entry.flags > 1 || entry.offset > total || total - entry.offset < entry.stored_size) {
            return nullptr;
        }
        if (entry.flags == 0 && entry.stored_size != entry.raw_size) return nullptr;
        fs->m_entries.emplace(LowerPath(entry.path), std::move(entry));
    }
    return fs;
}

bool MpakFs::Contains(RstdPath path) const { return m_entries.count(PkgLookupKey(path)) > 0; }

std::optional<std::string> MpakFs::FindUniqueByBasename(std::string_view basename) const {
    std::optional<std::string> result;
    for (const auto& [_, entry] : m_entries) {
        const auto separator = entry.path.find_last_of("/\\");
        const auto candidate = std::string_view(entry.path).substr(
            separator == std::string::npos ? 0 : separator + 1);
        if (candidate != basename) continue;
        if (result) return std::nullopt;
        result = entry.path;
    }
    return result;
}

std::shared_ptr<IBinaryStream> MpakFs::Open(RstdPath path) {
    auto it = m_entries.find(PkgLookupKey(path));
    if (it == m_entries.end()) return nullptr;
    const auto& entry = it->second;
    if (entry.raw_size == 0) {
        return std::make_shared<MemBinaryStream>(std::vector<uint8_t> {});
    }
    const uint8_t* src = m_mapped + entry.offset;
    if (entry.flags == 0) {
        std::vector<uint8_t> out(src, src + entry.raw_size);
        return std::make_shared<MemBinaryStream>(std::move(out));
    }
#ifdef __APPLE__
    std::vector<uint8_t> out(entry.raw_size);
    const usize          decoded = compression_decode_buffer(
        out.data(), out.size(), src, entry.stored_size, nullptr, COMPRESSION_LZFSE);
    if (decoded != entry.raw_size) return nullptr;
    return std::make_shared<MemBinaryStream>(std::move(out));
#else
    return nullptr;
#endif
}

std::shared_ptr<IBinaryStreamW> MpakFs::OpenW(RstdPath) { return nullptr; }
