module;
#include <rstd/macro.hpp>
#include <spirv_reflect.h>

module sr.vulkan_shader;
import sr.core;
import sr.types;
import rstd.log;
import rstd.cppstd;

using namespace sr;
using namespace sr::vulkan;

namespace
{
inline VkFormat ToVkType(SpvReflectFormat type) { return static_cast<VkFormat>(type); }

inline VkShaderStageFlagBits ToVkType(SpvReflectShaderStageFlagBits s) {
    switch (s) {
    case SPV_REFLECT_SHADER_STAGE_VERTEX_BIT: return VK_SHADER_STAGE_VERTEX_BIT;
    case SPV_REFLECT_SHADER_STAGE_FRAGMENT_BIT: return VK_SHADER_STAGE_FRAGMENT_BIT;
    case SPV_REFLECT_SHADER_STAGE_GEOMETRY_BIT: return VK_SHADER_STAGE_GEOMETRY_BIT;
    default: rstd_assert(false); return VK_SHADER_STAGE_VERTEX_BIT;
    }
}

inline sr::ShaderType FromSpvStage(SpvReflectShaderStageFlagBits s) {
    switch (s) {
    case SPV_REFLECT_SHADER_STAGE_VERTEX_BIT: return ShaderType::VERTEX;
    case SPV_REFLECT_SHADER_STAGE_FRAGMENT_BIT: return ShaderType::FRAGMENT;
    case SPV_REFLECT_SHADER_STAGE_GEOMETRY_BIT: return ShaderType::GEOMETRY;
    default: rstd_assert(false); return ShaderType::VERTEX;
    }
}

template<typename VEC, typename FUNC>
bool EnumAllRef(VEC& vec, FUNC&& func) {
    unsigned count { 0 };
    auto     result = func(&count, nullptr);
    rstd_assert(result == SPV_REFLECT_RESULT_SUCCESS);
    vec.resize(count);
    result = func(&count, vec.data());
    rstd_assert(result == SPV_REFLECT_RESULT_SUCCESS);
    return result == SPV_REFLECT_RESULT_SUCCESS;
}

void FillUniformSlotShape(const SpvReflectBlockVariable&   unif,
                          ShaderReflected::BlockedUniform& out) {
    const auto* ty = unif.type_description;
    if (ty == nullptr || unif.size == 0) return;

    const std::size_t scalar_bytes =
        unif.numeric.scalar.width != 0 ? unif.numeric.scalar.width / 8u : 4u;
    if (scalar_bytes == 0) return;

    std::size_t elem_count  = 1;
    std::size_t elem_stride = unif.size;
    if (unif.array.dims_count > 0 && unif.array.stride != 0) {
        for (u32 i = 0; i < unif.array.dims_count; ++i) {
            elem_count *= unif.array.dims[i];
        }
        elem_stride = unif.array.stride;
    }
    if (elem_count == 0 || elem_stride == 0) return;

    if ((ty->type_flags & SPV_REFLECT_TYPE_FLAG_MATRIX) != 0 && unif.numeric.matrix.stride != 0) {
        const std::size_t matrix_stride = unif.numeric.matrix.stride;
        const std::size_t majors        = elem_stride / matrix_stride;
        const std::size_t scalars       = (std::size_t)unif.numeric.matrix.column_count *
                                    (std::size_t)unif.numeric.matrix.row_count;
        if (majors == 0 || scalars == 0 || scalars % majors != 0) return;
        out.slot_count   = elem_count * majors;
        out.slot_stride  = matrix_stride;
        out.slot_payload = (scalars / majors) * scalar_bytes;
        return;
    }

    if ((ty->type_flags & SPV_REFLECT_TYPE_FLAG_STRUCT) != 0) return;

    const std::size_t components = (ty->type_flags & SPV_REFLECT_TYPE_FLAG_VECTOR) != 0
                                       ? std::max(1u, unif.numeric.vector.component_count)
                                       : 1u;
    out.slot_count               = elem_count;
    out.slot_stride              = elem_stride;
    out.slot_payload             = components * scalar_bytes;
}

} // namespace

bool sr::vulkan::GenReflect(std::span<const std::vector<unsigned>> codes,
                             std::vector<Uni_ShaderSpv>& spvs, ShaderReflected& ref) {
    spvs.clear();
    ref = {};
    for (const auto& code : codes) {
        spv_reflect::ShaderModule spv_ref(code, SPV_REFLECT_MODULE_FLAG_NO_COPY);
        if (spv_ref.GetResult() != SPV_REFLECT_RESULT_SUCCESS) return false;
        VkShaderStageFlagBits     stage = ::ToVkType(spv_ref.GetShaderStage());
        {
            Uni_ShaderSpv spv = std::make_unique<ShaderSpv>();
            spv->stage        = ::FromSpvStage(spv_ref.GetShaderStage());
            spv->spirv        = code;
            if (const char* ep = spv_ref.GetEntryPointName(); ep && ep[0] != '\0') {
                spv->entry_point = ep;
            }
            spvs.emplace_back(std::move(spv));
        }
        std::vector<SpvReflectInterfaceVariable*> inputs;
        std::vector<SpvReflectDescriptorBinding*> bindings;

        bool ok = EnumAllRef(bindings, [&](auto&&... args) {
            return spv_ref.EnumerateDescriptorBindings(args...);
        });
        if (! ok) return false;

        VkDescriptorSetLayoutBinding vkbinding {};
        vkbinding.stageFlags = stage;

        for (auto pb : bindings) {
            auto& b = *pb;
            if (! b.accessed) continue;

            const char* bind_name = b.name && *b.name ? b.name :
                b.type_description ? b.type_description->type_name : nullptr;
            if (!bind_name) return false;

            if (exists(ref.binding_map, bind_name)) {
                auto& bind = ref.binding_map[bind_name];
                bind.stageFlags |= stage;
                continue;
            }
            if (b.descriptor_type == SPV_REFLECT_DESCRIPTOR_TYPE_UNIFORM_BUFFER) {
                auto&       block      = b.block;
                std::string block_name = (block.name != nullptr && block.name[0] != '\0')
                                             ? std::string(block.name)
                                             : std::string(bind_name);
                ref.blocks.push_back(ShaderReflected::Block {
                    .size = block.size, .name = block_name, .member_map = {} });
                // Must be back(): front() dumped every block's members into
                // the first block's map, so with more than one uniform block
                // uniforms were written at another block's offsets.
                auto& ref_block = ref.blocks.back();

                vkbinding.binding         = b.binding;
                vkbinding.descriptorCount = 1;
                vkbinding.descriptorType  = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;

                for (u32 i = 0; i < block.member_count; i++) {
                    auto&                           unif = block.members[i];
                    ShaderReflected::BlockedUniform bunif {};
                    bunif.size                      = unif.size;
                    bunif.offset                    = unif.offset;
                    FillUniformSlotShape(unif, bunif);
                    ref_block.member_map[unif.name] = bunif;
                }
            } else if (b.descriptor_type == SPV_REFLECT_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER ||
                       b.descriptor_type == SPV_REFLECT_DESCRIPTOR_TYPE_SAMPLED_IMAGE) {
                // Our HLSL synth emits `Texture2D + SamplerState` at the same
                // binding with `[[vk::combinedImageSampler]]`. glslang doesn't
                // expand that attribute into an OpTypeSampledImage; SPIRV-Reflect
                // sees SAMPLED_IMAGE (the Texture2D half) accessed and the
                // SamplerState as unaccessed. Bind it as a VK combined image
                // sampler — per Vulkan 1.0 §14.5.2 a COMBINED_IMAGE_SAMPLER
                // descriptor is legal to access via either OpTypeSampledImage
                // or separate OpTypeImage/OpTypeSampler.
                vkbinding.binding         = b.binding;
                vkbinding.descriptorCount = 1;
                vkbinding.descriptorType  = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
            } else if (b.descriptor_type == SPV_REFLECT_DESCRIPTOR_TYPE_SAMPLER) {
                // The paired SamplerState half of the combined image sampler
                // pair — already covered by the SAMPLED_IMAGE entry at the
                // same binding.
                continue;
            } else {
                rstd_error("unknown DescriptorBinding {}", (int)b.descriptor_type);
                return false;
            }

            ref.binding_map[bind_name] = vkbinding;
        }

        if (stage == VK_SHADER_STAGE_VERTEX_BIT) {
            EnumAllRef(inputs, [&](auto&&... args) {
                return spv_ref.EnumerateInputVariables(args...);
            });

            for (auto pinput : inputs) {
                auto& input = *pinput;
                if (input.decoration_flags & SPV_REFLECT_DECORATION_BUILT_IN) continue;
                if (!input.name) return false;

                if (input.location == std::numeric_limits<decltype(input.location)>::max()) {
                    rstd_error("shader input {} no location", input.name);
                    return false;
                }
                ShaderReflected::Input rinput;
                rinput.location = input.location;
                rinput.format   = ::ToVkType(input.format);

                // Strip HLSL struct-prefixed names. glslang HLSL emits VS
                // inputs as `<entry_param_name>.<field>` (e.g. our wrapper's
                // `_ww_in.a_Position`). DXC used `in.var.<SEMANTIC>`. C++
                // vertex-buffer layout matches by bare attribute name
                // (`a_Position`), so strip everything up to the final `.`.
                std::string_view name = input.name;
                if (auto dot = name.rfind('.'); dot != std::string_view::npos) {
                    name.remove_prefix(dot + 1);
                }
                ref.input_location_map[std::string(name)] = rinput;
            }
        }
    }
    return true;
}
