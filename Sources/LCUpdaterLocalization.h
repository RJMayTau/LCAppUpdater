// LCAppUpdater — runtime localization helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT BOOL LCUpdaterUsesEnglish(void);
/// Locale matching the chosen UI language (en_US / zh_CN), resolved
/// on every call so the language picker applies immediately. System
/// formatters/errors otherwise follow the device language and mix
/// languages when it differs from the UI language.
FOUNDATION_EXPORT NSLocale *LCUpdaterUILocale(void);
/// User-visible message for an NSError in the UI language. System
/// errors (NSURLError, Cocoa/POSIX file errors) carry a
/// localizedDescription in the *device* language, so known codes are
/// mapped to our own localized strings; unknown system text whose
/// script does not match the UI language falls back to a localized
/// generic message instead of mixing languages.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterLocalizedErrorMessage(NSError * _Nullable error);
FOUNDATION_EXPORT NSString * const LCUpdaterLanguageDefaultsKey; // LCAppUpdaterLanguage
/// Keys are the English strings. English returns the key itself; Chinese
/// returns the zh-CN translation, or the key when untranslated.
FOUNDATION_EXPORT NSString *LCLocalized(NSString *key);
FOUNDATION_EXPORT NSString *LCLocalizedFormat(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
/// For the few strings whose English wording differs by context while the
/// Chinese wording is identical. Both complete format strings live here, not
/// in UIKit callers.
FOUNDATION_EXPORT NSString *LCUpdaterLocalizedPairFormat(NSString *chineseFormat,
                                                          NSString *englishFormat,
                                                          ...) NS_FORMAT_FUNCTION(1, 3);

NS_ASSUME_NONNULL_END
