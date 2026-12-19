// Host tests for UI-language error mapping.
#import <Foundation/Foundation.h>
#import "LCUpdaterLocalization.h"

static int failures = 0;
#define CHECK(cond, name) do { if (!(cond)) { NSLog(@"FAIL: %s", name); failures++; } } while (0)

int main(void) {
    @autoreleasepool {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSString *saved = [defaults stringForKey:LCUpdaterLanguageDefaultsKey];

        [defaults setObject:@"en" forKey:LCUpdaterLanguageDefaultsKey];
        NSError *offline = [NSError errorWithDomain:NSURLErrorDomain
                                               code:NSURLErrorNotConnectedToInternet
                                           userInfo:nil];
        CHECK([LCUpdaterLocalizedErrorMessage(offline) isEqualToString:
               @"The Internet connection appears to be offline."],
              "offline English");
        NSError *timeout = [NSError errorWithDomain:NSURLErrorDomain
                                               code:NSURLErrorTimedOut
                                           userInfo:nil];
        CHECK([LCUpdaterLocalizedErrorMessage(timeout) isEqualToString:
               @"The request timed out."], "timeout English");
        CHECK(LCUpdaterLocalizedErrorMessage(nil) == nil, "nil preserved");
        // Prefix checks: macOS canonicalizes zh_CN to zh_Hans_CN.
        CHECK([[LCUpdaterUILocale() localeIdentifier] hasPrefix:@"en"],
              "English locale");

        // Structured own errors re-render after a language switch:
        // key + numeric argument, and a wrapped system error.
        NSError *http = LCUpdaterStructuredError(
            @"LCAppUpdater.AppDownloads", 1,
            @"Download failed (HTTP %ld).", @[@404]);
        CHECK([LCUpdaterLocalizedErrorMessage(http) isEqualToString:
               @"Download failed (HTTP 404)."],
              "structured HTTP English");
        NSError *wrapped = LCUpdaterStructuredError(
            @"LCAppUpdater", 3,
            @"Could not re-fetch this wrapped source without its signature. %@",
            @[offline]);
        CHECK([LCUpdaterLocalizedErrorMessage(wrapped) isEqualToString:
               @"Could not re-fetch this wrapped source without its signature. The Internet connection appears to be offline."],
              "structured wrapped English");
        CHECK([LCUpdaterRenderLocalizedMessageKey(
                   @"Using cache. %@", @[http]) isEqualToString:
               @"Using cache. Download failed (HTTP 404)."],
              "render Using cache English");

        [defaults setObject:@"zh-CN" forKey:LCUpdaterLanguageDefaultsKey];
        CHECK([LCUpdaterLocalizedErrorMessage(http) isEqualToString:
               @"下载失败（HTTP 404）。"],
              "structured HTTP re-renders Chinese");
        CHECK([LCUpdaterLocalizedErrorMessage(wrapped) isEqualToString:
               @"无法在去除签名后重新获取此包装源。似乎已断开与互联网的连接。"],
              "structured wrapped re-renders Chinese");
        CHECK([LCUpdaterRenderLocalizedMessageKey(
                   @"Using cache. %@", @[http]) isEqualToString:
               @"已使用缓存。下载失败（HTTP 404）。"],
              "render Using cache Chinese, detail kept");
        CHECK([LCUpdaterLocalizedErrorMessage(offline) isEqualToString:
               @"似乎已断开与互联网的连接。"], "offline Chinese");
        CHECK([[LCUpdaterUILocale() localeIdentifier] hasPrefix:@"zh"],
              "Chinese locale");
        // Foreign English system text must not leak into Chinese UI.
        NSError *foreign = [NSError errorWithDomain:@"SomeHostDomain" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"Something broke badly"}];
        CHECK([LCUpdaterLocalizedErrorMessage(foreign) isEqualToString:
               @"无法完成此操作。"], "foreign text generic in Chinese UI");

        if (saved) {
            [defaults setObject:saved forKey:LCUpdaterLanguageDefaultsKey];
        } else {
            [defaults removeObjectForKey:LCUpdaterLanguageDefaultsKey];
        }
        if (failures) {
            NSLog(@"%d localization test(s) failed", failures);
            return 1;
        }
        NSLog(@"Localization tests passed");
    }
    return 0;
}
