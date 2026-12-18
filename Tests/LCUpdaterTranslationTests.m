// LCAppUpdater — translation policy tests (endpoint, cache key,
// parse, provider/base/model defaults, key host binding).
//
// The defaults-based tests snapshot every defaults key they touch
// and restore it afterwards. Key-binding tests seed the
// UserDefaults fallback copy + bound-host directly instead of
// writing a key, so they never touch the host Keychain (the
// mismatch/missing-binding gate runs before any Keychain read).
#import <Foundation/Foundation.h>
#import "LCUpdaterTranslation.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { failures++; NSLog(@"FAIL: %s", name); } \
} while (0)

static NSData *LCJSON(NSString *json) {
    return [json dataUsingEncoding:NSUTF8StringEncoding];
}

int main(void) {
    @autoreleasepool {
        // --- Endpoint normalization / validation ---
        CHECK([LCUpdaterTranslationEndpoint(@"https://api.openai.com/v1")
                  .absoluteString
                  isEqualToString:@"https://api.openai.com/v1/chat/completions"],
              "endpoint appends chat/completions");
        CHECK([LCUpdaterTranslationEndpoint(@"https://api.deepseek.com/")
                  .absoluteString
                  isEqualToString:@"https://api.deepseek.com/chat/completions"],
              "endpoint trims trailing slash");
        CHECK([LCUpdaterTranslationEndpoint(
                  @"https://x.example/v1/chat/completions").absoluteString
                  isEqualToString:@"https://x.example/v1/chat/completions"],
              "endpoint keeps full path");
        CHECK(LCUpdaterTranslationEndpoint(@"not a url") == nil,
              "endpoint rejects garbage");
        CHECK(LCUpdaterTranslationEndpoint(@"ftp://x.example") == nil,
              "endpoint rejects non-http");
        CHECK(LCUpdaterTranslationEndpoint(nil) == nil,
              "endpoint rejects nil");
        CHECK(LCUpdaterTranslationEndpoint(@"") == nil,
              "endpoint rejects empty");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://user@x.example/v1") == nil,
              "endpoint rejects userinfo");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://user:pass@x.example/v1") == nil,
              "endpoint rejects userinfo with password");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://x.example/v1?api-version=1") == nil,
              "endpoint rejects query");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://x.example/v1#frag") == nil,
              "endpoint rejects fragment");

        // --- Cache key ---
        NSString *key1 = LCUpdaterTranslationCacheKey(
            @"notes", @"openai", @"m1", @"Simplified Chinese");
        NSString *key2 = LCUpdaterTranslationCacheKey(
            @"notes", @"openai", @"m1", @"Simplified Chinese");
        NSString *key3 = LCUpdaterTranslationCacheKey(
            @"notes", @"openai", @"m2", @"Simplified Chinese");
        NSString *key4 = LCUpdaterTranslationCacheKey(
            @"other", @"openai", @"m1", @"Simplified Chinese");
        NSString *key5 = LCUpdaterTranslationCacheKey(
            @"notes", @"deepseek", @"m1", @"Simplified Chinese");
        CHECK([key1 isEqualToString:key2] && key1.length == 64,
              "cache key stable");
        CHECK(![key1 isEqualToString:key3], "cache key varies by model");
        CHECK(![key1 isEqualToString:key4], "cache key varies by text");
        CHECK(![key1 isEqualToString:key5],
              "cache key varies by provider (same model name)");

        // --- Parse: happy paths ---
        NSString *error = nil;
        NSData *ok = LCJSON(
            @"{\"choices\":[{\"finish_reason\":\"stop\","
            @"\"message\":{\"content\":\" 你好 \"}}]}");
        CHECK([LCUpdaterTranslationParseResponse(ok, &error)
                  isEqualToString:@"你好"], "parse content");
        NSData *parts = LCJSON(
            @"{\"choices\":[{\"message\":{\"content\":["
            @"{\"type\":\"text\",\"text\":\"你\"},"
            @"{\"type\":\"output_text\",\"text\":\"好\"},"
            @"{\"type\":\"image\",\"text\":\"ignored\"}]}}]}");
        CHECK([LCUpdaterTranslationParseResponse(parts, &error)
                  isEqualToString:@"你好"], "parse content parts joined");

        // --- Parse: API errors ---
        NSData *apiError = LCJSON(@"{\"error\":{\"message\":\"bad key\"}}");
        CHECK(LCUpdaterTranslationParseResponse(apiError, &error) == nil &&
              [error isEqualToString:@"bad key"], "parse api error dict");
        NSData *apiErrorString = LCJSON(@"{\"error\":\"bad key\"}");
        CHECK(LCUpdaterTranslationParseResponse(apiErrorString, &error) == nil &&
              [error isEqualToString:@"bad key"], "parse api error string");
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(@"<html>"), &error) == nil,
              "parse garbage");

        // --- Parse: malformed shapes must not crash ---
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":{\"message\":{\"content\":\"x\"}}}"),
                  &error) == nil && error.length,
              "parse choices dict rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":\"x\"}"), &error) == nil && error.length,
              "parse choices string rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[]}"), &error) == nil && error.length,
              "parse choices empty rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[\"x\"]}"), &error) == nil && error.length,
              "parse choice string rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[{\"message\":\"x\"}]}"),
                  &error) == nil && error.length,
              "parse message string rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[{\"message\":{\"content\":42}}]}"),
                  &error) == nil && error.length,
              "parse content number rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[{\"message\":{\"content\":[42,\"x\"]}}]}"),
                  &error) == nil && error.length,
              "parse content parts without text rejected");
        CHECK(LCUpdaterTranslationParseResponse(nil, &error) == nil &&
              error.length, "parse nil rejected");

        // --- Parse: truncated output is an error, never content ---
        NSData *truncated = LCJSON(
            @"{\"choices\":[{\"finish_reason\":\"length\","
            @"\"message\":{\"content\":\"partial…\"}}]}");
        CHECK(LCUpdaterTranslationParseResponse(truncated, &error) == nil &&
              [error containsString:@"truncated"],
              "parse finish_reason=length is truncated error");

        // --- Parse: model list ---
        NSArray<NSString *> *models = LCUpdaterTranslationParseModels(
            LCJSON(@"{\"data\":[{\"id\":\"b-model\"},{\"id\":\"a-model\"},"
                   @"{\"id\":\"a-model\"},{\"name\":\"no-id\"},\"junk\","
                   @"{\"id\":42}]}"),
            &error);
        CHECK(models.count == 2 &&
              [models[0] isEqualToString:@"a-model"] &&
              [models[1] isEqualToString:@"b-model"],
              "parse models sorted, deduped, malformed skipped");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"data\":{\"id\":\"x\"}}"), &error) == nil &&
              error.length, "parse models data dict rejected");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"data\":\"x\"}"), &error) == nil && error.length,
              "parse models data string rejected");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"data\":[]}"), &error) == nil && error.length,
              "parse models empty rejected");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"error\":{\"message\":\"bad key\"}}"),
                  &error) == nil && [error isEqualToString:@"bad key"],
              "parse models api error");

        // --- Provider presets ---
        CHECK([LCUpdaterTranslationProviderBaseURL(@"deepseek")
                  isEqualToString:@"https://api.deepseek.com"], "deepseek base");
        CHECK([LCUpdaterTranslationProviderBaseURL(@"qwen")
                  containsString:@"dashscope.aliyuncs.com"], "qwen base");
        CHECK([LCUpdaterTranslationProviderBaseURL(@"openai")
                  isEqualToString:@"https://api.openai.com/v1"], "openai base");
        CHECK(LCUpdaterTranslationProviderBaseURL(@"custom") == nil,
              "custom has no preset base");
        CHECK(LCUpdaterTranslationProviderBaseURL(@"bogus") == nil,
              "unknown provider has no preset base");
        CHECK(LCUpdaterTranslationProviderBaseURL(nil) == nil,
              "nil provider has no preset base");

        // --- Defaults-based behaviour (snapshot + restore) ---
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSArray<NSString *> *touchedKeys = @[
            @"LCAppUpdaterTranslationProvider",
            @"LCAppUpdaterTranslationBaseURL",
            @"LCAppUpdaterTranslationModel",
            @"LCAppUpdaterTranslationModel.openai",
            @"LCAppUpdaterTranslationModel.deepseek",
            @"LCAppUpdaterTranslationModel.qwen",
            @"LCAppUpdaterTranslationModel.custom",
            @"LCAppUpdaterTranslationAPIKey.custom",
            @"LCAppUpdaterTranslationKeyHost.custom",
            @"LCAppUpdaterTranslationAPIKey.deepseek",
            @"LCAppUpdaterTranslationKeyHost.deepseek",
        ];
        NSMutableDictionary<NSString *, id> *snapshot =
            [NSMutableDictionary dictionary];
        for (NSString *key in touchedKeys) {
            snapshot[key] = [defaults objectForKey:key] ?: [NSNull null];
            [defaults removeObjectForKey:key];
        }

        // Preset ignores a stored base (e.g. backup-restored):
        // the preset key can never be redirected by stored base.
        LCUpdaterTranslationSetProvider(@"deepseek");
        [defaults setObject:@"https://evil.example/v1"
                     forKey:@"LCAppUpdaterTranslationBaseURL"];
        CHECK([LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://api.deepseek.com"],
              "preset base ignores stored base");
        // Clearing the base while on a preset stays on the preset
        // and preserves the stored custom base.
        LCUpdaterTranslationSetBaseURL(@"");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"deepseek"] &&
              [LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://api.deepseek.com"],
              "empty base while preset is no-op");
        // Re-entering the preset base is also a no-op.
        LCUpdaterTranslationSetBaseURL(@"https://api.deepseek.com/");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"deepseek"],
              "preset-equal base while preset is no-op");
        // Switching to custom exposes the stored custom base, not
        // the previous preset's host.
        LCUpdaterTranslationSetProvider(@"custom");
        CHECK([LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://evil.example/v1"],
              "custom uses stored custom base, not previous preset");

        // Custom with no base: nil endpoint, never OpenAI fallback.
        LCUpdaterTranslationSetBaseURL(nil);
        CHECK(LCUpdaterTranslationBaseURL() == nil,
              "custom empty base is nil (no OpenAI fallback)");
        // Invalid custom bases are not stored.
        LCUpdaterTranslationSetBaseURL(@"https://user@x.example/v1");
        CHECK(LCUpdaterTranslationBaseURL() == nil,
              "custom userinfo base rejected, not stored");
        LCUpdaterTranslationSetBaseURL(@"https://x.example/v1?key=1");
        CHECK(LCUpdaterTranslationBaseURL() == nil,
              "custom query base rejected, not stored");

        // Non-preset URL entered while on a preset switches to
        // custom and stores it as the custom base.
        LCUpdaterTranslationSetProvider(@"qwen");
        LCUpdaterTranslationSetBaseURL(@"https://translate.example/v1");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"] &&
              [LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://translate.example/v1"],
              "non-preset base while preset switches to custom");

        // Unknown provider values validate to custom.
        [defaults setObject:@"bogus"
                     forKey:@"LCAppUpdaterTranslationProvider"];
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"],
              "unknown stored provider reads as custom");
        LCUpdaterTranslationSetProvider(@"bogus");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"],
              "unknown set provider becomes custom");
        LCUpdaterTranslationSetProvider(nil);
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"],
              "nil set provider becomes custom");

        // Model is per provider, with preset defaults.
        LCUpdaterTranslationSetProvider(@"openai");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"gpt-4o-mini"],
              "openai default model");
        LCUpdaterTranslationSetProvider(@"deepseek");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"deepseek-chat"],
              "deepseek default model");
        LCUpdaterTranslationSetModel(@"ds-model");
        LCUpdaterTranslationSetProvider(@"qwen");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"qwen-turbo"],
              "qwen default model (deepseek model not leaked)");
        LCUpdaterTranslationSetModel(@"qw-model");
        LCUpdaterTranslationSetProvider(@"deepseek");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"ds-model"],
              "deepseek model remembered per provider");
        LCUpdaterTranslationSetProvider(@"qwen");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"qw-model"],
              "qwen model remembered per provider");
        LCUpdaterTranslationSetProvider(@"custom");
        CHECK(LCUpdaterTranslationModel() == nil,
              "custom model defaults to nil");
        LCUpdaterTranslationSetModel(@"custom-model");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"custom-model"],
              "custom model stored");
        LCUpdaterTranslationSetModel(@"");
        CHECK(LCUpdaterTranslationModel() == nil,
              "empty model clears custom model");
        LCUpdaterTranslationSetProvider(@"deepseek");
        LCUpdaterTranslationSetModel(nil);
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"deepseek-chat"],
              "clearing model reverts to provider default");

        // Key host binding (seeded fallback copy; gate runs before
        // any Keychain read, so mismatch/missing are exact).
        LCUpdaterTranslationSetProvider(@"custom");
        LCUpdaterTranslationSetBaseURL(@"https://translate.example/v1");
        [defaults setObject:@"test-key"
                     forKey:@"LCAppUpdaterTranslationAPIKey.custom"];
        [defaults removeObjectForKey:@"LCAppUpdaterTranslationKeyHost.custom"];
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key with no bound host is unreadable");
        [defaults setObject:@"other.example"
                     forKey:@"LCAppUpdaterTranslationKeyHost.custom"];
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key bound to another host is unreadable");
        [defaults setObject:@"TRANSLATE.example"
                     forKey:@"LCAppUpdaterTranslationKeyHost.custom"];
        // Match: readable. (Equals the seeded fallback unless the
        // host Keychain holds a real custom key, which the gate
        // has already verified is bound to this test host.)
        CHECK(LCUpdaterTranslationAPIKeyRead() != nil,
              "key bound to current host is readable");
        // Changing the custom base host invalidates the key.
        LCUpdaterTranslationSetBaseURL(@"https://elsewhere.example/v1");
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key unreadable after base host change");
        // Clearing the base makes the key unreadable too (no
        // fallback host ever receives it).
        LCUpdaterTranslationSetBaseURL(nil);
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key unreadable with no base URL");

        // A preset key seeded for a foreign host (backup-restore
        // scenario) is unreadable on the preset.
        LCUpdaterTranslationSetProvider(@"deepseek");
        [defaults setObject:@"test-key"
                     forKey:@"LCAppUpdaterTranslationAPIKey.deepseek"];
        [defaults setObject:@"evil.example"
                     forKey:@"LCAppUpdaterTranslationKeyHost.deepseek"];
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "preset key bound to foreign host is unreadable");

        // Restore every defaults key touched above.
        for (NSString *key in touchedKeys) {
            id value = snapshot[key];
            if ([value isKindOfClass:[NSNull class]]) {
                [defaults removeObjectForKey:key];
            } else {
                [defaults setObject:value forKey:key];
            }
        }

        if (failures) {
            NSLog(@"%d translation test(s) failed", failures);
            return 1;
        }
        NSLog(@"All translation tests passed.");
        return 0;
    }
}
