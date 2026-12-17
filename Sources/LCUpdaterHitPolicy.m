// LCAppUpdater — expanded hit-region policy. See the header.

#import "LCUpdaterHitPolicy.h"

const CGFloat LCUpdaterMinimumHitHeight = 44.0;

CGRect LCUpdaterExpandedHitFrame(CGRect frame) {
    CGFloat extraY = MAX(0.0, (LCUpdaterMinimumHitHeight - CGRectGetHeight(frame)) / 2.0);
    return CGRectInset(frame, 0, -extraY);
}

NSInteger LCUpdaterExpandedHitTargetIndex(NSArray<NSValue *> *frames,
                                          CGPoint point) {
    for (NSUInteger i = 0; i < frames.count; i++) {
        if (CGRectContainsPoint(LCUpdaterExpandedHitFrame(frames[i].CGRectValue), point)) {
            return (NSInteger)i;
        }
    }
    return NSNotFound;
}

BOOL LCUpdaterHitShouldReroute(LCUpdaterHitKind kind) {
    return kind == LCUpdaterHitKindPlainArea;
}
