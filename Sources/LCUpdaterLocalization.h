// LCAppUpdater — runtime localization helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT BOOL LCUpdaterUsesEnglish(void);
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
