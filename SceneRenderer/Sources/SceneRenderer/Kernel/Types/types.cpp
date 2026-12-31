module;

#include <cstdio>

module sr.types;
import rstd.cppstd;

namespace sr
{

std::string ToString(const ImageType& type) {
#define IMG(x) \
    case ImageType::x: return #x;
    switch (type) {
        IMG(UNKNOWN);
        IMG(BMP);
        IMG(ICO);
        IMG(JPEG);
        IMG(JNG);
        IMG(PNG);
        IMG(VIDEO);
    default: std::fprintf(stderr, "[ERROR] Not valid image type: %d\n", (int)type); return "";
    }
#undef IMG
}

std::string ToString(const TextureFormat& format) {
#define FMT(x) \
    case TextureFormat::x: return #x;
    switch (format) {
        FMT(RGBA8);
        FMT(BC1);
        FMT(BC2);
        FMT(BC3);
        FMT(BC7);
        FMT(RGB8);
        FMT(RG8);
        FMT(R8);
        FMT(RGBA16F);
        FMT(D32F);
    default: std::fprintf(stderr, "[ERROR] Not valid tex format: %d\n", (int)format); return "";
    }
#undef FMT
}

} // namespace sr
