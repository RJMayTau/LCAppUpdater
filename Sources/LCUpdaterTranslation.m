// LCAppUpdater — release-notes translation (user-supplied API key).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTranslation.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

static NSString * const kKeychainService = @"LCAppUpdater";
static NSString * const kKeychainAccount = @"TranslationAPIKey";
static NSString * const kFallbackKey = @"LCAppUpdaterTranslationAPIKey";
static NSString * const kBaseURLKey = @"LCAppUpdaterTranslationBaseURL";
static NSString * const kModelKey = @"LCAppUpdaterTranslationModel";
static NSString * const kProviderKey = @"LCAppUpdaterTranslationProvider";
static NSString * const kDefaultBaseURL = @"https://api.openai.com/v1";
static NSString * const kDefaultModel = @"gpt-4o-mini";
static const NSUInteger kCacheLimit = 200;

static NSString *LCTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

#pragma mark - Keychain

static NSString *LCKeychainAccountForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@.%@", kKeychainAccount,
        provider.length ? provider : @"custom"];
}

static NSMutableDictionary *LCKeychainQueryForAccount(NSString *account) {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account,
    } mutableCopy];
}

static NSMutableDictionary *LCKeychainQuery(void) {
    return LCKeychainQueryForAccount(
        LCKeychainAccountForProvider(LCUpdaterTranslationProvider()));
}

NSString *LCUpdaterTranslationAPIKeyRead(void) {
    NSMutableDictionary *query = LCKeychainQuery();
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query,
                                          &result);
    if (status == errSecSuccess && result) {
        NSData *data = CFBridgingRelease(result);
        NSString *key = LCTrimmed([[NSString alloc] initWithData:data
                                                        encoding:NSUTF8StringEncoding]);
        if (key) {
            return key;
        }
    } else if (result) {
        CFRelease(result);
    }
    // Keychain unavailable in the host process (or empty): the
    // UserDefaults fallback copy, if a previous save landed there.
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *fallback = LCTrimmed([defaults stringForKey:
        [NSString stringWithFormat:@"%@.%@", kFallbackKey,
            LCUpdaterTranslationProvider()]]);
    if (fallback) {
        return fallback;
    }
    // Legacy single-account keychain item (pre-provider builds).
    NSMutableDictionary *legacy = LCKeychainQueryForAccount(kKeychainAccount);
    legacy[(__bridge id)kSecReturnData] = @YES;
    legacy[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef legacyResult = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)legacy,
                            &legacyResult) == errSecSuccess && legacyResult) {
        NSData *data = CFBridgingRelease(legacyResult);
        return LCTrimmed([[NSString alloc] initWithData:data
                                               encoding:NSUTF8StringEncoding]);
    }
    if (legacyResult) {
        CFRelease(legacyResult);
    }
    return LCTrimmed([defaults stringForKey:kFallbackKey]);
}

void LCUpdaterTranslationAPIKeyWrite(NSString *key) {
    key = LCTrimmed(key);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *fallbackKey = [NSString stringWithFormat:@"%@.%@",
        kFallbackKey, LCUpdaterTranslationProvider()];
    if (!key) {
        SecItemDelete((__bridge CFDictionaryRef)LCKeychainQuery());
        SecItemDelete((__bridge CFDictionaryRef)
            LCKeychainQueryForAccount(kKeychainAccount));
        [defaults removeObjectForKey:fallbackKey];
        [defaults removeObjectForKey:kFallbackKey];
        return;
    }
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: [key dataUsingEncoding:NSUTF8StringEncoding],
        (__bridge id)kSecAttrAccessible:
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)LCKeychainQuery(),
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = LCKeychainQuery();
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status == errSecSuccess) {
        [defaults removeObjectForKey:fallbackKey];
        [defaults removeObjectForKey:kFallbackKey];
    } else {
        // Never lose the key: fall back like the GitHub token does.
        (void)status; // fall through to the UserDefaults copy below
        [defaults setObject:key forKey:fallbackKey];
    }
}

#pragma mark - Preferences

NSString *LCUpdaterTranslationBaseURL(void) {
    return LCTrimmed([[NSUserDefaults standardUserDefaults]
        stringForKey:kBaseURLKey]) ?: kDefaultBaseURL;
}

void LCUpdaterTranslationSetBaseURL(NSString *url) {
    url = LCTrimmed(url);
    // A hand-edited URL that matches no preset is a custom provider
    // (provider selection itself calls this with the preset URL).
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *preset = LCUpdaterTranslationProviderBaseURL(provider);
    if (url && preset && ![url isEqualToString:preset]) {
        [[NSUserDefaults standardUserDefaults] setObject:@"custom"
                                                  forKey:kProviderKey];
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (url && ![url isEqualToString:kDefaultBaseURL]) {
        [defaults setObject:url forKey:kBaseURLKey];
    } else {
        [defaults removeObjectForKey:kBaseURLKey];
    }
}

NSString *LCUpdaterTranslationModel(void) {
    return LCTrimmed([[NSUserDefaults standardUserDefaults]
        stringForKey:kModelKey]) ?: kDefaultModel;
}

void LCUpdaterTranslationSetModel(NSString *model) {
    model = LCTrimmed(model);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (model && ![model isEqualToString:kDefaultModel]) {
        [defaults setObject:model forKey:kModelKey];
    } else {
        [defaults removeObjectForKey:kModelKey];
    }
}

NSString *LCUpdaterTranslationProviderBaseURL(NSString *provider) {
    if ([provider isEqualToString:@"deepseek"]) {
        return @"https://api.deepseek.com";
    }
    if ([provider isEqualToString:@"qwen"]) {
        return @"https://dashscope.aliyuncs.com/compatible-mode/v1";
    }
    if ([provider isEqualToString:@"openai"]) {
        return kDefaultBaseURL;
    }
    return nil; // custom: whatever base URL the user entered
}

NSString *LCUpdaterTranslationProvider(void) {
    NSString *saved = LCTrimmed([[NSUserDefaults standardUserDefaults]
        stringForKey:kProviderKey]);
    if (saved) {
        return saved;
    }
    // Derive from the configured base URL for pre-provider builds.
    NSString *base = LCUpdaterTranslationBaseURL();
    for (NSString *provider in @[@"openai", @"deepseek", @"qwen"]) {
        if ([base isEqualToString:LCUpdaterTranslationProviderBaseURL(provider)]) {
            return provider;
        }
    }
    return @"custom";
}

void LCUpdaterTranslationSetProvider(NSString *provider) {
    provider = LCTrimmed(provider) ?: @"custom";
    [[NSUserDefaults standardUserDefaults] setObject:provider
                                              forKey:kProviderKey];
    NSString *base = LCUpdaterTranslationProviderBaseURL(provider);
    if (base) {
        LCUpdaterTranslationSetBaseURL(base);
    }
}

void LCUpdaterTranslationFetchModels(
        void (^completion)(NSArray<NSString *> *, NSString *)) {
    void (^finish)(NSArray<NSString *> *, NSString *) =
        ^(NSArray<NSString *> *models, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(models, error);
            }
        });
    };
    NSString *apiKey = LCUpdaterTranslationAPIKeyRead();
    if (!apiKey) {
        finish(nil, @"No API key configured");
        return;
    }
    NSString *base = LCUpdaterTranslationBaseURL();
    while ([base hasSuffix:@"/"]) {
        base = [base substringToIndex:base.length - 1];
    }
    if ([base hasSuffix:@"/chat/completions"]) {
        base = [base substringToIndex:base.length - @"/chat/completions".length];
    }
    NSURL *url = [NSURL URLWithString:[base stringByAppendingString:@"/models"]];
    if (!url || !url.host.length) {
        finish(nil, @"Invalid API base URL");
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30;
    [request setValue:[@"Bearer " stringByAppendingString:apiKey]
        forHTTPHeaderField:@"Authorization"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *networkError) {
        if (networkError) {
            finish(nil, networkError.localizedDescription);
            return;
        }
        id parsed = data.length
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
            : nil;
        NSMutableArray<NSString *> *models = [NSMutableArray array];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            for (id entry in parsed[@"data"] ?: @[]) {
                NSString *modelId = [entry isKindOfClass:[NSDictionary class]]
                    ? LCTrimmed(entry[@"id"]) : nil;
                if (modelId && ![models containsObject:modelId]) {
                    [models addObject:modelId];
                }
            }
        }
        if (!models.count) {
            NSString *parseError = nil;
            LCUpdaterTranslationParseResponse(data, &parseError);
            NSInteger status = [(NSHTTPURLResponse *)response statusCode];
            finish(nil, parseError.length && status == 200
                ? parseError
                : [NSString stringWithFormat:@"HTTP %ld%@",
                      (long)status,
                      parseError.length
                          ? [NSString stringWithFormat:@": %@", parseError] : @""]);
            return;
        }
        [models sortUsingSelector:@selector(localizedStandardCompare:)];
        finish(models, nil);
    }] resume];
}

NSURL *LCUpdaterTranslationEndpoint(NSString *baseURL) {
    NSString *base = LCTrimmed(baseURL);
    if (!base) {
        return nil;
    }
    while ([base hasSuffix:@"/"]) {
        base = [base substringToIndex:base.length - 1];
    }
    if (![base hasSuffix:@"/chat/completions"]) {
        base = [base stringByAppendingString:@"/chat/completions"];
    }
    NSURL *url = [NSURL URLWithString:base];
    if (!url || !([url.scheme isEqualToString:@"https"] ||
                  [url.scheme isEqualToString:@"http"]) || !url.host.length) {
        return nil;
    }
    return url;
}

#pragma mark - Cache

NSString *LCUpdaterTranslationCacheKey(NSString *text, NSString *model,
                                       NSString *targetLanguage) {
    NSString *material = [NSString stringWithFormat:@"%@\n%@\n%@",
        model ?: @"", targetLanguage ?: @"", text ?: @""];
    NSData *data = [material dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSURL *LCCacheFileURL(void) {
    NSURL *caches = [[NSFileManager defaultManager]
        URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"LCAppUpdaterTranslationCache.json"];
}

static NSMutableDictionary<NSString *, NSString *> *LCLoadCache(void) {
    NSData *data = [NSData dataWithContentsOfURL:LCCacheFileURL()];
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data
                                                        options:0 error:nil] : nil;
    return [parsed isKindOfClass:[NSDictionary class]]
        ? [parsed mutableCopy] : [NSMutableDictionary dictionary];
}

static void LCSaveCache(NSDictionary<NSString *, NSString *> *cache) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:cache
                                                   options:0 error:nil];
    [data writeToURL:LCCacheFileURL() atomically:YES];
}

NSString *LCUpdaterTranslationCached(NSString *text, NSString *targetLanguage) {
    if (!text.length) {
        return nil;
    }
    NSString *key = LCUpdaterTranslationCacheKey(
        text, LCUpdaterTranslationModel(), targetLanguage);
    return LCTrimmed(LCLoadCache()[key]);
}

void LCUpdaterTranslationClearCache(void) {
    [[NSFileManager defaultManager] removeItemAtURL:LCCacheFileURL() error:nil];
}

static void LCStoreTranslation(NSString *text, NSString *targetLanguage,
                               NSString *translated) {
    NSMutableDictionary *cache = LCLoadCache();
    cache[LCUpdaterTranslationCacheKey(text, LCUpdaterTranslationModel(),
                                       targetLanguage)] = translated;
    while (cache.count > kCacheLimit) {
        [cache removeObjectForKey:cache.allKeys.firstObject];
    }
    LCSaveCache(cache);
}

#pragma mark - Request

NSString *LCUpdaterTranslationParseResponse(NSData *data,
                                            NSString **errorMessage) {
    id parsed = data.length
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
        : nil;
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    id error = parsed[@"error"];
    if ([error isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = LCTrimmed(error[@"message"]) ?: @"API error";
        }
        return nil;
    }
    NSArray *choices = parsed[@"choices"];
    NSDictionary *message = [choices.firstObject isKindOfClass:[NSDictionary class]]
        ? choices.firstObject[@"message"] : nil;
    NSString *content = [message isKindOfClass:[NSDictionary class]]
        ? LCTrimmed(message[@"content"]) : nil;
    if (!content && errorMessage) {
        *errorMessage = @"Empty translation";
    }
    return content;
}

void LCUpdaterTranslateText(NSString *text, NSString *targetLanguage,
                            void (^completion)(NSString *, NSString *)) {
    void (^finish)(NSString *, NSString *) = ^(NSString *translated,
                                               NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(translated, error);
            }
        });
    };
    if (!text.length) {
        finish(nil, @"Nothing to translate");
        return;
    }
    NSString *cached = LCUpdaterTranslationCached(text, targetLanguage);
    if (cached) {
        finish(cached, nil);
        return;
    }
    NSString *apiKey = LCUpdaterTranslationAPIKeyRead();
    if (!apiKey) {
        finish(nil, @"No API key configured");
        return;
    }
    NSURL *endpoint = LCUpdaterTranslationEndpoint(LCUpdaterTranslationBaseURL());
    if (!endpoint) {
        finish(nil, @"Invalid API base URL");
        return;
    }
    NSString *model = LCUpdaterTranslationModel();
    NSDictionary *body = @{
        @"model": model,
        @"temperature": @0,
        @"messages": @[
            @{@"role": @"system",
              @"content": [NSString stringWithFormat:
                  @"Translate the user's release notes into %@. "
                  @"Preserve Markdown formatting exactly (headings, lists, "
                  @"links, code blocks), version numbers and URLs. "
                  @"Output only the translation.",
                  targetLanguage ?: @"Simplified Chinese"]},
            @{@"role": @"user", @"content": text},
        ],
    };
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:endpoint];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 60;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:[@"Bearer " stringByAppendingString:apiKey]
        forHTTPHeaderField:@"Authorization"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body
                                                       options:0 error:nil];
    [[[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *networkError) {
        if (networkError) {
            finish(nil, networkError.localizedDescription);
            return;
        }
        NSInteger status = [(NSHTTPURLResponse *)response statusCode];
        NSString *parseError = nil;
        NSString *translated = LCUpdaterTranslationParseResponse(data, &parseError);
        if (!translated) {
            finish(nil, parseError.length && status == 200
                ? parseError
                : [NSString stringWithFormat:@"HTTP %ld%@",
                      (long)status,
                      parseError.length
                          ? [NSString stringWithFormat:@": %@", parseError] : @""]);
            return;
        }
        LCStoreTranslation(text, targetLanguage, translated);
        finish(translated, nil);
    }] resume];
}
