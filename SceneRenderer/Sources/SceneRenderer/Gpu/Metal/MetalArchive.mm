//
//  MetalArchive.mm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "MetalResources.hpp"
#include <CommonCrypto/CommonDigest.h>
#include <algorithm>
#include <filesystem>

namespace mirage::metal {
namespace {

namespace fs = std::filesystem;
constexpr size_t MaxArchiveSize = 32 << 20;
constexpr size_t MaxCacheSize = 128 << 20;

std::string ArchiveName(id<MTLDevice> device, const std::map<PipelineKey, State>& pipelines) {
    std::string data = "msl31-v2-";
    data += NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String;
    data += std::to_string(device.registryID);
    auto append = [&](uint32_t v) {
        data.append(reinterpret_cast<const char*>(&v), sizeof(v));
    };
    for (const auto& [key, _] : pipelines) {
        data.append(key.program).push_back('\0');
        append(key.samples);
        append(unsigned(key.blend));
        append(unsigned(key.topology));
        append(key.hdr | key.depth << 1 | key.write_alpha << 2 | key.source_alpha_one << 3);
        append(static_cast<uint32_t>(key.streams.size()));
        for (const auto& v : key.streams) {
            append(v.stride);
            append(v.instanced | v.constant << 1);
        }
        append(static_cast<uint32_t>(key.attributes.size()));
        for (const auto& a : key.attributes) {
            append(a.location);
            append(a.stream);
            append(a.offset);
            append(a.count);
            append(unsigned(a.component));
        }
    }
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.data(), static_cast<CC_LONG>(data.size()), digest);
    constexpr char hex[] = "0123456789abcdef";
    std::string name;
    for (auto c : digest) {
        name.push_back(hex[c >> 4]);
        name.push_back(hex[c & 15]);
    }
    return name + ".metallib";
}

void Prune(const fs::path& directory) {
    struct Entry { fs::file_time_type time; uintmax_t size; fs::path path; };
    std::error_code ec;
    std::vector<Entry> entries;
    uintmax_t total = 0;
    fs::directory_iterator it(directory, ec);
    for (; !ec && it != fs::directory_iterator(); it.increment(ec)) {
        auto& path = it->path();
        if (path.extension() != ".metallib" || path.stem().native().size() != 64 ||
            !fs::is_regular_file(it->symlink_status(ec))) continue;
        auto size = it->file_size(ec);
        if (ec) continue;
        auto time = it->last_write_time(ec);
        if (!ec) {
            entries.push_back({ time, size, path });
            total += size;
        }
    }
    std::sort(entries.begin(), entries.end(), [](const Entry& a, const Entry& b) { return a.time > b.time; });
    while (total > MaxCacheSize && !entries.empty()) {
        fs::remove(entries.back().path, ec);
        total -= entries.back().size;
        entries.pop_back();
    }
}

}

PipelineArchive::~PipelineArchive() {
    dispatch_group_wait(writes, DISPATCH_TIME_FOREVER);
}

id<MTLBinaryArchive> PipelineArchive::open(id<MTLDevice> device, const std::map<PipelineKey, State>& batch) {
    if (root.empty() || batch.size() < 4 || batch.size() > 256) return nil;
    @autoreleasepool {
        const auto directory = fs::path(std::exchange(root, {})) / "MetalArchives";
        std::error_code ec;
        fs::create_directories(directory, ec);
        if (ec || !fs::is_directory(fs::symlink_status(directory, ec))) return nil;
        const auto path = directory / ArchiveName(device, batch);
        url = [NSURL fileURLWithFileSystemRepresentation:path.c_str() isDirectory:NO relativeToURL:nil];
        if (!fs::is_regular_file(fs::symlink_status(path, ec))) return nil;
        const auto size = fs::file_size(path, ec);
        if (ec || !size || size > MaxArchiveSize) return nil;
        auto desc = [MTLBinaryArchiveDescriptor new];
        desc.url = url;
        auto archive = [device newBinaryArchiveWithDescriptor:desc error:nullptr];
        if (archive) url = nil;
        return archive;
    }
}

void PipelineArchive::stage(const std::map<PipelineKey, State>& batch) {
    if (!url || descriptors) return;
    @autoreleasepool {
        auto list = [NSMutableArray<MTLRenderPipelineDescriptor*> new];
        for (const auto& [_, state] : batch) {
            if (state->descriptor) [list addObject:state->descriptor];
            state->descriptor = nil;
        }
        descriptors = list;
    }
}

void PipelineArchive::publish(id<MTLDevice> device) {
    NSURL* target = url;
    NSArray<MTLRenderPipelineDescriptor*>* list = descriptors;
    descriptors = nil;
    url = nil;
    if (!target || !list.count) return;
    dispatch_group_async(writes, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            auto archive = [device newBinaryArchiveWithDescriptor:[MTLBinaryArchiveDescriptor new] error:nullptr];
            if (!archive) return;
            for (MTLRenderPipelineDescriptor* entry in list)
                if (![archive addRenderPipelineFunctionsWithDescriptor:entry error:nullptr]) return;
            NSURL* dir = target.URLByDeletingLastPathComponent;
            NSURL* temp = [dir URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
            std::error_code ec;
            if ([archive serializeToURL:temp error:nullptr]) {
                auto size = fs::file_size(temp.fileSystemRepresentation, ec);
                if (!ec && size && size <= MaxArchiveSize) {
                    fs::rename(temp.fileSystemRepresentation, target.fileSystemRepresentation, ec);
                    if (!ec) {
                        Prune(dir.fileSystemRepresentation);
                        return;
                    }
                }
            }
            fs::remove(temp.fileSystemRepresentation, ec);
        }
    });
}

}
