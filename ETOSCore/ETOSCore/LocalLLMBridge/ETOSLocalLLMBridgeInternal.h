// ============================================================================
// ETOSLocalLLMBridgeInternal.h
// ============================================================================
// ETOS LLM Studio
//
// 本地 llama.cpp C shim 的 C++ 内部接口，避免公开头暴露底层类型。
// ============================================================================

#ifndef ETOS_LOCAL_LLM_BRIDGE_INTERNAL_H
#define ETOS_LOCAL_LLM_BRIDGE_INTERNAL_H

#include "ETOSLocalLLMBridge.h"

#include "chat.h"
#include "ggml-backend.h"
#include "llama.h"
#include "../../../Dependencies/llama.cpp/tools/mtmd/mtmd.h"
#include "../../../Dependencies/llama.cpp/tools/mtmd/mtmd-helper.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <TargetConditionals.h>
#include <thread>
#include <vector>

namespace etos_local_llm_bridge {

extern std::once_flag backend_init_once;
constexpr int32_t local_llm_cancelled_status = -2;

class native_log_capture {
public:
    native_log_capture();
    ~native_log_capture();

    native_log_capture(const native_log_capture &) = delete;
    native_log_capture & operator=(const native_log_capture &) = delete;

    void append(ggml_log_level level, const char * text);
    std::string text() const;

private:
    native_log_capture * previous_ = nullptr;
    std::string buffer_;
    bool captures_continuation_ = false;
};

void initialize_backend();
std::string diagnostic_message(std::string summary, const std::string & native_log);

struct llama_model_deleter {
    void operator()(llama_model * model) const {
        if (model) {
            llama_model_free(model);
        }
    }
};

struct llama_context_deleter {
    void operator()(llama_context * context) const {
        if (context) {
            llama_free(context);
        }
    }
};

struct llama_sampler_deleter {
    void operator()(llama_sampler * sampler) const {
        if (sampler) {
            llama_sampler_free(sampler);
        }
    }
};

struct llama_adapter_lora_deleter {
    void operator()(llama_adapter_lora * adapter) const {
        if (adapter) {
            llama_adapter_lora_free(adapter);
        }
    }
};

struct mtmd_context_deleter {
    void operator()(mtmd_context * context) const {
        if (context) {
            mtmd_free(context);
        }
    }
};

struct mtmd_bitmap_deleter {
    void operator()(mtmd_bitmap * bitmap) const {
        if (bitmap) {
            mtmd_bitmap_free(bitmap);
        }
    }
};

struct mtmd_input_chunks_deleter {
    void operator()(mtmd_input_chunks * chunks) const {
        if (chunks) {
            mtmd_input_chunks_free(chunks);
        }
    }
};

using llama_model_handle = std::unique_ptr<llama_model, llama_model_deleter>;
using llama_model_shared_handle = std::shared_ptr<llama_model>;
using llama_context_handle = std::unique_ptr<llama_context, llama_context_deleter>;
using llama_sampler_handle = std::unique_ptr<llama_sampler, llama_sampler_deleter>;
using llama_adapter_lora_handle = std::unique_ptr<llama_adapter_lora, llama_adapter_lora_deleter>;
using mtmd_context_handle = std::unique_ptr<mtmd_context, mtmd_context_deleter>;
using mtmd_bitmap_handle = std::unique_ptr<mtmd_bitmap, mtmd_bitmap_deleter>;
using mtmd_input_chunks_handle = std::unique_ptr<mtmd_input_chunks, mtmd_input_chunks_deleter>;

char * copy_string(const std::string & value);
int32_t fail(const std::string & message, char ** error_message);
int32_t cancelled(char ** error_message);
bool should_cancel(etos_local_llm_cancel_callback cancel_callback, void * user_data);
int32_t thread_count();
inline llama_model_params platform_model_params(int32_t gpu_layers) {
    llama_model_params params = llama_model_default_params();
    params.n_gpu_layers = TARGET_OS_WATCH ? 0 : gpu_layers;
#if TARGET_OS_WATCH
    // 保留可回收的文件映射页；ARM 权重重排会把量化权重复制到匿名内存。
    params.use_mmap = true;
    params.use_extra_bufts = false;
#endif
    return params;
}

llama_model_shared_handle load_model(
    const char * model_path,
    const llama_model_params & model_params,
    bool use_model_cache,
    std::string * diagnostic_log = nullptr,
    llama_model_shared_handle reusable_model = nullptr
);

struct local_generation_params {
    struct media_attachment {
        std::string id;
        const unsigned char * data = nullptr;
        size_t size = 0;
    };

    std::string mmproj_path;
    std::string lora_path;
    float lora_scale = 1.0f;
    std::string kv_cache_key;
    int32_t context_size = 2048;
    int32_t max_output_tokens = 512;
    int32_t gpu_layers = -1;
    int32_t batch_size = 0;
    int32_t ubatch_size = 0;
    bool kv_offload = true;
    int32_t flash_attention = LLAMA_FLASH_ATTN_TYPE_AUTO;
    bool use_model_cache = true;
    bool reuse_kv_cache = false;
    uint32_t seed = LLAMA_DEFAULT_SEED;
    int32_t min_keep = 0;
    int32_t top_k = 0;
    float top_p = 1.0f;
    float min_p = 0.0f;
    float typical_p = 1.0f;
    float temperature = 1.0f;
    float dynatemp_range = 0.0f;
    float dynatemp_exponent = 1.0f;
    float xtc_probability = 0.0f;
    float xtc_threshold = 0.1f;
    float top_n_sigma = -1.0f;
    int32_t repeat_last_n = 64;
    float repeat_penalty = 1.0f;
    float frequency_penalty = 0.0f;
    float presence_penalty = 0.0f;
    float dry_multiplier = 0.0f;
    float dry_base = 1.75f;
    int32_t dry_allowed_length = 2;
    int32_t dry_penalty_last_n = -1;
    std::vector<std::string> dry_sequence_breakers = {"\n", ":", "\"", "*"};
    int32_t mirostat = 0;
    float mirostat_tau = 5.0f;
    float mirostat_eta = 0.1f;
    float adaptive_target = -1.0f;
    float adaptive_decay = 0.9f;
    std::vector<int32_t> sampler_kinds = {
        ETOS_LOCAL_LLM_SAMPLER_TEMPERATURE,
    };
    std::string grammar;
    bool grammar_lazy = false;
    bool grammar_needs_prefill = false;
    std::vector<common_grammar_trigger> grammar_triggers;
    std::string generation_prompt;
    std::vector<std::string> additional_stops;
    bool ignore_eos = false;
    int32_t image_min_tokens = -1;
    int32_t image_max_tokens = -1;
    std::map<std::string, std::string> chat_template_kwargs;
    std::vector<media_attachment> media_attachments;
};

struct local_chat_parser_state {
    common_chat_parser_params parser_params;
    std::string generated_text;
    common_chat_msg message;
    std::vector<std::string> tool_call_ids;
    int32_t next_tool_call_index = 1;
    bool enabled = false;
};

struct local_chat_template_result {
    std::string prompt;
    std::string grammar;
    bool grammar_lazy = false;
    std::vector<common_grammar_trigger> grammar_triggers;
    std::string generation_prompt;
    std::vector<std::string> additional_stops;
    common_chat_parser_params parser_params;
    bool parser_enabled = false;
    std::vector<std::string> media_ids;
};

local_generation_params generation_params_from_config(const etos_local_llm_generation_config & config);
std::vector<llama_token> tokenize(const llama_vocab * vocab, const std::string & text, bool add_special = true);
std::vector<llama_token> tokenize_prompt(const llama_vocab * vocab, const std::string & prompt);
std::string token_to_piece(const llama_vocab * vocab, llama_token token);
llama_sampler_handle create_sampler(
    const llama_model * model,
    const llama_vocab * vocab,
    const local_generation_params & params
);
size_t longest_stop_length(const std::vector<std::string> & stops);
size_t first_stop_position(const std::string & text, const std::vector<std::string> & stops);
bool flush_pending_text(
    std::string & pending_text,
    size_t retained_suffix_length,
    bool final_flush,
    std::string * output_text,
    etos_local_llm_token_callback token_callback,
    etos_local_llm_chat_snapshot_callback snapshot_callback,
    local_chat_parser_state * parser_state,
    void * user_data
);
std::string fallback_chat_message_json(const std::string & content);
bool update_chat_parser_state(
    local_chat_parser_state & state,
    bool is_partial,
    std::string * snapshot_json
);
local_chat_template_result apply_chat_template(
    const llama_model * model,
    const char * messages_json,
    const char * tools_json,
    const std::map<std::string, std::string> & chat_template_kwargs,
    char ** error_message
);
local_chat_template_result apply_chat_template_fitting_context(
    const llama_model * model,
    const llama_vocab * vocab,
    const char * messages_json,
    const char * tools_json,
    const std::map<std::string, std::string> & chat_template_kwargs,
    int32_t context_size,
    char ** error_message
);

int32_t parse_chat_response(
    const char * model_path,
    const char * messages_json,
    const char * tools_json,
    const char * generated_text,
    bool is_partial,
    std::string * output_json,
    char ** error_message
);

int32_t generate(
    const char * model_path,
    const char * prompt,
    const char * messages_json,
    const char * tools_json,
    const etos_local_llm_generation_config * config,
    std::string * output_text,
    std::string * output_message_json,
    etos_local_llm_token_callback token_callback,
    etos_local_llm_chat_snapshot_callback snapshot_callback,
    etos_local_llm_cancel_callback cancel_callback,
    void * user_data,
    char ** error_message
);

int32_t embed(
    const char * model_path,
    const char * const * texts,
    int32_t input_count,
    const etos_local_llm_embedding_config * config,
    std::vector<float> * output_embeddings,
    int32_t * embedding_dimension,
    char ** error_message
);
void clear_model_cache(const char * keep_path = nullptr);
void clear_kv_cache(const char * expected_cache_key);

} // namespace etos_local_llm_bridge

#endif
