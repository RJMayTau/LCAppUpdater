// LCAppUpdater — download-ring geometry policy (Foundation only).
//
// The progress arc starts exactly at 12 o'clock and sweeps
// clockwise. The arc itself uses a butt line cap: a round cap
// extends half the line width *before* the start point, so the
// visible tail pokes counterclockwise past the top and the ring
// reads as not starting at zero (Hui, 2026-12-20, still off in
// beta.6 after the beta.5 fix). Roundness at the leading end is
// a separate dot centred on the arc's end point, which cannot
// shift the start.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Angle of the arc start: exactly 12 o'clock (-pi/2 in UIKit
/// coordinates, where 0 is 3 o'clock and angles grow clockwise
/// on screen).
extern const CGFloat LCUpdaterRingStartAngle;

/// Clamp a progress fraction to [0, 1]; NaN reads as 0.
CGFloat LCUpdaterRingClampedFraction(CGFloat fraction);

/// Angle of the arc end for a fraction: start + fraction * 2pi,
/// so 0 is the top, 0.25 is 3 o'clock, 0.5 is 6 o'clock and 1
/// returns to the top.
CGFloat LCUpdaterRingEndAngle(CGFloat fraction);

/// Point on the ring at the arc end for a fraction.
CGPoint LCUpdaterRingEndPoint(CGPoint center, CGFloat radius,
                              CGFloat fraction);

NS_ASSUME_NONNULL_END
