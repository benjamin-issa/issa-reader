package com.benjaminissa.issareader.ask.android

import com.google.mlkit.genai.common.GenAiException

/**
 * An ML Kit error code as the log writes it: by name, because a number has to
 * be looked up in the version of ML Kit the build was made with. A code a later
 * ML Kit adds keeps its number, and an exception that carries none says so.
 */
internal fun genAiErrorName(code: Int?): String = when (code) {
    null -> "none"
    GenAiException.ErrorCode.UNKNOWN -> "UNKNOWN"
    GenAiException.ErrorCode.REQUEST_PROCESSING_ERROR -> "REQUEST_PROCESSING_ERROR"
    GenAiException.ErrorCode.CANCELLED -> "CANCELLED"
    GenAiException.ErrorCode.NOT_AVAILABLE -> "NOT_AVAILABLE"
    GenAiException.ErrorCode.BUSY -> "BUSY"
    GenAiException.ErrorCode.RESPONSE_PROCESSING_ERROR -> "RESPONSE_PROCESSING_ERROR"
    GenAiException.ErrorCode.REQUEST_TOO_LARGE -> "REQUEST_TOO_LARGE"
    GenAiException.ErrorCode.REQUEST_TOO_SMALL -> "REQUEST_TOO_SMALL"
    GenAiException.ErrorCode.RESPONSE_GENERATION_ERROR -> "RESPONSE_GENERATION_ERROR"
    GenAiException.ErrorCode.NOT_SUPPORTED -> "NOT_SUPPORTED"
    GenAiException.ErrorCode.PER_APP_BATTERY_USE_QUOTA_EXCEEDED -> "PER_APP_BATTERY_USE_QUOTA_EXCEEDED"
    GenAiException.ErrorCode.BACKGROUND_USE_BLOCKED -> "BACKGROUND_USE_BLOCKED"
    GenAiException.ErrorCode.NOT_ENOUGH_DISK_SPACE -> "NOT_ENOUGH_DISK_SPACE"
    GenAiException.ErrorCode.NEEDS_SYSTEM_UPDATE -> "NEEDS_SYSTEM_UPDATE"
    GenAiException.ErrorCode.FEATURE_NOT_FOUND -> "FEATURE_NOT_FOUND"
    GenAiException.ErrorCode.AICORE_INCOMPATIBLE -> "AICORE_INCOMPATIBLE"
    GenAiException.ErrorCode.INVALID_INPUT_IMAGE -> "INVALID_INPUT_IMAGE"
    GenAiException.ErrorCode.CACHE_PROCESSING_ERROR -> "CACHE_PROCESSING_ERROR"
    GenAiException.ErrorCode.STRUCTURED_OUTPUT_REQUEST_ERROR -> "STRUCTURED_OUTPUT_REQUEST_ERROR"
    GenAiException.ErrorCode.STRUCTURED_OUTPUT_RESPONSE_ERROR -> "STRUCTURED_OUTPUT_RESPONSE_ERROR"
    GenAiException.ErrorCode.STRUCTURED_OUTPUT_MAX_TOKENS_ERROR -> "STRUCTURED_OUTPUT_MAX_TOKENS_ERROR"
    GenAiException.ErrorCode.AUDIO_BUFFER_OVERFLOW -> "AUDIO_BUFFER_OVERFLOW"
    GenAiException.ErrorCode.MAX_TURNS_EXCEEDED -> "MAX_TURNS_EXCEEDED"
    else -> code.toString()
}
