// LCAppUpdater — expanded hit-region policy (Foundation only).
//
// Compact 32pt controls accept touches in a 44pt-tall region. The
// geometry and routing decisions live here so overlap priority and
// reroute eligibility have executable coverage; UIKit traversal in
// LCUpdaterUI.m only collects frames and applies the verdict.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Minimum interactive height for compact controls.
extern const CGFloat LCUpdaterMinimumHitHeight; // 44

/// Frame grown vertically (centered) to at least the minimum hit
/// height. Already-tall frames are returned unchanged.
CGRect LCUpdaterExpandedHitFrame(CGRect frame);

/// Frame boxing that works on both iOS and macOS (the NSValue
/// CGRect conveniences are iOS-only; host tests compile on macOS).
NSValue *LCUpdaterHitValueWithFrame(CGRect frame);
CGRect LCUpdaterHitFrameFromValue(NSValue *value);

/// Index of the expanded button whose grown frame contains the point,
/// or NSNotFound. Frames are in a common coordinate space, in
/// traversal (subview) order; the first match wins, matching the
/// depth-first search this replaced.
NSInteger LCUpdaterExpandedHitTargetIndex(NSArray<NSValue *> *frames,
                                          CGPoint point);

/// What the system's hit test landed on, reduced for routing.
typedef NS_ENUM(NSInteger, LCUpdaterHitKind) {
    LCUpdaterHitKindPlainArea,       // container / label / empty space
    LCUpdaterHitKindControl,         // UIControl (incl. the buttons)
    LCUpdaterHitKindScrollableList,  // UITableView / UICollectionView
};

/// Rerouting to an expanded button is only allowed from plain areas;
/// a touch on a real control or list content is never stolen.
BOOL LCUpdaterHitShouldReroute(LCUpdaterHitKind kind);

NS_ASSUME_NONNULL_END
