#pragma once

#include <algorithm>
#include <cstdint>

namespace etos_local_llm_bridge {

struct generation_batch_sizes {
    uint32_t batch;
    uint32_t ubatch;
};

inline generation_batch_sizes resolve_generation_batch_sizes(
    uint32_t context, uint32_t requested_batch, uint32_t requested_ubatch,
    uint32_t backend_ubatch, bool watch
) {
    // 单独指定微批次时，自动逻辑批次至少要装得下它；两者仍受上下文约束。
    const uint32_t automatic_batch = watch ? std::max(64u, requested_ubatch) : 128u;
    const uint32_t batch = std::min(context, requested_batch ? requested_batch : automatic_batch);
    const uint32_t automatic_ubatch = watch ? 64u : backend_ubatch;
    return {batch, std::min(batch, requested_ubatch ? requested_ubatch : automatic_ubatch)};
}

}
