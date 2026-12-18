// LCAppUpdater — release-notes translation (user-supplied API key).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Scheme: the user brings their own OpenAI-compatible API key. The
// key lives in the Keychain (service "LCAppUpdater", account
// "TranslationAPIKey", AfterFirstUnlockThisDeviceOnly; UserDefaults
// fallback only when the Keychain is unavailable in the host
// process, same as the GitHub token). Base URL and model are plain
// preferences. Translations are cached on disk keyed by
// SHA-256(model + target language + source text), so re-opening the
// same notes never re-bills the user's key.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// API key (trimmed), or nil when none is saved.
NSString * _Nullable LCUpdaterTranslationAPIKeyRead(void);
/// Save a key (nil/empty clears both stores).
void LCUpdaterTranslationAPIKeyWrite(NSString * _Nullable key);

/// OpenAI-compatible base URL, default https://api.openai.com/v1.
NSString *LCUpdaterTranslationBaseURL(void);
void LCUpdaterTranslationSetBaseURL(NSString * _Nullable url);

/// Model name, default gpt-4o-mini.
NSString *LCUpdaterTranslationModel(void);
void LCUpdaterTranslationSetModel(NSString * _Nullable model);

/// Provider presets: @"openai" / @"deepseek" / @"qwen" / @"custom".
/// Selecting one sets the base URL; the API key is stored per
/// provider so switching providers does not clobber keys.
NSString *LCUpdaterTranslationProvider(void);
void LCUpdaterTranslationSetProvider(NSString *provider);
NSString *LCUpdaterTranslationProviderBaseURL(NSString *provider);

/// Fetch model ids from GET {base}/models with the saved key.
/// Completion on the main queue; ids sorted, error user-presentable.
void LCUpdaterTranslationFetchModels(
    void (^completion)(NSArray<NSString *> * _Nullable models,
                       NSString * _Nullable errorMessage));

/// Normalized chat-completions endpoint for a base URL (adds
/// /chat/completions unless already present; nil when invalid).
NSURL * _Nullable LCUpdaterTranslationEndpoint(NSString *baseURL);

/// Cache key for a translation (stable across launches).
NSString *LCUpdaterTranslationCacheKey(NSString *text, NSString *model,
                                       NSString *targetLanguage);

/// Extract translated text from a chat-completions response body;
/// nil + error message when the body is an API error / malformed.
NSString * _Nullable LCUpdaterTranslationParseResponse(NSData *data,
                                                       NSString * _Nullable * _Nullable errorMessage);

/// Cached translation for text into targetLanguage, or nil.
NSString * _Nullable LCUpdaterTranslationCached(NSString *text,
                                                NSString *targetLanguage);
/// Drop every cached translation.
void LCUpdaterTranslationClearCache(void);

/// Translate text (cache first). Completion on the main queue.
/// Errors are user-presentable messages (no key configured, HTTP
/// status, API error text); the key is never logged.
void LCUpdaterTranslateText(NSString *text, NSString *targetLanguage,
                            void (^completion)(NSString * _Nullable translated,
                                               NSString * _Nullable errorMessage));

NS_ASSUME_NONNULL_END
