// LCAppUpdater — collapsing-header policy. See the header.

#import "LCUpdaterCollapsePolicy.h"

const CGFloat LCUpdaterCollapseNearTopOffset = 8.0;
const CGFloat LCUpdaterCollapsePullDownRestoreOffset = -40.0;
const CGFloat LCUpdaterCollapseSnapVelocityThreshold = 500.0;

CGFloat LCUpdaterCollapseClampedAmount(CGFloat amount,
                                       CGFloat expandedHeight) {
    return MIN(MAX(amount, 0), expandedHeight);
}

CGFloat LCUpdaterCollapseProgress(CGFloat amount, CGFloat expandedHeight) {
    return expandedHeight > 0 ? amount / expandedHeight : 0;
}

CGFloat LCUpdaterCollapseRescaledAmount(CGFloat amount,
                                        CGFloat oldExpandedHeight,
                                        CGFloat newExpandedHeight) {
    return LCUpdaterCollapseProgress(amount, oldExpandedHeight) *
           newExpandedHeight;
}

CGFloat LCUpdaterCollapseTopInset(CGFloat expandedHeight) {
    return expandedHeight > 0 ? expandedHeight + 4 : 0;
}

CGFloat LCUpdaterCollapseBottomInset(CGFloat safeAreaBottom,
                                     CGFloat tabBarOverlap,
                                     CGFloat keyboardOverlap) {
    CGFloat reserved = MAX(MAX(safeAreaBottom, tabBarOverlap),
                           keyboardOverlap);
    return MAX(reserved, 0) + 12;
}

CGFloat LCUpdaterCollapseMaxOffset(CGFloat contentHeight,
                                   CGFloat adjustedTopInset,
                                   CGFloat adjustedBottomInset,
                                   CGFloat boundsHeight) {
    return contentHeight + adjustedTopInset + adjustedBottomInset -
           boundsHeight;
}

CGFloat LCUpdaterCollapseDelta(CGFloat offset, CGFloat lastOffset) {
    return MAX(offset, 0) - MAX(lastOffset, 0);
}

LCUpdaterCollapseScrollAction LCUpdaterCollapseScrollActionForOffset(
    CGFloat offset, CGFloat delta, CGFloat maxOffset, BOOL isDragging) {
    if (offset < LCUpdaterCollapsePullDownRestoreOffset) {
        // Deliberate pull-down past the top restores the header
        // (the way back when short content left it collapsed).
        return isDragging ? LCUpdaterCollapseScrollActionArmRestore
                          : LCUpdaterCollapseScrollActionRestoreNow;
    }
    if (delta < 0 && !isDragging && offset > maxOffset) {
        // Bounce-back from bottom overscroll on short content:
        // not a user scroll-down, do not re-expand.
        return LCUpdaterCollapseScrollActionIgnoreRebound;
    }
    return delta != 0 ? LCUpdaterCollapseScrollActionApplyDelta
                      : LCUpdaterCollapseScrollActionNone;
}

BOOL LCUpdaterCollapseShouldExpandOnLayoutSwitch(CGFloat offset) {
    return offset <= LCUpdaterCollapseNearTopOffset;
}

LCUpdaterCollapseSnapDecision LCUpdaterCollapseSnapDecisionForState(
    CGFloat expandedHeight, CGFloat progress, CGFloat offset,
    CGFloat maxOffset, CGFloat velocityY, BOOL restoreOnRelease) {
    if (expandedHeight <= 0) {
        return LCUpdaterCollapseSnapDecisionNone;
    }
    if (restoreOnRelease) {
        return LCUpdaterCollapseSnapDecisionRestoreExpand;
    }
    if (offset <= LCUpdaterCollapseNearTopOffset &&
        (progress <= 0.5 || maxOffset > expandedHeight)) {
        // Resting at the top: settle expanded, unless short
        // content was flicked mostly-collapsed (stays collapsed;
        // pull-down past the restore offset brings it back). That
        // case falls through to the decision below.
        return LCUpdaterCollapseSnapDecisionExpand;
    }
    if (progress <= 0.001 || progress >= 0.999) {
        return LCUpdaterCollapseSnapDecisionNone;
    }
    BOOL collapse = progress > 0.5;
    if (velocityY < -LCUpdaterCollapseSnapVelocityThreshold) {
        collapse = YES;
    } else if (velocityY > LCUpdaterCollapseSnapVelocityThreshold) {
        collapse = NO;
    }
    return collapse ? LCUpdaterCollapseSnapDecisionCollapse
                    : LCUpdaterCollapseSnapDecisionExpand;
}
