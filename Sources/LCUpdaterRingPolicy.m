// LCAppUpdater — download-ring geometry policy. See header.

#import "LCUpdaterRingPolicy.h"
#import <math.h>

const CGFloat LCUpdaterRingStartAngle = -M_PI_2;

CGFloat LCUpdaterRingClampedFraction(CGFloat fraction) {
    if (isnan(fraction)) {
        return 0;
    }
    return MIN(MAX(fraction, 0), 1);
}

CGFloat LCUpdaterRingEndAngle(CGFloat fraction) {
    return LCUpdaterRingStartAngle +
        LCUpdaterRingClampedFraction(fraction) * 2 * M_PI;
}

CGPoint LCUpdaterRingEndPoint(CGPoint center, CGFloat radius,
                              CGFloat fraction) {
    CGFloat angle = LCUpdaterRingEndAngle(fraction);
    return CGPointMake(center.x + radius * cos(angle),
                       center.y + radius * sin(angle));
}
