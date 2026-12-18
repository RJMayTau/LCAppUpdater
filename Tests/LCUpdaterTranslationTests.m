// LCAppUpdater — translation policy tests (endpoint, cache key, parse).
#import <Foundation/Foundation.h>
#import "LCUpdaterTranslation.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { failures++; NSLog(@"FAIL: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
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

        NSString *key1 = LCUpdaterTranslationCacheKey(@"notes", @"m1", @"Simplified Chinese");
        NSString *key2 = LCUpdaterTranslationCacheKey(@"notes", @"m1", @"Simplified Chinese");
        NSString *key3 = LCUpdaterTranslationCacheKey(@"notes", @"m2", @"Simplified Chinese");
        NSString *key4 = LCUpdaterTranslationCacheKey(@"other", @"m1", @"Simplified Chinese");
        CHECK([key1 isEqualToString:key2] && key1.length == 64, "cache key stable");
        CHECK(![key1 isEqualToString:key3], "cache key varies by model");
        CHECK(![key1 isEqualToString:key4], "cache key varies by text");

        NSString *error = nil;
        NSData *ok = [@"{\"choices\":[{\"message\":{\"content\":\" 你好 \"}}]}"
            dataUsingEncoding:NSUTF8StringEncoding];
        CHECK([LCUpdaterTranslationParseResponse(ok, &error)
                  isEqualToString:@"你好"], "parse content");
        NSData *apiError = [@"{\"error\":{\"message\":\"bad key\"}}"
            dataUsingEncoding:NSUTF8StringEncoding];
        CHECK(LCUpdaterTranslationParseResponse(apiError, &error) == nil &&
              [error isEqualToString:@"bad key"], "parse api error");
        CHECK(LCUpdaterTranslationParseResponse([@"<html>" dataUsingEncoding:NSUTF8StringEncoding],
                                                &error) == nil,
              "parse garbage");

        CHECK([LCUpdaterTranslationProviderBaseURL(@"deepseek")
                  isEqualToString:@"https://api.deepseek.com"], "deepseek base");
        CHECK([LCUpdaterTranslationProviderBaseURL(@"qwen")
                  containsString:@"dashscope.aliyuncs.com"], "qwen base");
        CHECK(LCUpdaterTranslationProviderBaseURL(@"custom") == nil,
              "custom has no preset base");

        if (failures) {
            NSLog(@"%d translation test(s) failed", failures);
            return 1;
        }
        NSLog(@"All translation tests passed.");
        return 0;
    }
}
