#pragma once

// VVK_CHECK macros. Stay as classic preprocessor macros — module purview

#include <rstd/macro.hpp>

#define VVK_CHECK(f)         VVK_CHECK_ACT(, f)
#define VVK_CHECK_BOOL_RE(f) VVK_CHECK_ACT(return false, f)
#define VVK_CHECK_VOID_RE(f) VVK_CHECK_ACT(return, f)
#define VVK_CHECK_RE(f)      VVK_CHECK_ACT(return _res, f)
// A failing VkResult must never take the process down in a shipped build: a
#define VVK_CHECK_ACT(act, f)                                      \
    {                                                              \
        VkResult _res = (f);                                       \
        if (_res != VK_SUCCESS && _res != VK_SUBOPTIMAL_KHR) {     \
            rstd_error("VkResult is \"{}\" ({})",                  \
                       vvk::ToString(_res),                        \
                       static_cast<int>(_res));                     \
            debug_assert(_res == VK_SUCCESS);                      \
            {                                                      \
                act;                                               \
            };                                                     \
        }                                                          \
    }
