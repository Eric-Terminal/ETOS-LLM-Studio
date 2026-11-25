// ============================================================================
// OpenAIAdapterOperations.swift
// ============================================================================
// ETOS LLM Studio
//
// 负责 OpenAI 兼容后端的请求构建、响应解析与流式事件处理。
// ============================================================================

import Foundation
import CryptoKit
import os.log

extension OpenAIAdapter {
    func makeResponsesTokenUsage(from rawUsage: Any?, count: (Any?) -> Int? = { $0 as? Int }) -> MessageTokenUsage? {
        guard let usage = rawUsage as? [String: Any] else { return nil }
        let promptTokens = count(usage["input_tokens"])
        let completionTokens = count(usage["output_tokens"])
        let totalTokens = count(usage["total_tokens"])
        let reasoningTokens: Int?
        if let details = usage["output_tokens_details"] as? [String: Any] {
            reasoningTokens = count(details["reasoning_tokens"])
        } else {
            reasoningTokens = nil
        }
        let cacheReadTokens: Int?
        if let details = usage["input_tokens_details"] as? [String: Any] {
            cacheReadTokens = count(details["cached_tokens"])
        } else {
            cacheReadTokens = nil
        }

        if promptTokens == nil
            && completionTokens == nil
            && totalTokens == nil
            && reasoningTokens == nil
            && cacheReadTokens == nil {
            return nil
        }

        return MessageTokenUsage(
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            totalTokens: totalTokens,
            thinkingTokens: reasoningTokens,
            cacheWriteTokens: nil,
            cacheReadTokens: cacheReadTokens
        )
    }

    func makeTokenUsage(from usage: OpenAIResponse.Usage?) -> MessageTokenUsage? {
        guard let usage = usage else { return nil }
        let hit = usage.prompt_tokens_details?.cached_tokens ?? usage.prompt_cache_hit_tokens
        let miss = usage.prompt_cache_miss_tokens
        if usage.prompt_tokens == nil
            && usage.completion_tokens == nil
            && usage.total_tokens == nil
            && hit == nil
            && miss == nil
            && usage.completion_tokens_details?.reasoning_tokens == nil {
            return nil
        }
        let reportedCacheSplit = usage.prompt_cache_hit_tokens != nil || miss != nil
        let promptFromCacheSplit = reportedCacheSplit ? (hit ?? 0) + (miss ?? 0) : nil
        return MessageTokenUsage(
            promptTokens: usage.prompt_tokens ?? promptFromCacheSplit,
            completionTokens: usage.completion_tokens,
            totalTokens: usage.total_tokens,
            thinkingTokens: usage.completion_tokens_details?.reasoning_tokens,
            cacheWriteTokens: nil,
            cacheReadTokens: hit,
            uncachedInputTokens: miss
        )
    }
}
