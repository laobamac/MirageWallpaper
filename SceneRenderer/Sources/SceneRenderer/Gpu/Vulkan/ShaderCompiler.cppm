export module sr.vulkan_shader;
import sr.core;
export import vulkan;
export import sr.shader_compile;
import sr.types;
import rstd.cppstd;

export namespace sr::vulkan
{
using shader::ShaderSpv;
using shader::Uni_ShaderSpv;

struct ShaderReflected {
    struct BlockedUniform {
        int         block_index;
        unsigned    offset;
        std::size_t size { 0 };
        std::size_t num { 1 };
        std::size_t slot_count { 0 };
        std::size_t slot_stride { 0 };
        std::size_t slot_payload { 0 };
    };
    struct Block {
        int         index;
        unsigned    size;
        std::string name;

        // Hashed (not tree) map: UpdateUniform probes this once per uniform per
        // frame with a string_view; iteration order is never relied upon (the
        // two walk sites sort their own output / only check overlaps).
        HashMap<BlockedUniform> member_map;
    };
    std::vector<Block> blocks;

    Map<std::string, VkDescriptorSetLayoutBinding> binding_map;

    struct Input {
        unsigned location;
        VkFormat format;
    };
    Map<std::string, Input> input_location_map;
};

bool GenReflect(std::span<const std::vector<unsigned int>> codes, std::vector<Uni_ShaderSpv>& spvs,
                ShaderReflected& ref);

}
