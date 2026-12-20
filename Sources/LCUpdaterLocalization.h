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
/// Structured own-error form: the English localization key (a format
/// string) plus its arguments, carried in NSError.userInfo so the
/// message can be re-rendered after a UI language switch instead of
/// freezing in the language it was created in. Arguments are
/// NSString / NSNumber / NSError (an NSError argument re-renders
/// through LCUpdaterLocalizedErrorMessage, so a wrapped system
/// error follows the UI language too).
FOUNDATION_EXPORT NSString * const LCUpdaterErrorMessageKeyUserInfoKey;
FOUNDATION_EXPORT NSString * const LCUpdaterErrorMessageArgumentsUserInfoKey;
/// Renders an English localization key with structured arguments
/// (see above) in the current UI language. Supports %@ and the
/// integer conversions (%d/%ld/%lu/%lld/%llu) our keys use.
FOUNDATION_EXPORT NSString *LCUpdaterRenderLocalizedMessageKey(
    NSString * _Nullable key, NSArray * _Nullable arguments);
/// An NSError in `domain` whose description is the structured
/// message rendered now, and which re-renders in the new language
/// after a switch (LCUpdaterLocalizedErrorMessage reads the
/// structured form first).
FOUNDATION_EXPORT NSError *LCUpdaterStructuredError(
    NSString *domain, NSInteger code, NSString *messageKey,
    NSArray * _Nullable arguments);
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
