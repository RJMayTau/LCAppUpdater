// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUI.h"
#import "LCUpdaterBrowsePolicy.h"
#import "LCUpdaterHitPolicy.h"
#import "LCUpdaterEntry.h"
#import "LCUpdaterAppDownloads.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterPresentationPolicy.h"
#import "LCUpdaterPreferenceStorage.h"
#import "LCUpdaterService.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterTargetAdapter.h"
#import "LCUpdaterTweaks.h"
#import "LCUpdaterUserDefaultsStorage.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const CGFloat kFloatingButtonMargin = 10.0;
static const CGFloat kFloatingButtonBottomClearance = 72.0;
static const CGFloat kFloatingButtonSize = 36.0;
static NSString * const kPillSideKey = @"LCAppUpdater.pillSnapRight";
static NSString * const kPillYKey = @"LCAppUpdater.pillY";

@interface LCUpdaterFloatingButton : UIButton
@end

@implementation LCUpdaterFloatingButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraY = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    return CGRectContainsPoint(CGRectInset(self.bounds, -6.0, -extraY), point);
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.78 : 1.0;
}
@end

/// Compact 32pt-high controls (source pills, Sort/Layout menus,
/// download actions) keep their visual size but accept touches in a
/// 44pt-tall region, matching the floating button's hit expansion.
@interface LCUpdaterExpandedHitButton : UIButton
@end

@implementation LCUpdaterExpandedHitButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(LCUpdaterExpandedHitFrame(self.bounds), point);
}
@end

/// Ancestor bounds clip hit testing before a button's expanded
/// pointInside ever runs (toolbar container is exactly one row tall,
/// pill scroll view 40pt). The browse page's root view re-checks its
/// expanded buttons when the touch landed on a non-interactive area,
/// so the 44pt region is real with zero layout change.
static void LCUpdaterCollectExpandedButtons(UIView *root, UIView *space,
                                            NSMutableArray<UIView *> *buttons,
                                            NSMutableArray<NSValue *> *frames) {
    for (UIView *subview in root.subviews) {
        if (subview.hidden || subview.alpha < 0.01 || !subview.userInteractionEnabled) {
            continue;
        }
        if ([subview isKindOfClass:[LCUpdaterExpandedHitButton class]]) {
            [buttons addObject:subview];
            [frames addObject:LCUpdaterHitValueWithFrame(
                [subview convertRect:subview.bounds toView:space])];
        }
        LCUpdaterCollectExpandedButtons(subview, space, buttons, frames);
    }
}

static UIView *LCUpdaterExpandedButtonHit(UIView *root, CGPoint point) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    NSMutableArray<NSValue *> *frames = [NSMutableArray array];
    LCUpdaterCollectExpandedButtons(root, root, buttons, frames);
    NSInteger index = LCUpdaterExpandedHitTargetIndex(frames, point);
    return index == NSNotFound ? nil : buttons[(NSUInteger)index];
}

@interface LCUpdaterExpandedHitRootView : UIView
@end

@implementation LCUpdaterExpandedHitRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    // Never steal a touch that landed on a real control, cell, or
    // scrollable content; only plain container/label areas reroute.
    LCUpdaterHitKind kind = LCUpdaterHitKindPlainArea;
    for (UIView *view = hit; view && view != self; view = view.superview) {
        if ([view isKindOfClass:[UIControl class]]) {
            kind = LCUpdaterHitKindControl;
            break;
        }
        if ([view isKindOfClass:[UITableView class]] ||
            [view isKindOfClass:[UICollectionView class]]) {
            kind = LCUpdaterHitKindScrollableList;
            break;
        }
    }
    if (!LCUpdaterHitShouldReroute(kind)) {
        return hit;
    }
    return LCUpdaterExpandedButtonHit(self, point) ?: hit;
}
@end


/// Compact capsule segmented control for Sort | Layout, shared by the
/// Update / Installed / Sources toolbars (Hui 2026-12-17): icon-only
/// segments (sort glyph, current-layout glyph), each opening its
/// existing UIMenu. No text, so the toolbar row is just count + this
/// control; accessibility still announces the current values.
@interface LCUpdaterSortLayoutControl : UIView
@property (nonatomic, strong, readonly) UIButton *sortButton;
@property (nonatomic, strong, readonly) UIButton *layoutButton;
- (void)setSortSymbol:(NSString *)symbol value:(NSString *)value;
- (void)setLayoutSymbol:(NSString *)symbol value:(NSString *)value;
@end

@implementation LCUpdaterSortLayoutControl {
    UIButton *_sortButton;
    UIButton *_layoutButton;
}
- (UIButton *)segmentButton {
    UIButton *button = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.showsMenuAsPrimaryAction = YES;
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.background.backgroundColor = [UIColor clearColor];
    config.baseForegroundColor = [UIColor labelColor];
    config.contentInsets = NSDirectionalEdgeInsetsMake(0, 0, 0, 0);
    config.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:14
                                                         weight:UIImageSymbolWeightSemibold];
    button.configuration = config;
    button.accessibilityTraits = UIAccessibilityTraitButton;
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintEqualToConstant:36],
        [button.heightAnchor constraintEqualToConstant:32]
    ]];
    return button;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.backgroundColor = [UIColor tertiarySystemFillColor];
        self.layer.cornerRadius = 16;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _sortButton = [self segmentButton];
        _layoutButton = [self segmentButton];
        UIView *divider = [[UIView alloc] init];
        divider.translatesAutoresizingMaskIntoConstraints = NO;
        divider.backgroundColor = [UIColor separatorColor];
        divider.userInteractionEnabled = NO;
        [self addSubview:_sortButton];
        [self addSubview:divider];
        [self addSubview:_layoutButton];
        [NSLayoutConstraint activateConstraints:@[
            [_sortButton.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_sortButton.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_sortButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [divider.leadingAnchor constraintEqualToAnchor:_sortButton.trailingAnchor],
            [divider.widthAnchor constraintEqualToConstant:0.5],
            [divider.topAnchor constraintEqualToAnchor:self.topAnchor constant:7],
            [divider.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-7],
            [_layoutButton.leadingAnchor constraintEqualToAnchor:divider.trailingAnchor],
            [_layoutButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_layoutButton.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_layoutButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [self.heightAnchor constraintEqualToConstant:32]
        ]];
    }
    return self;
}
- (void)applySymbol:(NSString *)symbol
              value:(NSString *)value
           toButton:(UIButton *)button
              label:(NSString *)label
               hint:(NSString *)hint {
    UIButtonConfiguration *config = button.configuration;
    config.title = nil;
    config.image = [UIImage systemImageNamed:symbol];
    button.configuration = config;
    button.accessibilityLabel = label;
    button.accessibilityValue = LCLocalizedFormat(@"当前：%@", value ?: @"");
    button.accessibilityHint = hint;
}
- (void)setSortSymbol:(NSString *)symbol value:(NSString *)value {
    [self applySymbol:symbol value:value toButton:_sortButton
                label:LCLocalized(@"排序") hint:LCLocalized(@"打开排序选项")];
}
- (void)setLayoutSymbol:(NSString *)symbol value:(NSString *)value {
    [self applySymbol:symbol value:value toButton:_layoutButton
                label:LCLocalized(@"布局") hint:LCLocalized(@"打开布局选项")];
}
@end

/// Pill row with the sort/layout control pinned at the trailing end
/// (fixed, outside the scrolling pills) — replaces the separate
/// count + toolbar row on Installed/Sources (Hui 2026-12-17).
static UIView *LCUpdaterPillRowWithControl(UIScrollView *pillScrollView,
                                           LCUpdaterSortLayoutControl *control) {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:pillScrollView];
    [row addSubview:control];
    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintEqualToConstant:40],
        [pillScrollView.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [pillScrollView.topAnchor constraintEqualToAnchor:row.topAnchor],
        [pillScrollView.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [pillScrollView.trailingAnchor constraintEqualToAnchor:control.leadingAnchor constant:-8],
        [control.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-14],
        [control.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]
    ]];
    return row;
}


/// Scroll-linked collapsing top stack (Hui 2026-12-17): as the user
/// scrolls up past ~60pt the auxiliary rows (refresh-status line,
/// pill row / Downloads row, sort-layout control) shrink 1:1 with
/// the scroll delta and fade, like the iOS large title; scrolling
/// down regrows them. Content offset is compensated by the height
/// change so content stays finger-locked (no jump). On release the
/// stack snaps to the nearest state with a spring. Coordinated with
/// navigationItem.hidesSearchBarWhenScrolling + setContentScrollView:,
/// which collapse the search bar and large title natively.
/// Pull-to-refresh (negative offset) freezes the header; expansion
/// near the top happens only via snap on reaching the top, never
/// progressively, and offset compensation never runs there.
@interface LCUpdaterTopBarCollapser : NSObject
- (instancetype)initWithStack:(UIView *)stack hostView:(UIView *)hostView;
- (void)handleScrollView:(UIScrollView *)scrollView;
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                    willDecelerate:(BOOL)decelerate
                         velocity:(CGPoint)velocity;
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView;
- (void)expandAnimated:(BOOL)animated;
@end

@implementation LCUpdaterTopBarCollapser {
    __weak UIView *_stack;
    __weak UIView *_hostView;
    NSLayoutConstraint *_heightConstraint;
    __weak UIScrollView *_trackedScrollView;
    CGFloat _lastOffset;
    CGFloat _expandedHeight;
    CGFloat _currentHeight;
    BOOL _heightKnown;
    BOOL _adjustingOffset;
    BOOL _snapping;
}
- (instancetype)initWithStack:(UIView *)stack hostView:(UIView *)hostView {
    self = [super init];
    if (self) {
        _stack = stack;
        _hostView = hostView;
        stack.clipsToBounds = YES;
        _heightConstraint = [stack.heightAnchor constraintEqualToConstant:0];
    }
    return self;
}
- (CGFloat)measureExpandedHeight {
    CGFloat width = _stack.bounds.size.width;
    if (width < 1) {
        width = _hostView.bounds.size.width;
    }
    CGSize fitting = [_stack systemLayoutSizeFittingSize:CGSizeMake(width, 0)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    return MAX(fitting.height, 0);
}
- (CGFloat)progress {
    return _expandedHeight > 0
        ? 1 - _currentHeight / _expandedHeight : 0;
}
/// Applies a height change, compensating the scroll offset by the
/// same amount so on-screen content does not jump.
- (void)applyHeight:(CGFloat)height
         scrollView:(UIScrollView *)scrollView
         compensate:(BOOL)compensate {
    height = MIN(MAX(height, 0), _expandedHeight);
    CGFloat change = height - _currentHeight;
    if (fabs(change) < 0.01) {
        return;
    }
    _currentHeight = height;
    _heightConstraint.constant = height;
    _heightConstraint.active = YES;
    _stack.alpha = 1 - [self progress];
    _stack.userInteractionEnabled = [self progress] < 0.5;
    if (scrollView && compensate) {
        CGFloat minOffset = -scrollView.adjustedContentInset.top;
        CGFloat target = MAX(scrollView.contentOffset.y + change, minOffset);
        if (fabs(target - scrollView.contentOffset.y) > 0.01) {
            _adjustingOffset = YES;
            scrollView.contentOffset =
                CGPointMake(scrollView.contentOffset.x, target);
            _adjustingOffset = NO;
        }
    }
    if (scrollView) {
        _lastOffset = scrollView.contentOffset.y +
            scrollView.adjustedContentInset.top;
    }
    [_hostView layoutIfNeeded];
    if (height >= _expandedHeight - 0.01) {
        _heightConstraint.active = NO;
        _stack.alpha = 1;
        _stack.userInteractionEnabled = YES;
        [_hostView layoutIfNeeded];
    }
}
- (void)snapToHeight:(CGFloat)target scrollView:(UIScrollView *)scrollView {
    if (!_heightKnown || fabs(_currentHeight - target) < 0.01) {
        return;
    }
    _snapping = YES;
    CGFloat change = target - _currentHeight;
    // Compensating near the top fights pull-to-refresh and the
    // scroll view's own rubber-banding (ghosting on pull-down);
    // only compensate when snapped mid-scroll.
    CGFloat snapOffset = scrollView
        ? scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        : 0;
    BOOL compensate = scrollView && snapOffset > 60 &&
        !scrollView.refreshControl.isRefreshing;
    _currentHeight = target;
    _heightConstraint.constant = target;
    _heightConstraint.active = YES;
    void (^animations)(void) = ^{
        self->_stack.alpha = target <= 0.01 ? 0 : 1;
        if (compensate) {
            CGFloat minOffset = -scrollView.adjustedContentInset.top;
            CGFloat offset = MAX(scrollView.contentOffset.y + change,
                                 minOffset);
            self->_adjustingOffset = YES;
            scrollView.contentOffset =
                CGPointMake(scrollView.contentOffset.x, offset);
            self->_adjustingOffset = NO;
        }
        [self->_hostView layoutIfNeeded];
    };
    void (^completion)(BOOL) = ^(__unused BOOL finished) {
        self->_snapping = NO;
        self->_stack.userInteractionEnabled = target > 0.01;
        if (target >= self->_expandedHeight - 0.01) {
            self->_heightConstraint.active = NO;
            self->_stack.alpha = 1;
            [self->_hostView layoutIfNeeded];
        }
        if (scrollView) {
            self->_lastOffset = scrollView.contentOffset.y +
                scrollView.adjustedContentInset.top;
        }
    };
    if (@available(iOS 15.0, *)) {
        [UIView animateWithDuration:0.35 delay:0
            usingSpringWithDamping:0.9 initialSpringVelocity:0
            options:UIViewAnimationOptionCurveEaseOut |
                    UIViewAnimationOptionBeginFromCurrentState
            animations:animations completion:completion];
    } else {
        [UIView animateWithDuration:0.35 delay:0
            options:UIViewAnimationOptionCurveEaseOut |
                    UIViewAnimationOptionBeginFromCurrentState
            animations:animations completion:completion];
    }
}
- (void)expandAnimated:(BOOL)animated {
    if (!_heightKnown) {
        return;
    }
    if (_trackedScrollView) {
        _lastOffset = _trackedScrollView.contentOffset.y +
            _trackedScrollView.adjustedContentInset.top;
    }
    if (animated) {
        [self snapToHeight:_expandedHeight scrollView:_trackedScrollView];
    } else {
        [self applyHeight:_expandedHeight scrollView:nil compensate:NO];
    }
}
- (void)handleScrollView:(UIScrollView *)scrollView {
    if (_adjustingOffset || _snapping) {
        _lastOffset = scrollView.contentOffset.y +
            scrollView.adjustedContentInset.top;
        return;
    }
    CGFloat offset = scrollView.contentOffset.y +
        scrollView.adjustedContentInset.top;
    if (scrollView.refreshControl.isRefreshing || offset < 0) {
        // Pull-to-refresh territory: freeze header state. Progressive
        // expansion + offset compensation here fights the refresh
        // control and rubber-banding, causing ghosting on pull-down.
        _trackedScrollView = scrollView;
        _lastOffset = offset;
        return;
    }
    if (scrollView != _trackedScrollView) {
        _trackedScrollView = scrollView;
        _lastOffset = offset;
        if (offset <= 8) {
            [self expandAnimated:YES];
        }
        return;
    }
    if ([self progress] <= 0.001) {
        _expandedHeight = [self measureExpandedHeight];
        _currentHeight = _expandedHeight;
        _heightKnown = _expandedHeight > 0;
    }
    if (!_heightKnown) {
        _lastOffset = offset;
        return;
    }
    CGFloat maxOffset = scrollView.contentSize.height +
        scrollView.adjustedContentInset.bottom - scrollView.bounds.size.height;
    CGFloat delta = offset - _lastOffset;
    _lastOffset = offset;
    if (offset <= 8 || maxOffset <= 60) {
        if ([self progress] > 0.001) {
            [self snapToHeight:_expandedHeight scrollView:scrollView];
        }
        return;
    }
    if (delta > 0 && offset > 60 && _currentHeight > 0) {
        // Actively collapsing mid-scroll: compensate so content
        // stays finger-locked.
        [self applyHeight:_currentHeight - delta
               scrollView:scrollView compensate:YES];
    } else if (delta < 0 && offset > 60 &&
               _currentHeight < _expandedHeight) {
        // Progressive expansion only mid-scroll. At/near the top
        // (offset <= 60) expansion happens solely via the snap
        // above when the top is reached, with no compensation.
        [self applyHeight:_currentHeight - delta
               scrollView:scrollView compensate:YES];
    }
}
- (void)snapScrollView:(UIScrollView *)scrollView velocity:(CGPoint)velocity {
    if (!_heightKnown || scrollView.refreshControl.isRefreshing) {
        return;
    }
    CGFloat offset = scrollView.contentOffset.y +
        scrollView.adjustedContentInset.top;
    if (offset < 0) {
        return;
    }
    if (offset <= 8) {
        if ([self progress] > 0.001) {
            [self snapToHeight:_expandedHeight scrollView:scrollView];
        }
        return;
    }
    CGFloat progress = [self progress];
    if (progress <= 0.001 || progress >= 0.999) {
        return;
    }
    BOOL collapse = progress > 0.5;
    if (velocity.y < -500) {
        collapse = YES;
    } else if (velocity.y > 500) {
        collapse = NO;
    }
    [self snapToHeight:collapse ? 0 : _expandedHeight
            scrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                    willDecelerate:(BOOL)decelerate
                         velocity:(CGPoint)velocity {
    if (!decelerate) {
        [self snapScrollView:scrollView velocity:velocity];
    }
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self snapScrollView:scrollView velocity:CGPointZero];
}
@end

static NSString *LCUpdaterHostLocalizedString(NSString *key, NSString *fallback) {
    Class defaults = [NSUserDefaults class];
    SEL selector = NSSelectorFromString(@"lcMainBundle");
    if (![defaults respondsToSelector:selector]) {
        return fallback;
    }
    NSBundle *bundle = ((id (*)(id, SEL))objc_msgSend)(defaults, selector);
    if (![bundle isKindOfClass:[NSBundle class]]) {
        return fallback;
    }
    NSString *title = [bundle localizedStringForKey:key value:fallback table:nil];
    return title.length ? title : fallback;
}

static BOOL LCUpdaterHostTitleMatches(NSString *title, NSString *key, NSString *fallback) {
    if (!title.length) {
        return NO;
    }
    if ([title caseInsensitiveCompare:key] == NSOrderedSame ||
        [title caseInsensitiveCompare:fallback] == NSOrderedSame) {
        return YES;
    }
    NSString *localized = LCUpdaterHostLocalizedString(key, fallback);
    return localized.length > 0 && [title caseInsensitiveCompare:localized] == NSOrderedSame;
}

static BOOL LCUpdaterHostTitleIsAppList(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.appList.myApps", @"My Apps") ||
           LCUpdaterHostTitleMatches(title, @"lc.tabView.apps", @"Apps");
}

static BOOL LCUpdaterHostTitleIsSources(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.tabView.sources", @"Sources");
}

static NSString *LCUpdaterFirstNonEmptyString(NSString *first, NSString *second) {
    return first.length > 0 ? first : second;
}

static UITabBarController *LCUpdaterFindHostTabBarController(UIViewController *controller) {
    if (!controller) {
        return nil;
    }
    if ([controller isKindOfClass:[UITabBarController class]]) {
        return (UITabBarController *)controller;
    }
    for (UIViewController *child in controller.childViewControllers) {
        UITabBarController *found = LCUpdaterFindHostTabBarController(child);
        if (found) {
            return found;
        }
    }
    return nil;
}

static UIViewController *LCUpdaterFindSelectedHostingController(UIViewController *controller,
                                                                 BOOL *outPushedDetail) {
    if (!controller) {
        return nil;
    }
    if ([controller isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)controller).selectedViewController;
        return selected && selected != controller
            ? LCUpdaterFindSelectedHostingController(selected, outPushedDetail)
            : nil;
    }
    if ([controller isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)controller;
        if (nav.viewControllers.count > 1) {
            if (outPushedDetail) {
                *outPushedDetail = YES;
            }
            return nav.topViewController;
        }
        if (nav.viewControllers.count == 0) {
            return nil;
        }
        UIViewController *top = nav.topViewController;
        if (!top || top == controller) {
            return nil;
        }
        return LCUpdaterFindSelectedHostingController(top, outPushedDetail);
    }
    // SwiftUI may host its NavigationView inside a hosting controller rather
    // than making the navigation controller the tab's direct child. Descend
    // into an embedded navigation/tab controller before accepting a hosting
    // controller, so a pushed detail page cannot be mistaken for a root tab.
    for (UIViewController *child in controller.childViewControllers) {
        if ([child isKindOfClass:[UINavigationController class]] ||
            [child isKindOfClass:[UITabBarController class]]) {
            UIViewController *found = LCUpdaterFindSelectedHostingController(child, outPushedDetail);
            if (found) {
                return found;
            }
        }
    }
    if ([NSStringFromClass(controller.class) containsString:@"HostingController"]) {
        return controller;
    }
    for (UIViewController *child in controller.childViewControllers) {
        UIViewController *found = LCUpdaterFindSelectedHostingController(child, outPushedDetail);
        if (found) {
            return found;
        }
    }
    return nil;
}

static BOOL LCUpdaterControllerHasPresentedModal(UIViewController *controller) {
    for (UIViewController *current = controller; current; current = current.parentViewController) {
        if (current.presentedViewController) {
            return YES;
        }
    }
    return NO;
}

static LCUpdaterHostPageKind LCUpdaterClassifyHostPage(UIViewController *hosting,
                                                       UITabBarController *tabs) {
    if (!hosting) {
        return LCUpdaterHostPageKindOther;
    }
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    if (hosting.navigationItem.title.length) {
        [titles addObject:hosting.navigationItem.title];
    }
    for (UIViewController *current = hosting; current; current = current.parentViewController) {
        if ([current isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)current;
            NSString *topTitle = LCUpdaterFirstNonEmptyString(
                nav.navigationBar.topItem.title, nav.topViewController.navigationItem.title);
            if (topTitle.length) {
                [titles addObject:topTitle];
            }
        } else if ([current isKindOfClass:[UITabBarController class]]) {
            break;
        }
    }
    if (hosting.title.length) {
        [titles addObject:hosting.title];
    }
    for (NSString *title in titles) {
        if (LCUpdaterHostTitleIsSources(title)) {
            return LCUpdaterHostPageKindSources;
        }
        if (LCUpdaterHostTitleIsAppList(title)) {
            return LCUpdaterHostPageKindApps;
        }
    }
    if (tabs) {
        // Secondary identification: LiveContainer's SwiftUI TabView tag items.
        NSString *selectedTitle = LCUpdaterFirstNonEmptyString(
            tabs.tabBar.selectedItem.title, tabs.selectedViewController.tabBarItem.title);
        if (LCUpdaterHostTitleIsSources(selectedTitle)) {
            return LCUpdaterHostPageKindSources;
        }
        if (LCUpdaterHostTitleIsAppList(selectedTitle)) {
            return LCUpdaterHostPageKindApps;
        }
    }
    // Compatibility fallback: older LiveContainer builds did not always set
    // a navigation title on the Apps root, and pre-1.5.18 detection treated
    // an untitled hosting root as the Apps page. Only fall back when neither
    // the controller nor the selected tab exposes any title we could use, so
    // titled Sources/Settings/Tweaks pages never land here.
    BOOL hasControllerTitle = NO;
    for (NSString *title in titles) {
        if (title.length > 0) {
            hasControllerTitle = YES;
            break;
        }
    }
    NSString *selectedTabTitle = tabs
        ? LCUpdaterFirstNonEmptyString(
            tabs.tabBar.selectedItem.title, tabs.selectedViewController.tabBarItem.title)
        : nil;
    BOOL canUseUntitledAppsFallback = !tabs || tabs.selectedIndex == 0;
    if (!hasControllerTitle && selectedTabTitle.length == 0 && canUseUntitledAppsFallback) {
        return LCUpdaterHostPageKindApps;
    }
    return LCUpdaterHostPageKindOther;
}

static BOOL LCUpdaterHostHasSourcesTab(UITabBarController *tabs) {
    if (!tabs) {
        return NO;
    }
    for (UITabBarItem *item in tabs.tabBar.items) {
        if (LCUpdaterHostTitleIsSources(item.title)) {
            return YES;
        }
    }
    for (UIViewController *controller in tabs.viewControllers) {
        if (LCUpdaterHostTitleIsSources(controller.tabBarItem.title) ||
            LCUpdaterHostTitleIsSources(controller.navigationItem.title) ||
            LCUpdaterHostTitleIsSources(controller.title)) {
            return YES;
        }
        if ([controller isKindOfClass:[UINavigationController class]]) {
            for (UIViewController *item in ((UINavigationController *)controller).viewControllers) {
                if (LCUpdaterHostTitleIsSources(item.navigationItem.title) ||
                    LCUpdaterHostTitleIsSources(item.title)) {
                    return YES;
                }
            }
        }
        for (UIViewController *child in controller.childViewControllers) {
            if (LCUpdaterHostTitleIsSources(child.navigationItem.title) ||
                LCUpdaterHostTitleIsSources(child.tabBarItem.title)) {
                return YES;
            }
        }
    }
    return NO;
}

static LCUpdaterHostPageKind LCUpdaterCurrentHostPage(UIViewController * _Nullable * _Nullable outHosting,
                                                      UITabBarController * _Nullable * _Nullable outTabs) {
    if (outHosting) { *outHosting = nil; }
    if (outTabs) { *outTabs = nil; }
    if (!LCUpdaterIsHostUI()) {
        return LCUpdaterHostPageKindOther;
    }
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        return LCUpdaterHostPageKindOther;
    }
    UIWindow *host = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController || window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        host = window;
        if (window.isKeyWindow) {
            break;
        }
    }
    if (!host || host.rootViewController.presentedViewController) {
        return LCUpdaterHostPageKindOther;
    }
    UITabBarController *tabs = LCUpdaterFindHostTabBarController(host.rootViewController);
    BOOL pushedDetail = NO;
    UIViewController *hosting = LCUpdaterFindSelectedHostingController(
        tabs ?: host.rootViewController, &pushedDetail);
    if (!tabs && hosting.tabBarController) {
        tabs = hosting.tabBarController;
    }
    if (pushedDetail || !hosting || !hosting.isViewLoaded || !hosting.view.window || hosting.view.hidden ||
        LCUpdaterControllerHasPresentedModal(hosting)) {
        return LCUpdaterHostPageKindOther;
    }
    LCUpdaterHostPageKind kind = LCUpdaterClassifyHostPage(hosting, tabs);
    if (kind != LCUpdaterHostPageKindOther) {
        if (outHosting) { *outHosting = hosting; }
        if (outTabs) { *outTabs = tabs; }
    }
    return kind;
}

static BOOL LCUpdaterFloatingPageAllows(LCUpdaterHostPageKind page, BOOL sourcesAvailable) {
    if (!LCUpdaterFloatingButtonEnabled()) {
        return NO;
    }
    return LCUpdaterFloatingPageShouldShow(LCUpdaterFloatingPageModeGet(), page, sourcesAvailable);
}

static NSString *LCUpdaterFloatingPageModeLabel(LCUpdaterFloatingPageMode mode) {
    if (mode == LCUpdaterFloatingPageModeSourcesOnly) {
        return LCLocalized(@"仅「源」页");
    }
    if (mode == LCUpdaterFloatingPageModeBoth) {
        return LCLocalized(@"「App」和「源」页");
    }
    return LCLocalized(@"仅「App」页");
}

#pragma mark - Helpers

static const void *kLCVersionAssocKey = &kLCVersionAssocKey;

static NSString *LCFormatDate(NSDate *date) {
    if (!date) {
        return nil;
    }
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:LCUpdaterUsesEnglish() ? @"en_US" : @"zh_CN"];
        fmt.dateStyle = NSDateFormatterMediumStyle;
        fmt.timeStyle = NSDateFormatterNoStyle;
    });
    return [fmt stringFromDate:date];
}

static NSString *LCFormatSize(NSNumber *size) {
    if (!size) {
        return nil;
    }
    return [NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile];
}

static NSString *LCFormatDateTime(NSDate *date) {
    if (!date) { return nil; }
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:LCUpdaterUsesEnglish() ? @"en_US" : @"zh_CN"];
        fmt.dateStyle = NSDateFormatterMediumStyle;
        fmt.timeStyle = NSDateFormatterShortStyle;
    });
    return [fmt stringFromDate:date];
}

/// 1.5.1: exact refresh time with seconds — "11月30日 11:02:33" /
/// "Nov 30, 11:02:33 AM". LCFormatDate (date only) and LCFormatDateTime
/// (hours:minutes, no seconds) stay untouched for release dates.
static NSString *LCFormatRefreshDateTime(NSDate *date) {
    if (!date) { return nil; }
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSLocale *locale = [NSLocale localeWithLocaleIdentifier:LCUpdaterUsesEnglish() ? @"en_US" : @"zh_CN"];
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = locale;
        fmt.dateFormat = [NSDateFormatter dateFormatFromTemplate:@"MMM d HH:mm:ss" options:0 locale:locale];
    });
    return [fmt stringFromDate:date];
}

/// 1.5.1: relative elapsed time with minutes and seconds — "25秒前",
/// "3分12秒前", "2小时15分前", "3天前" / "25s ago", "3m 12s ago", ...
static NSString *LCFormatRelativeAgo(NSDate *date) {
    if (!date) { return nil; }
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:date];
    if (elapsed < 0) { elapsed = 0; }
    if (elapsed < 60) {
        return LCLocalizedFormat(@"%lu秒前", (unsigned long)elapsed);
    }
    if (elapsed < 3600) {
        NSUInteger minutes = (NSUInteger)(elapsed / 60);
        NSUInteger seconds = (NSUInteger)elapsed % 60;
        return LCLocalizedFormat(@"%lu分%lu秒前", (unsigned long)minutes, (unsigned long)seconds);
    }
    if (elapsed < 86400) {
        NSUInteger hours = (NSUInteger)(elapsed / 3600);
        NSUInteger minutes = ((NSUInteger)elapsed % 3600) / 60;
        return LCLocalizedFormat(@"%lu小时%lu分前", (unsigned long)hours, (unsigned long)minutes);
    }
    NSUInteger days = (NSUInteger)(elapsed / 86400);
    return LCLocalizedFormat(@"%lu天前", (unsigned long)days);
}

/// 1.5.1: "11月30日 11:02:33（3分12秒前）" — exact time first, relative second.
static NSString *LCFormatRefreshText(NSDate *date) {
    if (!date) { return nil; }
    NSString *exact = LCFormatRefreshDateTime(date);
    NSString *ago = LCFormatRelativeAgo(date);
    if (exact.length && ago.length) {
        return [NSString stringWithFormat:@"%@（%@）", exact, ago];
    }
    return exact ?: ago;
}

// Haptics: light impact for taps/drag-snaps, notification for completed work.
static void LCUpdaterLightHaptic(void) {
    if (@available(iOS 10.0, *)) {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [gen prepare];
        [gen impactOccurred];
    }
}
static void LCUpdaterNotifyHaptic(BOOL success) {
    if (@available(iOS 10.0, *)) {
        UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
        [gen prepare];
        [gen notificationOccurred:success ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
    }
}

// Release notes often open with a bare language/section label
// ("简体中文", "English", "## Changelog") that says nothing in an
// excerpt or at the top of a preview cell. Skip such leading lines.
static BOOL LCUpdaterNotesLineIsBareLabel(NSString *trimmed) {
    if (trimmed.length == 0) {
        return YES;
    }
    static NSSet<NSString *> *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels = [NSSet setWithArray:@[
            @"简体中文", @"繁體中文", @"繁体中文", @"中文", @"English",
            @"更新日志", @"更新日誌", @"Changelog", @"Change Log",
            @"Release Notes", @"What's New", @"Whats New", @"更新内容"
        ]];
    });
    NSString *bare = trimmed;
    while ([bare hasPrefix:@"#"]) {
        bare = [bare substringFromIndex:1];
    }
    bare = [bare stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    bare = [bare stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@":："]];
    return [labels containsObject:bare];
}

// First line of release notes, for list rows: no newlines, truncated.
static NSString *LCUpdaterFirstLineOfNotes(NSString *notes) {
    BOOL truncated = NO;
    NSString *text = LCUpdaterBoundedTextPrefix(notes, 1024, 80, @"…", &truncated);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) { return nil; }
    for (NSString *line in [text componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if (LCUpdaterNotesLineIsBareLabel(trimmed)) { continue; }
        return trimmed.length ? trimmed : nil;
    }
    return nil;
}

typedef NS_ENUM(NSInteger, LCPillStyle) {
    LCPillStylePrimary = 0,
    LCPillStyleSecondary,
    LCPillStyleNeutral
};

// Fixed sizes (v1.2.1, restored in 1.3.1): action pills are 68x30,
// type badges 54x20, "current" badges 40x20. Do not make these adaptive:
// the fixed column keeps rows aligned and matches the settled design.
static const CGFloat kActionPillWidth = 68.0;
static const CGFloat kActionPillHeight = 30.0;
static const CGFloat kActionPillRadius = 15.0;
static const CGFloat kTypeBadgeWidth = 54.0;
static const CGFloat kTypeBadgeHeight = 20.0;
static const CGFloat kCurrentBadgeWidth = 40.0;
static const CGFloat kCurrentBadgeHeight = 20.0;
static const CGFloat kAppIconSize = 48.0;
static const CGFloat kCellMargin = 16.0;
static const CGFloat kCellPaddingY = 12.0;
// 1.5.0: tighter vertical padding for app rows (LCUpdaterAppCell only);
// other cells keep kCellPaddingY.
static const CGFloat kAppCellPaddingY = 10.0;
static const CGFloat kIconTextGap = 12.0;
static const CGFloat kTextButtonGap = 10.0;
// Minimum details-column width on browse cards; the fixed 68x30 action
// pill sits beside it.
static const CGFloat kLCUpdaterCardDetailsMinimumWidth = 154.0;
static NSString * const LCUpdaterSnapshotDidRefreshNotification = @"LCUpdaterSnapshotDidRefresh";
static NSString * const LCUpdaterSourcesDidChangeNotification = @"LCUpdaterSourcesDidChange";

// Tweaks tab view controllers (defined below the tab-wiring function;
// declared up here so presentManager can reference them).
@interface LCUpdaterTweakSourceViewController : UITableViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item
                  presetKind:(nullable NSString *)kind
                   presetURL:(nullable NSString *)url
                  presetRepo:(nullable NSString *)repo;
/// Version of the tweak just imported from this source (1.5.14): recorded
/// on save so the first update check compares against it instead of
/// treating the unknown version as an update.
@property (nonatomic, copy, nullable) NSString *presetInstalledVersion;
@property (nonatomic, copy, nullable) void (^onSaved)(void);
/// Called when the editor is dismissed either way (1.5.15): the import
/// flow chains its restart prompt behind this, so cancelling the editor
/// does not swallow the prompt. 1.5.16: also fires when the sheet is
/// dismissed interactively (swipe down), via the presentation controller
/// delegate — that path used to skip every callback.
@property (nonatomic, copy, nullable) void (^onDismissed)(void);
@end

@interface LCUpdaterTweakManageViewController : UITableViewController
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item onChange:(void (^)(void))onChange;
- (void)refreshFromDisk;
@end

static NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source);
static UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item);
@interface LCUpdaterTweaksViewController : UITableViewController <UIDocumentPickerDelegate>
- (instancetype)initWithFolder:(nullable NSString *)relativeFolderPath;
@end

@class LCUpdaterAddSourceViewController;
@class LCUpdaterSourceDetailViewController;

static void LCUpdaterPresentAddSource(UIViewController *host);
static void LCUpdaterOpenSourceManagement(UITabBarController *tabs);
static void LCUpdaterOpenSourceDetail(UITabBarController *tabs, LCSourceStatus *status);
static LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status);
static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query);
static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query);
static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot *snapshot);
static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot *snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets);
static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus *status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map,
    NSString *key,
    NSString *fallbackName,
    NSURL *sourceURL,
    BOOL isGitHub,
    NSString *gitHubFullName);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForVersion(
    LCSourceVersion *version,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp *app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource *source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForVersionWithCurrentSources(LCSourceVersion *version);
static NSString *LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity *identity);

static UIFont *LCScaledFont(CGFloat size, UIFontWeight weight) {
    UIFont *font = [UIFont systemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:font];
}

static UIFont *LCScaledMono(CGFloat size, UIFontWeight weight) {
    UIFont *font = [UIFont monospacedDigitSystemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:font];
}

static NSAttributedString *LCVersionTransitionText(NSString *from, NSString *to, BOOL emphasizeNew) {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
    UIFont *font = LCScaledMono(13, UIFontWeightMedium);
    if (from.length) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:from attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor secondaryLabelColor]
        }]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  →  " attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor tertiaryLabelColor]
        }]];
    }
    if (to.length) {
        UIColor *color = emphasizeNew ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:to attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: color
        }]];
    }
    return text;
}

// 1.5.3: render Markdown release notes line by line. The 1.5.2 attempt
// fed the whole text to NSAttributedString -initWithMarkdownString:,
// but Apple's parser stores block structure (headings, lists,
// paragraph breaks) as presentationIntent attributes, which UITextView
// and UILabel do NOT render — headings came out at body size, lists
// lost their bullets, and blocks ran together. So block structure is
// handled here (## headings, -/* lists, 1. lists, blank lines) and
// only inline formatting (bold, italic, code, links) goes through the
// parser, with .inlineOnlyPreservingWhitespace so nothing is consumed.
// Returns nil for empty text, so callers fall back to plain text.
// maxFontSize caps heading sizes (the cell preview is 13pt; pass 0
// for no cap on the full page). textColor may be nil.
static NSAttributedString *LCMarkdownAttributedString(NSString *notes, CGFloat maxFontSize, UIColor *textColor) {
    NSString *text = [notes stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedStringMarkdownParsingOptions *options = [[NSAttributedStringMarkdownParsingOptions alloc] init];
    options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    BOOL firstLine = YES;
    BOOL previousBlank = NO;
    NSMutableArray<NSValue *> *headingRanges = [NSMutableArray array];
    for (NSString *rawLine in lines) {
        NSString *line = rawLine;
        NSString *trimmedLine = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        // Preview cells: drop a leading bare language/section label
        // ("简体中文") and collapse runs of blank lines (1.5.21).
        if (firstLine && maxFontSize > 0 &&
            LCUpdaterNotesLineIsBareLabel(trimmedLine)) {
            continue;
        }
        if (trimmedLine.length == 0) {
            // Blank lines never render as empty paragraphs (they caused
            // the huge gaps in expanded notes); paragraphSpacing and
            // heading spacingBefore below provide the separation.
            previousBlank = YES;
            continue;
        }
        BOOL afterBlank = previousBlank;
        previousBlank = NO;
        CGFloat headingSize = 0;
        UIFontTextStyle headingStyle = UIFontTextStyleHeadline;
        BOOL isListItem = NO;
        // Heading: ^#{1,6} + space. Strip the markers, keep the text.
        NSUInteger hashes = 0;
        while (hashes < line.length && [line characterAtIndex:hashes] == '#') { hashes++; }
        if (hashes >= 1 && hashes <= 6 && hashes < line.length && [line characterAtIndex:hashes] == ' ') {
            if (hashes == 1) { headingSize = 17; headingStyle = UIFontTextStyleHeadline; }
            else if (hashes == 2) { headingSize = 16; headingStyle = UIFontTextStyleHeadline; }
            else { headingSize = 15; headingStyle = UIFontTextStyleHeadline; }
            line = [line substringFromIndex:hashes + 1];
        } else if ([line hasPrefix:@"- "] || [line hasPrefix:@"* "]) {
            // Unordered list: literal bullet; wrapped lines align under
            // the text via the paragraph indent below.
            isListItem = YES;
            line = [@"• " stringByAppendingString:[line substringFromIndex:2]];
        } else {
            // Ordered list: ^digits + ". " — keep the number as-is.
            NSUInteger i = 0;
            while (i < line.length && [line characterAtIndex:i] >= '0' && [line characterAtIndex:i] <= '9') { i++; }
            if (i > 0 && i + 1 < line.length && [line characterAtIndex:i] == '.' && [line characterAtIndex:i + 1] == ' ') {
                isListItem = YES;
            }
        }
        // Inline formatting only (bold, italic, code, links).
        NSError *error = nil;
        NSAttributedString *parsed = [[NSAttributedString alloc] initWithMarkdownString:line options:options baseURL:nil error:&error];
        NSMutableAttributedString *lineAttr;
        if (parsed && parsed.length > 0) {
            lineAttr = [parsed mutableCopy];
        } else {
            lineAttr = [[NSMutableAttributedString alloc] initWithString:line];
        }
        if (!firstLine) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
        }
        firstLine = NO;
        NSUInteger lineStart = out.length;
        [out appendAttributedString:lineAttr];
        NSRange lineRange = NSMakeRange(lineStart, out.length - lineStart);
        if (lineRange.length == 0) {
            continue;
        }
        if (headingSize > 0) {
            // Preview: headings one step above body and bold, instead
            // of being capped down to body size (1.5.21).
            CGFloat size = maxFontSize > 0 ? maxFontSize + 1 : headingSize;
            UIFont *headingFont = [[UIFontMetrics metricsForTextStyle:headingStyle] scaledFontForFont:[UIFont systemFontOfSize:size weight:UIFontWeightSemibold]];
            [out addAttribute:NSFontAttributeName value:headingFont range:lineRange];
            [headingRanges addObject:[NSValue valueWithRange:lineRange]];
        } else {
            // Resize each inline run to the preview size, preserving
            // bold/italic/code traits from the Markdown parser; runs
            // without a font get the regular preview font.
            CGFloat bodySize = maxFontSize > 0 ? maxFontSize : 14.0;
            CGFloat target = LCScaledFont(bodySize, UIFontWeightRegular).pointSize;
            NSMutableArray<NSDictionary *> *runs = [NSMutableArray array];
            [out enumerateAttribute:NSFontAttributeName inRange:lineRange options:0
                         usingBlock:^(id value, NSRange range, BOOL *stop) {
                [runs addObject:@{ @"range": [NSValue valueWithRange:range],
                                   @"font": value ?: [NSNull null] }];
            }];
            for (NSDictionary *run in runs) {
                NSRange range = [run[@"range"] rangeValue];
                id value = run[@"font"];
                UIFont *font = nil;
                if ([value isKindOfClass:[UIFont class]]) {
                    font = [UIFont fontWithDescriptor:
                        [((UIFont *)value).fontDescriptor fontDescriptorWithSize:target]
                                                 size:target];
                }
                [out addAttribute:NSFontAttributeName
                            value:font ?: LCScaledFont(bodySize, UIFontWeightRegular)
                            range:range];
            }
        }
        NSMutableParagraphStyle *paragraphStyle = [[NSMutableParagraphStyle alloc] init];
        paragraphStyle.lineSpacing = 3.0;
        paragraphStyle.paragraphSpacing = headingSize > 0 ? 4.0 : 6.0;
        if (headingSize > 0 && afterBlank) {
            paragraphStyle.paragraphSpacingBefore = 12.0;
        }
        if (isListItem) {
            paragraphStyle.firstLineHeadIndent = 0;
            paragraphStyle.headIndent = 16;
        }
        [out addAttribute:NSParagraphStyleAttributeName value:paragraphStyle range:lineRange];
    }
    NSRange full = NSMakeRange(0, out.length);
    if (full.length == 0) {
        return nil;
    }
    // No post-hoc size cap: preview body/heading sizes are set
    // explicitly above (scaled, so Dynamic Type still applies).
    if (textColor) {
        [out addAttribute:NSForegroundColorAttributeName value:textColor range:full];
    }
    for (NSValue *value in headingRanges) {
        [out addAttribute:NSForegroundColorAttributeName
                    value:[UIColor labelColor] range:value.rangeValue];
    }
    return out;
}

static NSAttributedString *LCNotesAttributedString(NSString *notes) {
    NSString *text = LCUpdaterBoundedTextPrefix(notes, 2048, 480, @"…", NULL);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedString *parsed = LCMarkdownAttributedString(text, 14.0, [UIColor labelColor]);
    if (parsed) {
        return parsed;
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.lineBreakMode = NSLineBreakByWordWrapping;
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: LCScaledFont(14, UIFontWeightRegular),
        NSForegroundColorAttributeName: [UIColor labelColor],
        NSParagraphStyleAttributeName: style
    }];
}

// 1.5.20: full app description for the version page's 简介 section. Unlike
// release notes (a 480-char preview in 13pt secondary), the description is
// where users read the whole introduction, so it renders untruncated at
// the cell's own 14pt primary styling. The generous cap is only a safety
// valve against pathological source metadata.
static NSAttributedString *LCDescriptionAttributedString(NSString *description) {
    NSString *text = LCUpdaterBoundedTextPrefix(description, 30000, 20000, @"…", NULL);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedString *parsed = LCMarkdownAttributedString(text, 14.0, [UIColor labelColor]);
    if (parsed) {
        return parsed;
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.lineBreakMode = NSLineBreakByWordWrapping;
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: LCScaledFont(14, UIFontWeightRegular),
        NSForegroundColorAttributeName: [UIColor labelColor],
        NSParagraphStyleAttributeName: style
    }];
}

@interface LCUpdaterActionButton : UIButton
@end
@implementation LCUpdaterActionButton
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.alpha = highlighted ? 0.72 : 1.0;
        self.transform = highlighted ? CGAffineTransformMakeScale(0.96, 0.96) : CGAffineTransformIdentity;
    } completion:nil];
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraY = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    CGRect area = CGRectInset(self.bounds, -6.0, -extraY);
    return CGRectContainsPoint(area, point);
}
@end

static void LCStylePillButton(UIButton *button, NSString *title, LCPillStyle style) {
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitle:title forState:UIControlStateHighlighted];
    button.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    // Fixed 68x30 pills (Hui's settled design): one line, shrink-to-fit.
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.layer.cornerRadius = kActionPillRadius;
    button.clipsToBounds = YES;
    if (style == LCPillStylePrimary) {
        button.backgroundColor = [UIColor systemBlueColor];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
    } else if (style == LCPillStyleSecondary) {
        button.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.14];
        [button setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor systemBlueColor] forState:UIControlStateHighlighted];
    } else {
        button.backgroundColor = [UIColor tertiarySystemFillColor];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateHighlighted];
    }
}

static void LCActivateFixedSize(UIView *view, CGFloat width, CGFloat height) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [view.widthAnchor constraintEqualToConstant:width],
        [view.heightAnchor constraintEqualToConstant:height]
    ]];
}

static UIButton *LCMakeSizedPill(NSString *title, LCPillStyle style, CGFloat width, CGFloat height, CGFloat radius) {
    UIButton *button = [LCUpdaterActionButton buttonWithType:UIButtonTypeCustom];
    LCStylePillButton(button, title, style);
    button.layer.cornerRadius = radius;
    // Fixed size; contentEdgeInsets is not used (deprecated in iOS 15).
    LCActivateFixedSize(button, width, height);
    return button;
}

static UIButton *LCMakePillButton(NSString *title, LCPillStyle style) {
    return LCMakeSizedPill(title, style, kActionPillWidth, kActionPillHeight, kActionPillRadius);
}

static UIButton *LCMakeCTAButton(NSString *title) {
    return LCMakeSizedPill(title, LCPillStylePrimary, 132.0, 36.0, 18.0);
}

static UIColor *LCTypeBadgeTint(BOOL github) {
    if (github) {
        return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
                return [UIColor colorWithRed:0.55 green:0.76 blue:0.74 alpha:1.0];
            }
            return [UIColor colorWithRed:0.16 green:0.47 blue:0.50 alpha:1.0];
        }];
    }
    return [UIColor systemIndigoColor];
}

static void LCStyleTypeBadge(UILabel *badge, BOOL github) {
    badge.text = github ? @"GitHub" : @"JSON";
    badge.font = LCScaledFont(11, UIFontWeightSemibold);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontForContentSizeCategory = YES;
    badge.layer.cornerRadius = 6.0;
    badge.clipsToBounds = YES;
    UIColor *tint = LCTypeBadgeTint(github);
    badge.textColor = tint;
    badge.backgroundColor = [tint colorWithAlphaComponent:0.14];
}

static void LCStyleCurrentBadge(UILabel *badge) {
    badge.text = LCLocalized(@"当前");
    badge.font = LCScaledFont(11, UIFontWeightSemibold);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontForContentSizeCategory = YES;
    badge.textColor = [UIColor systemGreenColor];
    badge.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.14];
    badge.layer.cornerRadius = 10.0;
    badge.clipsToBounds = YES;
}

static UIBarButtonItem *LCSymbolBarItem(NSString *symbol, NSString *fallbackTitle, id target, SEL action) {
    UIImage *image = [UIImage systemImageNamed:symbol];
    UIBarButtonItem *item = image
        ? [[UIBarButtonItem alloc] initWithImage:image style:UIBarButtonItemStylePlain target:target action:action]
        : [[UIBarButtonItem alloc] initWithTitle:fallbackTitle style:UIBarButtonItemStylePlain target:target action:action];
    item.accessibilityLabel = fallbackTitle;
    return item;
}

// Alert name lists: cap at 5 lines so a long failure list cannot push
// the buttons off screen under iOS 26's oversized alert buttons.
static NSString *LCUpdaterTruncatedNameList(NSArray<NSString *> *names) {
    if (names.count <= 5) {
        return [names componentsJoinedByString:@"\n"];
    }
    NSMutableArray<NSString *> *lines =
        [[names subarrayWithRange:NSMakeRange(0, 5)] mutableCopy];
    [lines addObject:LCLocalizedFormat(@"等 %lu 个…", (unsigned long)(names.count - 5))];
    return [lines componentsJoinedByString:@"\n"];
}

static UIImage *LCFallbackAppIcon(void) {
    UIImage *image = [UIImage systemImageNamed:@"app.fill"];
    if (!image) {
        image = [UIImage systemImageNamed:@"square.dashed"];
    }
    return image;
}

static void LCApplyIconBorder(UIImageView *view) {
    view.layer.borderWidth = 0.5;
    view.layer.borderColor = [UIColor separatorColor].CGColor;
}

static UIImageView *LCMakeAppIconView(void) {
    UIImageView *view = [[UIImageView alloc] init];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.layer.cornerRadius = 11.0;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.clipsToBounds = YES;
    view.contentMode = UIViewContentModeScaleAspectFill;
    view.backgroundColor = [UIColor tertiarySystemFillColor];
    LCApplyIconBorder(view);
    return view;
}

static void LCApplyIcon(UIImageView *view, UIImage *icon) {
    if (icon) {
        view.image = icon;
        view.tintColor = nil;
        view.contentMode = UIViewContentModeScaleAspectFill;
        view.backgroundColor = [UIColor tertiarySystemFillColor];
    } else {
        view.image = LCFallbackAppIcon();
        view.tintColor = [UIColor tertiaryLabelColor];
        view.contentMode = UIViewContentModeScaleAspectFit;
        view.backgroundColor = [UIColor tertiarySystemFillColor];
    }
    LCApplyIconBorder(view);
}

#pragma mark - Remote icon cache

@interface LCUpdaterIconLoader : NSObject
+ (instancetype)sharedLoader;
- (void)loadIconURL:(NSURL *)url completion:(void (^)(UIImage * _Nullable image))completion;
@end

@implementation LCUpdaterIconLoader {
    NSCache<NSString *, UIImage *> *_memory;
    NSURLSession *_session;
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, NSMutableArray *> *_pending;
    NSString *_diskDirectory;
}

+ (instancetype)sharedLoader {
    static LCUpdaterIconLoader *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterIconLoader alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _memory = [[NSCache alloc] init];
        _memory.countLimit = 200;
        _pending = [NSMutableDictionary dictionary];
        _queue = dispatch_queue_create("com.lcappupdater.icons", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 15;
        config.timeoutIntervalForResource = 30;
        _session = [NSURLSession sessionWithConfiguration:config];
        NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        NSString *directory = [[caches URLByAppendingPathComponent:@"LCAppUpdater" isDirectory:YES] URLByAppendingPathComponent:@"icons" isDirectory:YES].path;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        _diskDirectory = directory;
    }
    return self;
}

- (NSString *)diskPathForKey:(NSString *)key {
    return [_diskDirectory stringByAppendingPathComponent:[LCSHA256Hex(key) stringByAppendingString:@".img"]];
}

- (void)deliverImage:(UIImage *)image toBlocks:(NSArray *)blocks {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^block)(UIImage *) in blocks) {
            block(image);
        }
    });
}

- (void)resolveURL:(NSURL *)url key:(NSString *)key data:(NSData *)data error:(NSError *)error {
    UIImage *image = nil;
    if (!error && data.length > 0 && data.length <= 5 * 1024 * 1024) {
        image = [UIImage imageWithData:data];
        if (image) {
            [_memory setObject:image forKey:key];
            [data writeToFile:[self diskPathForKey:key] atomically:YES];
        }
    }
    dispatch_async(_queue, ^{
        NSArray *blocks = [self->_pending[key] copy];
        [self->_pending removeObjectForKey:key];
        [self deliverImage:image toBlocks:blocks ?: @[]];
    });
}

- (void)loadIconURL:(NSURL *)url completion:(void (^)(UIImage *))completion {
    if (![url isKindOfClass:[NSURL class]] || url.absoluteString.length == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil);
            });
        }
        return;
    }
    NSString *key = url.absoluteString;
    dispatch_async(_queue, ^{
        UIImage *cached = [self->_memory objectForKey:key];
        if (cached) {
            [self deliverImage:cached toBlocks:completion ? @[completion] : @[]];
            return;
        }
        NSData *diskData = [NSData dataWithContentsOfFile:[self diskPathForKey:key]];
        if (diskData.length) {
            UIImage *diskImage = [UIImage imageWithData:diskData];
            if (diskImage) {
                [self->_memory setObject:diskImage forKey:key];
                [self deliverImage:diskImage toBlocks:completion ? @[completion] : @[]];
                return;
            }
        }
        NSMutableArray *waiters = self->_pending[key];
        if (waiters) {
            if (completion) {
                [waiters addObject:[completion copy]];
            }
            return;
        }
        waiters = [NSMutableArray array];
        if (completion) {
            [waiters addObject:[completion copy]];
        }
        self->_pending[key] = waiters;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.timeoutInterval = 15;
        [request setValue:@"LCAppUpdater/1.0 (LiveContainer; iOS)" forHTTPHeaderField:@"User-Agent"];
        NSURLSessionDataTask *task = [self->_session dataTaskWithRequest:request completionHandler:^(NSData *data, __unused NSURLResponse *response, NSError *error) {
            [self resolveURL:url key:key data:data error:error];
        }];
        [task resume];
    });
}

@end

static void LCDismissAndInstall(UIViewController *from, NSURL *url) {
    if (!url) {
        return;
    }
    UIViewController *modal = from;
    while (modal.presentingViewController) {
        UIViewController *presenter = modal.presentingViewController;
        if (!presenter.presentingViewController) {
            break;
        }
        modal = presenter;
    }
    UIViewController *toDismiss = modal.presentingViewController ? modal : from;
    [[LCUpdaterUI sharedUI] noteInstallHandoff];
    [toDismiss dismissViewControllerAnimated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LCUpdaterService sharedService] triggerInstallOfURL:url preferURLScheme:YES];
        });
    }];
}

/// Redesigned install-confirmation sheet shared by app installs,
/// tweak updates and plugin self-update: icon + name/source header,
/// old -> new version chips,
/// meta line, notes card, footnote, Cancel/Confirm buttons. Medium
/// detent with grabber. onCancel fires on Cancel tap and on swipe-down
/// dismissal (tweak pin release depends on it); onConfirm fires after
/// dismissal so callers can present progress / hand off.
@interface LCUpdaterConfirmInstallViewController : UIViewController <UIAdaptivePresentationControllerDelegate>
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *fromVersion;
@property (nonatomic, copy, nullable) NSString *toVersion;
@property (nonatomic, copy, nullable) NSString *metaLine;
@property (nonatomic, strong, nullable) NSAttributedString *notesText;
@property (nonatomic, copy, nullable) NSString *footnote;
@property (nonatomic, copy) NSString *confirmTitle;
@property (nonatomic, strong, nullable) UIImage *iconImage;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, copy, nullable) NSString *placeholderSymbol;
@property (nonatomic, copy, nullable) void (^onConfirm)(void);
@property (nonatomic, copy, nullable) void (^onCancel)(void);
@end

@implementation LCUpdaterConfirmInstallViewController {
    BOOL _resolved;
    UITextView *_notesView;
    NSLayoutConstraint *_notesHeight;
}
- (UIView *)versionChip:(NSString *)text highlighted:(BOOL)highlighted {
    UIView *chip = [[UIView alloc] init];
    chip.translatesAutoresizingMaskIntoConstraints = NO;
    chip.backgroundColor = highlighted
        ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.14]
        : [UIColor tertiarySystemFillColor];
    chip.layer.cornerRadius = 14;
    chip.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = LCScaledMono(13, UIFontWeightSemibold);
    label.textColor = highlighted ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.adjustsFontForContentSizeCategory = YES;
    label.text = text;
    [chip addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:12],
        [label.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-12],
        [label.topAnchor constraintEqualToAnchor:chip.topAnchor constant:6],
        [label.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-6],
        [chip.heightAnchor constraintGreaterThanOrEqualToConstant:28]
    ]];
    chip.isAccessibilityElement = YES;
    chip.accessibilityLabel = text;
    return chip;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.presentationController.delegate = self;

    UIImageView *icon = LCMakeAppIconView();
    icon.layer.cornerRadius = 12;
    if (self.placeholderSymbol.length) {
        icon.image = [UIImage systemImageNamed:self.placeholderSymbol
                             withConfiguration:[UIImageSymbolConfiguration
                                 configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
        icon.tintColor = [UIColor systemBlueColor];
        icon.contentMode = UIViewContentModeCenter;
        icon.backgroundColor = [UIColor tertiarySystemFillColor];
        LCApplyIconBorder(icon);
    } else if (self.iconImage) {
        LCApplyIcon(icon, self.iconImage);
    } else {
        LCApplyIcon(icon, nil);
        if (self.iconURL.absoluteString.length) {
            __weak UIImageView *weakIcon = icon;
            [[LCUpdaterIconLoader sharedLoader] loadIconURL:self.iconURL
                                                 completion:^(UIImage *image) {
                if (image) {
                    LCApplyIcon(weakIcon, image);
                }
            }];
        }
    }
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(17, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = self.appName;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *subtitle = [[UILabel alloc] init];
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    subtitle.font = LCScaledFont(13, UIFontWeightRegular);
    subtitle.textColor = [UIColor secondaryLabelColor];
    subtitle.numberOfLines = 1;
    subtitle.lineBreakMode = NSLineBreakByTruncatingTail;
    subtitle.adjustsFontForContentSizeCategory = YES;
    subtitle.text = self.subtitle;
    subtitle.hidden = self.subtitle.length == 0;
    UIStackView *titleStack = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle]];
    titleStack.axis = UILayoutConstraintAxisVertical;
    titleStack.spacing = 2;
    titleStack.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *header = [[UIView alloc] init];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:icon];
    [header addSubview:titleStack];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:header.topAnchor],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:header.bottomAnchor],
        [titleStack.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [titleStack.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [titleStack.topAnchor constraintEqualToAnchor:header.topAnchor],
        [titleStack.bottomAnchor constraintEqualToAnchor:header.bottomAnchor],
        [header.heightAnchor constraintGreaterThanOrEqualToConstant:48]
    ]];

    NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObject:header];
    if (self.toVersion.length || self.fromVersion.length) {
        NSMutableArray<UIView *> *chipViews = [NSMutableArray array];
        if (self.fromVersion.length) {
            [chipViews addObject:[self versionChip:self.fromVersion highlighted:NO]];
            UIImageView *arrow = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"arrow.right"
                        withConfiguration:[UIImageSymbolConfiguration
                            configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
            arrow.tintColor = [UIColor tertiaryLabelColor];
            arrow.contentMode = UIViewContentModeScaleAspectFit;
            arrow.translatesAutoresizingMaskIntoConstraints = NO;
            [arrow.widthAnchor constraintEqualToConstant:16].active = YES;
            [chipViews addObject:arrow];
        }
        if (self.toVersion.length) {
            [chipViews addObject:[self versionChip:self.toVersion highlighted:YES]];
        }
        UIStackView *chips = [[UIStackView alloc] initWithArrangedSubviews:chipViews];
        chips.axis = UILayoutConstraintAxisHorizontal;
        chips.spacing = 8;
        chips.alignment = UIStackViewAlignmentCenter;
        chips.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *chipRow = [[UIView alloc] init];
        chipRow.translatesAutoresizingMaskIntoConstraints = NO;
        [chipRow addSubview:chips];
        NSMutableArray<NSLayoutConstraint *> *chipConstraints = [NSMutableArray arrayWithArray:@[
            [chips.leadingAnchor constraintEqualToAnchor:chipRow.leadingAnchor],
            [chips.topAnchor constraintEqualToAnchor:chipRow.topAnchor],
            [chips.bottomAnchor constraintEqualToAnchor:chipRow.bottomAnchor]
        ]];
        if (self.metaLine.length) {
            UILabel *meta = [[UILabel alloc] init];
            meta.translatesAutoresizingMaskIntoConstraints = NO;
            meta.font = LCScaledFont(13, UIFontWeightRegular);
            meta.textColor = [UIColor secondaryLabelColor];
            meta.numberOfLines = 1;
            meta.lineBreakMode = NSLineBreakByTruncatingTail;
            meta.adjustsFontForContentSizeCategory = YES;
            meta.text = self.metaLine;
            [meta setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                  forAxis:UILayoutConstraintAxisHorizontal];
            [chipRow addSubview:meta];
            [chipConstraints addObjectsFromArray:@[
                [meta.leadingAnchor constraintGreaterThanOrEqualToAnchor:chips.trailingAnchor constant:12],
                [meta.trailingAnchor constraintEqualToAnchor:chipRow.trailingAnchor],
                [meta.centerYAnchor constraintEqualToAnchor:chipRow.centerYAnchor]
            ]];
        } else {
            [chipConstraints addObject:
                [chips.trailingAnchor constraintLessThanOrEqualToAnchor:chipRow.trailingAnchor]];
        }
        [NSLayoutConstraint activateConstraints:chipConstraints];
        [rows addObject:chipRow];
    } else if (self.metaLine.length) {
        UILabel *meta = [[UILabel alloc] init];
        meta.translatesAutoresizingMaskIntoConstraints = NO;
        meta.font = LCScaledFont(13, UIFontWeightRegular);
        meta.textColor = [UIColor secondaryLabelColor];
        meta.numberOfLines = 0;
        meta.adjustsFontForContentSizeCategory = YES;
        meta.text = self.metaLine;
        [rows addObject:meta];
    }
    UITextView *notes = nil;
    if (self.notesText.length) {
        notes = [[UITextView alloc] init];
        notes.translatesAutoresizingMaskIntoConstraints = NO;
        notes.editable = NO;
        notes.selectable = YES;
        notes.backgroundColor = [UIColor secondarySystemBackgroundColor];
        notes.layer.cornerRadius = 14;
        notes.layer.cornerCurve = kCACornerCurveContinuous;
        notes.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
        notes.attributedText = self.notesText;
        notes.accessibilityLabel = LCLocalized(@"更新说明");
        _notesView = notes;
        [rows addObject:notes];
    }
    if (self.footnote.length) {
        UILabel *footnote = [[UILabel alloc] init];
        footnote.translatesAutoresizingMaskIntoConstraints = NO;
        footnote.font = LCScaledFont(12, UIFontWeightRegular);
        footnote.textColor = [UIColor secondaryLabelColor];
        footnote.numberOfLines = 0;
        footnote.adjustsFontForContentSizeCategory = YES;
        footnote.text = self.footnote;
        [rows addObject:footnote];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    // Only the notes card may stretch if the detent is taller than the
    // content; every other row hugs its intrinsic height (the header
    // stretching was the huge empty gap in beta.6).
    for (UIView *row in rows) {
        [row setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisVertical];
    }
    if (_notesView) {
        [_notesView setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisVertical];
        [_notesView setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                    forAxis:UILayoutConstraintAxisVertical];
    }
    [self.view addSubview:stack];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *cancelConfig = [UIButtonConfiguration grayButtonConfiguration];
    cancelConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cancelConfig.background.cornerRadius = 14;
    cancelConfig.title = LCLocalized(@"取消");
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(@"取消");
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *confirm = [UIButton buttonWithType:UIButtonTypeSystem];
    confirm.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *confirmConfig = [UIButtonConfiguration filledButtonConfiguration];
    confirmConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    confirmConfig.background.cornerRadius = 14;
    confirmConfig.title = self.confirmTitle;
    confirm.configuration = confirmConfig;
    confirm.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    confirm.accessibilityLabel = self.confirmTitle;
    [confirm addTarget:self action:@selector(confirmTapped) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[cancel, confirm]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 12;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:buttons];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [buttons.heightAnchor constraintEqualToConstant:50],
        [stack.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-14]
    ]];
    if (notes) {
        _notesHeight = [notes.heightAnchor constraintEqualToConstant:64];
        [constraints addObject:_notesHeight];
    }
    [NSLayoutConstraint activateConstraints:constraints];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) {
        return;
    }
    if (_notesView && _notesHeight) {
        CGFloat fitting = [_notesView sizeThatFits:
            CGSizeMake(width - 40, CGFLOAT_MAX)].height;
        CGFloat height = MIN(MAX(ceil(fitting), 44), 180);
        _notesView.scrollEnabled = fitting > 180;
        if (fabs(_notesHeight.constant - height) > 0.5) {
            _notesHeight.constant = height;
            [self.view layoutIfNeeded];
        }
    }
    CGSize fitting = [self.view systemLayoutSizeFittingSize:
        CGSizeMake(width, UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired
        verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    // +12 for the grabber/safe-area the unpresented view doesn't have.
    CGFloat total = ceil(fitting.height) + 12;
    if (fabs(self.preferredContentSize.height - total) > 1) {
        self.preferredContentSize = CGSizeMake(width, total);
    }
}
- (void)resolveWithConfirm:(BOOL)confirm {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = confirm ? self.onConfirm : self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (confirm) {
        LCUpdaterLightHaptic();
    }
    // Dismiss first: callers present download progress / hand off to
    // LiveContainer from the host once confirmation returns.
    [self dismissViewControllerAnimated:YES completion:^{
        if (block) { block(); }
    }];
}
- (void)cancelTapped {
    [self resolveWithConfirm:NO];
}
- (void)confirmTapped {
    [self resolveWithConfirm:YES];
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    // Swipe-down counts as cancel (e.g. tweak pin release).
    if (_resolved) {
        return;
    }
    _resolved = YES;
    void (^block)(void) = self.onCancel;
    self.onConfirm = nil;
    self.onCancel = nil;
    if (block) { block(); }
}
@end

/// Notes excerpt for the confirm sheet: drop leading bare labels
/// ("简体中文" heading), cap at 14pt. Nil when nothing meaningful.
static NSAttributedString *LCUpdaterConfirmNotesText(NSString *rawNotes) {
    NSString *notes = LCUpdaterBoundedTextPrefix(rawNotes, 8192, 2000, @"…", NULL);
    if (notes.length == 0) {
        return nil;
    }
    NSMutableArray<NSString *> *keptLines = [NSMutableArray array];
    for (NSString *line in [notes componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        if (keptLines.count == 0 && LCUpdaterNotesLineIsBareLabel(trimmed)) {
            continue;
        }
        [keptLines addObject:line];
    }
    notes = [keptLines componentsJoinedByString:@"\n"];
    NSAttributedString *rendered =
        LCMarkdownAttributedString(notes, 14.0, [UIColor labelColor]);
    return rendered.length > 3 ? rendered : nil;
}

static void LCUpdaterPresentConfirmSheet(UIViewController *host,
                                         LCUpdaterConfirmInstallViewController *sheet) {
    if (!host || !sheet) {
        return;
    }
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    // Content-sized sheet: measure at host width, then a custom detent
    // of exactly that height (capped by the system maximum).
    CGFloat width = CGRectGetWidth(host.view.bounds);
    if (width > 0) {
        sheet.view.frame = CGRectMake(0, 0, width, 600);
        [sheet.view layoutIfNeeded];
    }
    if (sheet.sheetPresentationController) {
        CGFloat height = sheet.preferredContentSize.height;
        if (@available(iOS 16.0, *) && height > 0) {
            UISheetPresentationControllerDetent *detent =
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterConfirmFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        return MIN(height, context.maximumDetentValue);
                    }];
            sheet.sheetPresentationController.detents = @[detent];
        } else {
            sheet.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        sheet.sheetPresentationController.prefersGrabberVisible = YES;
    }
    [host presentViewController:sheet animated:YES completion:nil];
}

// Pre-install confirmation for apps: name/source header, version
// chips, size/date meta, notes excerpt. Nothing installs without
// this tap; the handoff itself is unchanged.
static void LCUpdaterConfirmInstall(UIViewController *host,
                                    NSString *appName,
                                    NSString *fromVersion,
                                    NSString *toVersion,
                                    LCSourceVersion *version,
                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
                                    NSString *confirmTitle,
                                    NSURL * _Nullable iconURL,
                                    UIImage * _Nullable iconImage,
                                    void (^onConfirm)(void)) {
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(version.size);
    if (size.length) { [meta addObject:size]; }
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) { [meta addObject:date]; }
    LCUpdaterConfirmInstallViewController *sheet =
        [[LCUpdaterConfirmInstallViewController alloc] init];
    sheet.appName = appName.length ? appName : LCLocalized(@"安装应用");
    sheet.subtitle = sourceIdentity.wideDisplayName.length
        ? LCUpdaterWideSourceLabel(sourceIdentity) : nil;
    sheet.fromVersion = fromVersion.length ? fromVersion : nil;
    sheet.toVersion = toVersion.length ? toVersion : @"?";
    sheet.metaLine = meta.count ? [meta componentsJoinedByString:@" · "] : nil;
    sheet.notesText = version ? LCUpdaterConfirmNotesText(version.localizedDescription) : nil;
    sheet.footnote = LCLocalized(@"将关闭本界面并交给 LiveContainer 安装；安装结果以 LiveContainer 为准。");
    sheet.confirmTitle = confirmTitle.length ? confirmTitle : LCLocalized(@"更新");
    sheet.iconURL = iconURL;
    sheet.iconImage = iconImage;
    sheet.onConfirm = onConfirm;
    LCUpdaterPresentConfirmSheet(host, sheet);
}

static void LCUpdaterDownloadThenInstall(UIViewController *host,
                                         NSString *appName,
                                         NSString *fromVersion,
                                         NSString *toVersion,
                                         LCSourceVersion *version,
                                         NSString *bundleIdentifier,
                                         NSString *confirmTitle);
static void LCUpdaterDownloadThenInstallWithOptions(
    UIViewController *host, NSString *appName, NSString *fromVersion,
    NSString *toVersion, LCSourceVersion *version,
    NSString *bundleIdentifier, NSString *confirmTitle,
    LCUpdaterSourceDisplayIdentity *sourceIdentity,
    NSURL * _Nullable iconURL, UIImage * _Nullable iconImage,
    BOOL requiresConfirmation);
static void LCUpdaterDownloadThenInstallWithSourceIdentity(
    UIViewController *host,
    NSString *appName,
    NSString *fromVersion,
    NSString *toVersion,
    LCSourceVersion *version,
    NSString *bundleIdentifier,
    NSString *confirmTitle,
    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity,
    NSURL * _Nullable iconURL, UIImage * _Nullable iconImage);

// 1.5.17: download-then-install. Every install entry point (Updates row,
// Versions page, Installed Manage) goes through here instead of handing
// the remote URL straight to LiveContainer:
// - the exact version is already archived -> confirm as before, install
//   from the archive file (no network, no re-download);
// - otherwise -> confirm as before, then download with a progress alert
//   (percent, pause, cancel) and hand the local file to the same
//   LCDismissAndInstall handoff once it lands. The file URL is built by
//   NSURLComponents queryItems in triggerInstallOfURL:, which
//   percent-encodes the path (spaces, &, #) and LiveContainer decodes it
//   — a hand-built query string would not survive the round-trip.
/// Archive version string for a source version: "version" plus the
/// build number when present ("8.0.60 (123)"). displayVersion also
/// appends the asset name, which would leak into file names
/// ("WeChat_8.0.60_WeChat_8.0.60.ipa.ipa", N4) — never use it for
/// archive names or lookups.
static NSString *LCUpdaterArchiveVersionForSourceVersion(LCSourceVersion *version) {
    if (!version) {
        return @"";
    }
    if (version.buildVersion.length) {
        return [NSString stringWithFormat:@"%@ (%@)", version.version ?: @"", version.buildVersion];
    }
    return version.version ?: @"";
}

static LCUpdaterAppDownloadRequest *LCUpdaterDownloadRequestForVersion(NSString *appName,
                                                                       NSString *bundleIdentifier,
                                                                       LCSourceVersion *version) {
    if (!version.downloadURL) { return nil; }
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL, version.sourceURL, version.isGitHub);
    if (!policy.allowed) { return nil; }
    LCUpdaterAppDownloadRequest *request =
        [LCUpdaterAppDownloadRequest requestWithAppName:appName
                                       bundleIdentifier:bundleIdentifier
                                                version:LCUpdaterArchiveVersionForSourceVersion(version)
                                              remoteURL:policy.resolvedURL
                                              sourceURL:version.sourceURL
                                         sourceIsGitHub:version.isGitHub
                                           expectedSize:version.size
                                         expectedSHA256:version.assetSHA256];
    request.sourceName = version.sourceName;
    request.sourceKey = LCUpdaterNormalizedSourceKey(version.sourceKey);
    return request;
}

/// One-line progress text for the download alert ("正在下载… 42% ·
// 120 MB / 300 MB"). Unknown totals show no percent.
static NSString *LCUpdaterDownloadProgressText(LCUpdaterAppDownload *download) {
    if (download.progress >= 0) {
        NSString *received = LCFormatSize(@(download.receivedBytes));
        NSString *expected = LCFormatSize(@(download.expectedBytes));
        NSString *fraction = (received.length && expected.length)
            ? [NSString stringWithFormat:@" · %@ / %@", received, expected] : @"";
        return LCLocalizedFormat(@"正在下载… %ld%%%@", (long)lround(download.progress * 100), fraction);
    }
    NSString *received = LCFormatSize(@(download.receivedBytes));
    return received.length
        ? LCLocalizedFormat(@"正在下载… %@", received)
        : LCLocalized(@"正在下载…");
}

/// The progress alert shown while an install's IPA downloads. The alert
/// stays up (message refreshed by a 0.5s timer) until the download
/// finishes, fails, or the user pauses/cancels. Pause dismisses the
/// alert and leaves the download paused on the Downloads page, where it
/// can be resumed — the install then happens from the archive there.
/// Returns the alert so the download completion can dismiss it first.
static UIAlertController *LCUpdaterPresentDownloadProgressAlert(UIViewController *host,
                                                               LCUpdaterAppDownload *download) {
    NSString *title = download.appName.length ? download.appName : LCLocalized(@"下载应用");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:LCUpdaterDownloadProgressText(download)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __block NSTimer *timer = nil;
    __weak UIAlertController *weakAlert = alert;
    __weak typeof(download) weakDownload = download;
    timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(__unused NSTimer *t) {
        UIAlertController *strongAlert = weakAlert;
        LCUpdaterAppDownload *strongDownload = weakDownload;
        if (!strongAlert || !strongDownload) {
            [timer invalidate];
            return;
        }
        if (!strongAlert.presentingViewController) {
            [timer invalidate];
            return;
        }
        @try {
            [strongAlert setValue:LCUpdaterDownloadProgressText(strongDownload) forKey:@"message"];
        } @catch (__unused NSException *exception) {
            // The message stays at its last value.
        }
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"暂停") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [timer invalidate];
        [[LCUpdaterAppDownloadManager sharedManager] pauseDownload:download];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消下载") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        [timer invalidate];
        [[LCUpdaterAppDownloadManager sharedManager] cancelDownload:download];
    }]];
    [host presentViewController:alert animated:YES completion:nil];
    return alert;
}

/// Confirm, then download (unless archived), then install from the local
/// file. `version` carries the download URL, size, date and notes for
/// the confirm dialog; `bundleIdentifier` keys the archive index.
/// `toVersion` is display text only — archive names and lookups use the
/// clean version (N4), never displayVersion.
static void LCUpdaterDownloadThenInstall(UIViewController *host,
                                         NSString *appName,
                                         NSString *fromVersion,
                                         NSString *toVersion,
                                         LCSourceVersion *version,
                                         NSString *bundleIdentifier,
                                         NSString *confirmTitle) {
    LCUpdaterSourceDisplayIdentity *sourceIdentity =
        LCUpdaterDisplayIdentityForVersionWithCurrentSources(version);
    LCUpdaterDownloadThenInstallWithSourceIdentity(host, appName, fromVersion, toVersion,
                                                   version, bundleIdentifier, confirmTitle,
                                                   sourceIdentity, nil, nil);
}

static void LCUpdaterDownloadThenInstallWithSourceIdentity(
    UIViewController *host,
    NSString *appName,
    NSString *fromVersion,
    NSString *toVersion,
    LCSourceVersion *version,
    NSString *bundleIdentifier,
    NSString *confirmTitle,
    LCUpdaterSourceDisplayIdentity *sourceIdentity,
    NSURL *iconURL, UIImage *iconImage) {
    LCUpdaterDownloadThenInstallWithOptions(host, appName, fromVersion, toVersion,
                                            version, bundleIdentifier, confirmTitle,
                                            sourceIdentity, iconURL, iconImage, YES);
}

static void LCUpdaterDownloadThenInstallWithOptions(UIViewController *host,
                                                    NSString *appName,
                                                    NSString *fromVersion,
                                                    NSString *toVersion,
                                                    LCSourceVersion *version,
                                                    NSString *bundleIdentifier,
                                                    NSString *confirmTitle,
                                                    LCUpdaterSourceDisplayIdentity *sourceIdentity,
                                                    NSURL *iconURL,
                                                    UIImage *iconImage,
                                                    BOOL requiresConfirmation) {
    LCUpdaterDownloadURLPolicyResult *policy = version.downloadURL
        ? LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL, version.sourceURL, version.isGitHub)
        : nil;
    LCUpdaterAppDownloadRequest *request = policy.allowed
        ? LCUpdaterDownloadRequestForVersion(appName, bundleIdentifier, version)
        : nil;
    if (!host || !policy.allowed || !request) {
        LCUpdaterLog(@"Install rejected by download policy: %@ %@ (%@, %@)",
                     appName ?: @"", toVersion ?: @"",
                     policy.reason ?: @"missing",
                     LCUpdaterDiagnosticSourceOrigin(version.downloadURL));
        if (!host) {
            return;
        }
        UIAlertController *rejected = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"下载不可用")
                             message:LCLocalized(@"该下载链接不受支持，下载未开始。请检查软件源后重试。")
                      preferredStyle:UIAlertControllerStyleAlert];
        [rejected addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好")
                                                     style:UIAlertActionStyleDefault
                                                   handler:nil]];
        [host presentViewController:rejected animated:YES completion:nil];
        return;
    }
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    __weak typeof(host) weakHost = host;
    // The download-then-install flow, shared by the fresh-download path
    // and the archived-verify-failure path (S1: a corrupt archive is
    // deleted and re-downloaded instead of installed).
    void (^startDownload)(void) = ^{
        UIViewController *controller = weakHost;
        if (!controller) {
            return;
        }
        __block UIAlertController *progressAlert = nil;
        LCUpdaterAppDownload *download = [manager downloadApp:request completion:^(LCUpdaterAppDownload *finished, NSURL *fileURL, NSError *error) {
            // The completion fires exactly once. If the progress alert is
            // gone by then (user paused, or the plugin was closed), do
            // nothing — the archive is on the Downloads page and the
            // install happens from there.
            UIAlertController *alert = progressAlert;
            if (!alert || !alert.presentingViewController) {
                return;
            }
            if (error) {
                if (error.code == -999 && [error.domain isEqualToString:@"LCAppUpdater.AppDownloads"]) {
                    return; // cancelled — nothing to say (N7: domain-checked)
                }
                [alert dismissViewControllerAnimated:YES completion:^{
                    UIViewController *presenter = LCUpdaterHostTopViewController();
                    if (!presenter) {
                        return;
                    }
                    UIAlertController *failed = [UIAlertController alertControllerWithTitle:LCLocalized(@"下载失败")
                                                                                    message:error.localizedDescription
                                                                             preferredStyle:UIAlertControllerStyleAlert];
                    [failed addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                    [presenter presentViewController:failed animated:YES completion:nil];
                }];
                return;
            }
            if (!fileURL) {
                return;
            }
            [manager verifyArchiveForRequest:request filePath:fileURL.path completion:^(BOOL valid, __unused BOOL provenanceMiss) {
                if (!valid) {
                    [alert dismissViewControllerAnimated:YES completion:^{
                        UIViewController *presenter = LCUpdaterHostTopViewController();
                        UIAlertController *failed = [UIAlertController alertControllerWithTitle:LCLocalized(@"下载失败")
                                                                                        message:LCLocalized(@"下载内容与来源校验不一致，未交给 LiveContainer。")
                                                                                 preferredStyle:UIAlertControllerStyleAlert];
                        [failed addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                        [presenter presentViewController:failed animated:YES completion:nil];
                    }];
                    return;
                }
                // Hui 2026-12-17: confirm after the download, right
                // before the jump to LiveContainer's install flow.
                // Cancel keeps the downloaded archive (Downloads page)
                // and does not jump. This replaces the old
                // pre-download confirm, so there is exactly one.
                void (^handoff)(void) = ^{
                    [manager beginInstallHandoffForPath:fileURL.path
                                       bundleIdentifier:LCSafeString(finished.bundleIdentifier) ?: bundleIdentifier];
                    LCUpdaterLog(@"Install handoff (downloaded): %@ %@ -> %@", finished.appName, finished.version, fileURL.lastPathComponent);
                    UIViewController *strongHost = weakHost;
                    if (strongHost) {
                        LCDismissAndInstall(strongHost, fileURL);
                    }
                };
                [alert dismissViewControllerAnimated:YES completion:^{
                    if (!requiresConfirmation) {
                        handoff();
                        return;
                    }
                    UIViewController *presenter = weakHost ?: LCUpdaterHostTopViewController();
                    if (!presenter) {
                        return;
                    }
                    LCUpdaterConfirmInstall(presenter, appName, fromVersion,
                                            toVersion, version, sourceIdentity,
                                            confirmTitle, iconURL, iconImage, handoff);
                }];
            }];
        }];
        progressAlert = LCUpdaterPresentDownloadProgressAlert(controller, download);
    };
    [manager lookupReusableArchiveForRequest:request completion:^(NSURL *archived, __unused BOOL contentConflict, __unused NSError *lookupError) {
        void (^installArchived)(void) = ^{
            [manager beginInstallHandoffForPath:archived.path bundleIdentifier:bundleIdentifier];
            LCUpdaterLog(@"Install handoff (archived): %@ %@ -> %@", appName, toVersion, archived.lastPathComponent);
            UIViewController *controller = weakHost;
            if (controller) {
                LCDismissAndInstall(controller, archived);
            }
        };
        void (^proceed)(void) = ^{
            if (!archived) {
                startDownload();
                return;
            }
            [manager verifyArchiveForRequest:request filePath:archived.path completion:^(BOOL valid, BOOL provenanceMiss) {
                if (valid) {
                    // Already downloaded: this confirm is the
                    // post-download one; cancel keeps the archive.
                    if (requiresConfirmation) {
                        UIViewController *presenter = weakHost ?: LCUpdaterHostTopViewController();
                        if (presenter) {
                            LCUpdaterConfirmInstall(presenter, appName, fromVersion,
                                                    toVersion, version, sourceIdentity,
                                                    confirmTitle, iconURL, iconImage, installArchived);
                        }
                    } else {
                        installArchived();
                    }
                    return;
                }
                if (provenanceMiss) {
                    // Provenance never turns into deletion: leave the old
                    // tuple/provenance file untouched and fetch the exact
                    // request into its own origin-bound slot.
                    startDownload();
                    return;
                }
                LCUpdaterLog(@"Provenance-matched archive failed content verification, deleting and re-downloading: %@", archived.lastPathComponent);
                [manager deleteArchivedFileAtPath:archived.path completion:^(__unused NSError *deleteError) {
                    startDownload();
                }];
            }];
        };
        // No pre-download confirm anymore: fresh downloads start
        // immediately and confirm once downloaded (above); an
        // existing archive confirms in proceed. One confirm total.
        proceed();
    }];
}


// Full release notes in a scrollable view — never truncated to a footer.
// markdown=YES renders GitHub release bodies as Markdown (headings,
// bold, lists, links); NO keeps plain prose (e.g. the Token help).
static void LCUpdaterPresentFullNotes(UIViewController *host, NSString *title, NSString *notes, BOOL markdown) {
    UIViewController *presenter = host ?: LCUpdaterHostTopViewController();
    if (!presenter) { return; }
    UIViewController *page = [[UIViewController alloc] init];
    page.title = title.length ? title : LCLocalized(@"更新说明");
    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectZero];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.selectable = YES;
    textView.font = LCScaledFont(15, UIFontWeightRegular);
    textView.textColor = [UIColor labelColor];
    textView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    textView.textContainerInset = UIEdgeInsetsMake(16, 16, 16, 16);
    NSString *plain = notes.length ? notes : LCLocalized(@"该版本没有提供更新说明。");
    if (markdown) {
        NSAttributedString *parsed = LCMarkdownAttributedString(plain, 0, [UIColor labelColor]);
        if (parsed) {
            textView.attributedText = parsed;
        } else {
            textView.text = plain;
        }
    } else {
        textView.text = plain;
    }
    [page.view addSubview:textView];
    [NSLayoutConstraint activateConstraints:@[
        [textView.leadingAnchor constraintEqualToAnchor:page.view.leadingAnchor],
        [textView.trailingAnchor constraintEqualToAnchor:page.view.trailingAnchor],
        [textView.topAnchor constraintEqualToAnchor:page.view.topAnchor],
        [textView.bottomAnchor constraintEqualToAnchor:page.view.bottomAnchor]
    ]];
    __weak UIViewController *weakPage = page;
    page.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                     primaryAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakPage dismissViewControllerAnimated:YES completion:nil];
    }]];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [presenter presentViewController:nav animated:YES completion:nil];
}

static char kLCUpdaterTableHeaderHostAssociation;
static char kLCUpdaterTableHeaderSignatureAssociation;

static UIView *LCUpdaterTableHeaderHost(UITableView *tableView) {
    UIView *host = objc_getAssociatedObject(tableView, &kLCUpdaterTableHeaderHostAssociation);
    if (!host) {
        host = [[UIView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(tableView, &kLCUpdaterTableHeaderHostAssociation,
                                 host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return host;
}

static NSString *LCTableHeaderMetricsSignature(UITableView *tableView) {
    CGFloat width = tableView.bounds.size.width;
    NSString *category = tableView.traitCollection.preferredContentSizeCategory ?:
        UIApplication.sharedApplication.preferredContentSizeCategory;
    BOOL bold = UIAccessibilityIsBoldTextEnabled();
    return [NSString stringWithFormat:@"%.2f|%@|%d", width, category ?: @"", bold ? 1 : 0];
}

static BOOL LCTableHeaderNeedsRefresh(UITableView *tableView, CGFloat width) {
    if (width < 1.0) {
        return NO;
    }
    UIView *header = tableView.tableHeaderView;
    if (!header) {
        return YES;
    }
    NSString *stored = objc_getAssociatedObject(tableView,
                                                &kLCUpdaterTableHeaderSignatureAssociation);
    NSString *current = LCTableHeaderMetricsSignature(tableView);
    return fabs(header.frame.size.width - width) > 0.5 ||
        header.frame.size.height < 1.0 ||
        ![stored ?: @"" isEqualToString:current];
}

static void LCSizeTableHeader(UITableView *tableView, UIView *header) {
    if (!header) {
        tableView.tableHeaderView = nil;
        return;
    }
    CGFloat width = tableView.bounds.size.width;
    if (width < 1.0) {
        return;
    }
    UIView *host = LCUpdaterTableHeaderHost(tableView);
    CGFloat previousHeight = (tableView.tableHeaderView == host) ? host.frame.size.height : 0;
    for (UIView *subview in [host.subviews copy]) {
        [subview removeFromSuperview];
    }
    host.translatesAutoresizingMaskIntoConstraints = YES;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:host.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:host.bottomAnchor]
    ]];
    host.frame = CGRectMake(0, 0, width, 1);
    CGSize size = [host systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = MAX(ceil(size.height), 1.0);
    host.frame = CGRectMake(0, 0, width, height);
    tableView.tableHeaderView = host;
    objc_setAssociatedObject(tableView, &kLCUpdaterTableHeaderSignatureAssociation,
                             LCTableHeaderMetricsSignature(tableView),
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (previousHeight > 1.0 && fabs(height - previousHeight) > 0.5 &&
        tableView.contentOffset.y > -tableView.adjustedContentInset.top) {
        CGFloat minimumY = -tableView.adjustedContentInset.top;
        CGFloat maximumY = MAX(minimumY,
            tableView.contentSize.height - tableView.bounds.size.height +
            tableView.adjustedContentInset.bottom);
        CGPoint offset = tableView.contentOffset;
        offset.y = MIN(MAX(offset.y + height - previousHeight, minimumY), maximumY);
        tableView.contentOffset = offset;
    }
}

#pragma mark - Shared snapshot helpers

static NSUInteger LCUpdaterSourceWarningCount(LCUpdaterSnapshot *snapshot) {
    NSUInteger count = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    return count;
}

static void LCUpdaterRefreshAfterSourceChange(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
}

static LCAppUpdateMatch *LCUpdaterMatchForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    if (bundleIdentifier.length == 0) {
        return nil;
    }
    NSArray *matches = [(snapshot.updates ?: @[]) arrayByAddingObjectsFromArray:snapshot.upToDate ?: @[]];
    for (LCAppUpdateMatch *match in matches) {
        if ([match.installed.bundleIdentifier caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame) {
            return match;
        }
    }
    return nil;
}

static LCInstalledApp *LCUpdaterInstalledAppForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    if (bundleIdentifier.length == 0) {
        return nil;
    }
    for (LCInstalledApp *app in snapshot.installedApps) {
        if ([app.bundleIdentifier caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame) {
            return app;
        }
    }
    return nil;
}

static LCSourceStatus *LCUpdaterFirstWarningStatus(LCUpdaterSnapshot *snapshot) {
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    return nil;
}

// "上次刷新：11月30日 · 2 个源用缓存" — shown on every main tab, not only in
// Source Management. Cache age matters: a "no updates" result from a stale
// cache is not the same as a fresh one.
static NSString *LCUpdaterStatusLine(LCUpdaterSnapshot *snapshot) {
    if (!snapshot || !snapshot.refreshedAt) { return LCLocalized(@"尚未刷新"); }
    NSUInteger cached = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) { if (status.usedCache) { cached++; } }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) { if (status.usedCache) { cached++; } }
    NSString *base = LCLocalizedFormat(@"上次刷新：%@", LCFormatRefreshText(snapshot.refreshedAt));
    if (cached > 0) {
        base = [base stringByAppendingFormat:@" · %@", LCLocalizedFormat(@"%lu 个源用缓存", (unsigned long)cached)];
    }
    return base;
}

static NSString * const kReopenHintShownKey = @"LCAppUpdaterReopenHintShown";

// Combined table header for the main tabs: always the refresh status line;
// a warning button naming the failing/cached source(s) when there is one
// (tapping it opens THAT source's detail page, not just the list); and,
// the first time the
// plugin is ever opened, a one-line hint that long-pressing LC's bottom tab
// bar reopens it (shown once, then the flag is set).
static UIView *LCMakeTabHeader(CGFloat width,
                               LCUpdaterSnapshot *snapshot,
                               NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> * _Nullable displayMap,
                               void (^warningHandler)(LCSourceStatus *status),
                               BOOL showReopenHint) {
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    if (snapshot) {
        UILabel *status = [[UILabel alloc] init];
        status.translatesAutoresizingMaskIntoConstraints = NO;
        status.font = LCScaledFont(12, UIFontWeightRegular);
        status.textColor = [UIColor secondaryLabelColor];
        status.numberOfLines = 0;
        status.textAlignment = NSTextAlignmentCenter;
        status.adjustsFontForContentSizeCategory = YES;
        status.text = LCUpdaterStatusLine(snapshot);
        [rows addObject:status];
    }
    NSUInteger warningCount = LCUpdaterSourceWarningCount(snapshot);
    if (warningCount > 0) {
        LCSourceStatus *first = LCUpdaterFirstWarningStatus(snapshot);
        NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
            displayMap ?: LCUpdaterSourceDisplayMap(snapshot);
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForStatus(first, map);
        NSString *firstName = identity.wideDisplayName;
        NSString *firstAccessible = identity.accessibleLabel ?: firstName;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
        NSString *title = nil;
        NSString *accessibleTitle = nil;
        if (warningCount == 1 && firstName.length) {
            title = LCLocalizedFormat(@"%@ 加载异常/使用缓存，结果可能不是最新", firstName);
            accessibleTitle =
                LCLocalizedFormat(@"%@ 加载异常/使用缓存，结果可能不是最新", firstAccessible);
        } else if (firstName.length) {
            title = LCLocalizedFormat(@"%lu 个软件源异常/缓存（%@ 等），结果可能不是最新",
                                      (unsigned long)warningCount, firstName);
            accessibleTitle =
                LCLocalizedFormat(@"%lu 个软件源异常/缓存（%@ 等），结果可能不是最新",
                                  (unsigned long)warningCount, firstAccessible);
        } else {
            title = LCLocalizedFormat(@"%lu 个软件源异常/缓存，结果可能不是最新", (unsigned long)warningCount);
            accessibleTitle = title;
        }
        config.title = title;
        config.titleLineBreakMode = NSLineBreakByWordWrapping;
        config.imagePadding = 8;
        config.contentInsets = NSDirectionalEdgeInsetsMake(10, 12, 10, 12);
        config.baseForegroundColor = [UIColor labelColor];
        button.configuration = config;
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        button.titleLabel.font = LCScaledFont(13, UIFontWeightMedium);
        button.titleLabel.numberOfLines = 0;
        button.titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisVertical];
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44.0].active = YES;
        button.backgroundColor = [[UIColor systemOrangeColor] colorWithAlphaComponent:0.14];
        button.layer.cornerRadius = 10;
        button.layer.cornerCurve = kCACornerCurveContinuous;
        button.accessibilityLabel = accessibleTitle;
        button.accessibilityHint = LCLocalized(@"点按打开该来源的详情");
        [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            if (warningHandler) { warningHandler(LCUpdaterFirstWarningStatus(snapshot)); }
        }] forControlEvents:UIControlEventTouchUpInside];
        [rows addObject:button];
    }
    if (showReopenHint && ![[NSUserDefaults standardUserDefaults] boolForKey:kReopenHintShownKey]) {
        UILabel *hint = [[UILabel alloc] init];
        hint.translatesAutoresizingMaskIntoConstraints = NO;
        hint.font = LCScaledFont(12, UIFontWeightRegular);
        hint.textColor = [UIColor secondaryLabelColor];
        hint.numberOfLines = 0;
        hint.textAlignment = NSTextAlignmentCenter;
        hint.adjustsFontForContentSizeCategory = YES;
        hint.text = LCLocalized(@"提示：也可以长按 LiveContainer 底部标签栏打开本插件。");
        [rows addObject:hint];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kReopenHintShownKey];
    }
    if (rows.count == 0) { return nil; }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

#pragma mark - App row cell

@interface LCUpdaterAppCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *sourceLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) NSString *iconToken;
@property (nonatomic, strong) UILabel *metaLabel; // size · date · notes first line
- (void)applyIcon:(UIImage *)icon;
- (void)applyIconURL:(NSURL *)iconURL;
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style;
- (void)setActionEnabled:(BOOL)enabled;
- (void)setMetaText:(NSString *)text;
- (void)setActionAccessibilityLabel:(NSString *)label;
- (void)configureTitle:(NSString *)title
           versionFrom:(NSString *)from
             versionTo:(NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(NSString *)secondary
               source:(NSString *)source
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style;
@end

@implementation LCUpdaterAppCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _iconView = LCMakeAppIconView();
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledMono(13, UIFontWeightMedium);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.numberOfLines = 1;
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 2;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sourceLabel = [[UILabel alloc] init];
        _sourceLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _sourceLabel.textColor = [UIColor secondaryLabelColor];
        _sourceLabel.numberOfLines = 1;
        _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sourceLabel.adjustsFontForContentSizeCategory = YES;
        _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        // VoiceOver: the button is a separate element from the row itself.
        // Row tap opens version history; button tap installs/updates.
        _actionButton.accessibilityHint = LCLocalized(@"会先确认，再下载并交给 LiveContainer");
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _metaLabel.hidden = YES;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _versionLabel, _subtitleLabel, _sourceLabel, _metaLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 3.0; // 1.5.0: was 5.0
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:text];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:kAppIconSize],
            [_iconView.heightAnchor constraintEqualToConstant:kAppIconSize],
            [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY],
            [text.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:kIconTextGap],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY],
            [text.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(self.iconView);
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)setMetaText:(NSString *)text {
    self.metaLabel.text = text.length ? text : nil;
    self.metaLabel.hidden = text.length == 0;
}
- (void)setActionAccessibilityLabel:(NSString *)label {
    // e.g. "更新 WeChat 到 3.8.0" — distinct from the row, which opens history.
    self.actionButton.accessibilityLabel = label.length ? label : nil;
}
- (void)applyIcon:(UIImage *)icon {
    self.iconToken = nil;
    LCApplyIcon(self.iconView, icon);
}
- (void)applyIconURL:(NSURL *)iconURL {
    NSString *token = iconURL.absoluteString;
    self.iconToken = token;
    LCApplyIcon(self.iconView, nil);
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterAppCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell.iconView, image);
    }];
}
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style {
    LCStylePillButton(self.actionButton, title, style);
    self.actionButton.layer.cornerRadius = kActionPillRadius;
}
- (void)setActionEnabled:(BOOL)enabled {
    self.actionButton.enabled = enabled;
    self.actionButton.alpha = enabled ? 1.0 : 0.5;
}
- (void)configureTitle:(NSString *)title
           versionFrom:(NSString *)from
             versionTo:(NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(NSString *)secondary
               source:(NSString *)source
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style {
    self.titleLabel.text = title;
    self.versionLabel.attributedText = LCVersionTransitionText(from, to, emphasizeNew);
    self.versionLabel.hidden = (from.length + to.length) == 0;
    self.subtitleLabel.text = secondary.length ? secondary : nil;
    self.subtitleLabel.hidden = secondary.length == 0;
    self.sourceLabel.text = source.length ? source : nil;
    self.sourceLabel.hidden = source.length == 0;
    BOOL hasAction = actionTitle.length > 0;
    if (hasAction) {
        [self setActionTitle:actionTitle style:style];
        self.actionButton.alpha = 1.0;
        self.actionButton.enabled = YES;
    } else {
        self.actionButton.alpha = 0.0;
        self.actionButton.enabled = NO;
    }
    self.actionButton.hidden = !hasAction;
    [self setMetaText:nil];
    self.actionButton.accessibilityLabel = nil;
    self.actionButton.accessibilityHint = hasAction
        ? LCLocalized(@"会先确认，再下载并交给 LiveContainer") : nil;
    self.actionButton.accessibilityElementsHidden = !hasAction;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.iconToken = nil;
    self.iconView.image = nil;
    self.iconView.tintColor = nil;
    self.actionButton.hidden = YES;
    self.actionButton.alpha = 1.0;
    self.actionButton.enabled = NO;
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.accessibilityLabel = nil;
    self.actionButton.accessibilityHint = nil;
    self.actionButton.accessibilityElementsHidden = YES;
    self.accessibilityLabel = nil;
    self.accessibilityHint = nil;
    [self setMetaText:nil];
    self.accessoryType = UITableViewCellAccessoryNone;
}
@end

#pragma mark - Version history cell

@interface LCUpdaterVersionCell : UITableViewCell
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *notesLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UIButton *expandButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) void (^expandHandler)(void);
- (void)setNotesExpanded:(BOOL)expanded hasMore:(BOOL)hasMore;
@end

@implementation LCUpdaterVersionCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _versionLabel.textColor = [UIColor labelColor];
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        LCStyleCurrentBadge(_badgeLabel);
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        LCActivateFixedSize(_badgeLabel, kCurrentBadgeWidth, kCurrentBadgeHeight);
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _notesLabel = [[UILabel alloc] init];
        _notesLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _notesLabel.textColor = [UIColor secondaryLabelColor];
        _notesLabel.numberOfLines = 3;
        _notesLabel.adjustsFontForContentSizeCategory = YES;
        _notesLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"安装"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _expandButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _expandButton.translatesAutoresizingMaskIntoConstraints = NO;
        _expandButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        UIButtonConfiguration *expandConfig = [UIButtonConfiguration plainButtonConfiguration];
        expandConfig.contentInsets = NSDirectionalEdgeInsetsMake(4, 0, 4, 8);
        expandConfig.baseForegroundColor = [UIColor systemBlueColor];
        expandConfig.title = LCLocalized(@"展开");
        _expandButton.configuration = expandConfig;
        _expandButton.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
        _expandButton.hidden = YES;
        [_expandButton addTarget:self action:@selector(handleExpand) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[_versionLabel, _badgeLabel]];
        header.axis = UILayoutConstraintAxisHorizontal;
        header.alignment = UIStackViewAlignmentCenter;
        header.spacing = 8;
        header.translatesAutoresizingMaskIntoConstraints = NO;
        [_versionLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_versionLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:header];
        UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[_metaLabel, _notesLabel, _expandButton]];
        body.axis = UILayoutConstraintAxisVertical;
        body.alignment = UIStackViewAlignmentLeading;
        body.spacing = 6;
        body.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:body];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [header.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [header.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [header.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap],
            [header.heightAnchor constraintGreaterThanOrEqualToConstant:kActionPillHeight],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
            [body.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [body.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [body.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:6],
            [body.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY],
            [_metaLabel.widthAnchor constraintEqualToAnchor:body.widthAnchor],
            [_notesLabel.widthAnchor constraintEqualToAnchor:body.widthAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleExpand {
    if (self.expandHandler) {
        self.expandHandler();
    }
}
- (void)setNotesExpanded:(BOOL)expanded hasMore:(BOOL)hasMore {
    _notesLabel.numberOfLines = expanded ? 0 : 3;
    _expandButton.hidden = !hasMore;
    UIButtonConfiguration *config = _expandButton.configuration;
    config.title = expanded ? LCLocalized(@"收起") : LCLocalized(@"展开");
    _expandButton.configuration = config;
    _expandButton.accessibilityLabel = config.title;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.expandHandler = nil;
    [self setNotesExpanded:NO hasMore:NO];
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
    self.actionButton.accessibilityLabel = nil;
}
@end

#pragma mark - Source row cell

typedef NS_ENUM(NSInteger, LCUpdaterSourceHealth) {
    LCUpdaterSourceHealthHealthy = 0,
    LCUpdaterSourceHealthCached,
    LCUpdaterSourceHealthFailed
};

@interface LCUpdaterSourceCell : UITableViewCell
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;
- (void)setGitHubBadge:(BOOL)github;
- (void)setHealth:(LCUpdaterSourceHealth)health;
- (void)setTypeBadge:(NSString *)text color:(UIColor *)color;
@end

@implementation LCUpdaterSourceCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _statusDot = [[UIView alloc] init];
        _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
        _statusDot.layer.cornerRadius = 4.0;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        LCStyleTypeBadge(_badgeLabel, NO);
        LCActivateFixedSize(_badgeLabel, kTypeBadgeWidth, kTypeBadgeHeight);
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 2; // 1.5.0: was 3 (URL line dropped)
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_statusDot];
        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_badgeLabel];
        [self.contentView addSubview:_detailLabel];
        [NSLayoutConstraint activateConstraints:@[
            [_statusDot.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_statusDot.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_statusDot.widthAnchor constraintEqualToConstant:8],
            [_statusDot.heightAnchor constraintEqualToConstant:8],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:10],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.leadingAnchor constant:-8],
            [_badgeLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-4],
            [_badgeLabel.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_detailLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_detailLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.trailingAnchor],
            [_detailLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:5],
            [_detailLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY]
        ]];
    }
    return self;
}
- (void)setGitHubBadge:(BOOL)github {
    LCStyleTypeBadge(self.badgeLabel, github);
}
- (void)setTypeBadge:(NSString *)text color:(UIColor *)color {
    BOOL github = [text.lowercaseString containsString:@"github"];
    (void)color;
    [self setGitHubBadge:github];
}
- (void)setHealth:(LCUpdaterSourceHealth)health {
    UIColor *color = [UIColor systemGreenColor];
    if (health == LCUpdaterSourceHealthCached) {
        color = [UIColor systemOrangeColor];
    } else if (health == LCUpdaterSourceHealthFailed) {
        color = [UIColor systemRedColor];
    }
    self.statusDot.backgroundColor = color;
}
@end

#pragma mark - Empty state cell

@interface LCUpdaterEmptyCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@end

@implementation LCUpdaterEmptyCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _iconView = [[UIImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.tintColor = [UIColor tertiaryLabelColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.numberOfLines = 0;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.textAlignment = NSTextAlignmentCenter;
        _detailLabel.numberOfLines = 0;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakeCTAButton(LCLocalized(@"添加软件源"));
        _actionButton.hidden = YES;
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLabel, _detailLabel, _actionButton]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 10;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:40],
            [_iconView.heightAnchor constraintEqualToConstant:40],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:24],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-24],
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:28],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-28]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        self.actionHandler();
    }
}
- (void)configureSymbol:(NSString *)symbol title:(NSString *)title detail:(NSString *)detail actionTitle:(NSString *)actionTitle {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightRegular];
    self.iconView.image = symbol.length ? [UIImage systemImageNamed:symbol withConfiguration:config] : nil;
    self.iconView.tintColor = [UIColor tertiaryLabelColor];
    self.titleLabel.text = title;
    self.detailLabel.text = detail;
    self.actionButton.hidden = actionTitle.length == 0;
    if (actionTitle.length) {
        LCStylePillButton(self.actionButton, actionTitle, LCPillStylePrimary);
        self.actionButton.layer.cornerRadius = 18.0;
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
}
@end

#pragma mark - Browse grid / card cells (1.5.20)

/// Explicit Details region. Both touch and accessibility activation call the
/// same idempotent handler; the surrounding collection cell stays a container.
@interface LCUpdaterDetailsControl : UIControl
@property (nonatomic, copy, nullable) void (^detailsHandler)(void);
- (void)installContentView:(UIView *)content;
- (void)setDetailsAccessibilityLabel:(nullable NSString *)label;
@end

@implementation LCUpdaterDetailsControl {
    UIView *_installedContent;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        self.accessibilityHint = LCLocalized(@"显示版本历史与应用详情");
        [self addTarget:self action:@selector(handlePrimary) forControlEvents:UIControlEventTouchUpInside];
        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor constraintGreaterThanOrEqualToConstant:44.0],
            [self.heightAnchor constraintGreaterThanOrEqualToConstant:44.0]
        ]];
    }
    return self;
}
- (void)installContentView:(UIView *)content {
    [_installedContent removeFromSuperview];
    _installedContent = content;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    // The content covers the whole control; without this it swallows
    // every touch and TouchUpInside never fires (grid/card tap dead,
    // only the Install pill worked).
    content.userInteractionEnabled = NO;
    content.accessibilityElementsHidden = YES;
    [self addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:self.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:self.bottomAnchor]
    ]];
}
- (void)setDetailsAccessibilityLabel:(NSString *)label {
    self.accessibilityLabel = label.length ? label : nil;
}
- (void)handlePrimary {
    void (^handler)(void) = self.detailsHandler;
    if (handler) {
        handler();
    }
}
- (BOOL)accessibilityActivate {
    if (!self.detailsHandler) {
        return NO;
    }
    LCUpdaterLightHaptic();
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}
- (void)prepareForReuse {
    self.detailsHandler = nil;
    self.accessibilityLabel = nil;
    self.accessibilityHint = LCLocalized(@"显示版本历史与应用详情");
    self.highlighted = NO;
}
@end

/// Fixed grid cell height (Hui 2026-12-17): every cell reserves name
/// 2 lines + version/status 1 line each (no source line — it made
/// cells look stretched), so rows align instead of varying with text
/// length. Scales with Dynamic Type fonts.
static CGFloat LCUpdaterGridCellHeight(void) {
    CGFloat height = 8 + 48 + 4 + 8;
    height += ceil(LCScaledFont(13, UIFontWeightSemibold).lineHeight);
    height += 2 + ceil(LCScaledMono(12, UIFontWeightMedium).lineHeight);
    height += 2 + ceil(LCScaledFont(11, UIFontWeightSemibold).lineHeight);
    return height;
}

/// Grid cell for the browse page: icon, name, version, status. No
/// source line and no install pill — 68x30 does not fit a grid cell;
/// tapping opens the version-history page like a list row does.
@interface LCUpdaterBrowseGridCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *iconToken;
@property (nonatomic, copy, nullable) void (^detailsHandler)(void);
- (void)configureName:(NSString *)name
              version:(NSString *)version
               status:(NSString * _Nullable)status
              iconURL:(NSURL * _Nullable)iconURL
                 icon:(UIImage * _Nullable)icon;
- (void)setDetailsAccessibilityLabel:(nullable NSString *)label;
- (UIView *)detailsControl;
@end

@implementation LCUpdaterBrowseGridCell {
    UIImageView *_iconView;
    UILabel *_nameLabel;
    UILabel *_versionLabel;
    UILabel *_statusLabel;
    LCUpdaterDetailsControl *_detailsControl;
    void (^_detailsHandler)(void);
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 12;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _iconView = LCMakeAppIconView();
        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = LCScaledFont(13, UIFontWeightSemibold);
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.numberOfLines = 1;
        _nameLabel.adjustsFontSizeToFitWidth = YES;
        _nameLabel.minimumScaleFactor = 0.72;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledMono(12, UIFontWeightMedium);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.textAlignment = NSTextAlignmentCenter;
        _versionLabel.numberOfLines = 1;
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = LCScaledFont(11, UIFontWeightSemibold);
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.textAlignment = NSTextAlignmentCenter;
        _statusLabel.numberOfLines = 1;
        _statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _statusLabel.adjustsFontForContentSizeCategory = YES;
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _versionLabel, _statusLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 2;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *content = [[UIView alloc] init];
        [content addSubview:_iconView];
        [content addSubview:text];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.topAnchor constraintEqualToAnchor:content.topAnchor constant:8],
            [_iconView.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:48],
            [_iconView.heightAnchor constraintEqualToConstant:48],
            [text.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:4],
            [text.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:4],
            [text.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-4],
            [text.bottomAnchor constraintLessThanOrEqualToAnchor:content.bottomAnchor constant:-8]
        ]];
        _detailsControl = [[LCUpdaterDetailsControl alloc] initWithFrame:CGRectZero];
        [_detailsControl installContentView:content];
        [self.contentView addSubview:_detailsControl];
        [NSLayoutConstraint activateConstraints:@[
            [_detailsControl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_detailsControl.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_detailsControl.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_detailsControl.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor]
        ]];
        self.isAccessibilityElement = NO;
        self.accessibilityElements = @[_detailsControl];
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(_iconView);
}
- (void)configureName:(NSString *)name
              version:(NSString *)version
               status:(NSString *)status
              iconURL:(NSURL *)iconURL
                 icon:(UIImage *)icon {
    _nameLabel.text = name;
    _versionLabel.text = version;
    _versionLabel.hidden = version.length == 0;
    _statusLabel.text = status.length ? status : nil;
    _statusLabel.hidden = status.length == 0;
    if (icon) {
        self.iconToken = nil;
        LCApplyIcon(_iconView, icon);
        return;
    }
    NSString *token = iconURL.absoluteString;
    self.iconToken = token;
    LCApplyIcon(_iconView, nil);
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterBrowseGridCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell->_iconView, image);
    }];
}
- (void)setDetailsAccessibilityLabel:(NSString *)label {
    [_detailsControl setDetailsAccessibilityLabel:label];
}
- (void (^)(void))detailsHandler {
    return _detailsHandler;
}
- (void)setDetailsHandler:(void (^)(void))detailsHandler {
    _detailsHandler = [detailsHandler copy];
    _detailsControl.detailsHandler = _detailsHandler;
}
- (UIView *)detailsControl {
    return _detailsControl;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.iconToken = nil;
    self.detailsHandler = nil;
    _iconView.image = nil;
    _iconView.tintColor = nil;
    _nameLabel.text = nil;
    _versionLabel.text = nil;
    _statusLabel.text = nil;
    [_detailsControl prepareForReuse];
}
@end

/// Full-width card cell for the browse page. Unlike the grid cell it has
/// room for the standard fixed 68x30 install/update pill.
@interface LCUpdaterBrowseCardCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *iconToken;
@property (nonatomic, copy, nullable) void (^actionHandler)(void);
@property (nonatomic, copy, nullable) void (^detailsHandler)(void);
- (UIButton *)installActionControl;
- (UIView *)detailsControl;
- (void)configureName:(NSString *)name
              version:(NSString *)version
             subtitle:(NSString * _Nullable)subtitle
               source:(NSString * _Nullable)source
detailsAccessibilityLabel:(NSString * _Nullable)detailsLabel
          actionTitle:(NSString * _Nullable)actionTitle
          actionStyle:(LCPillStyle)actionStyle
installAccessibilityLabel:(NSString * _Nullable)installLabel
              iconURL:(NSURL * _Nullable)iconURL
                 icon:(UIImage * _Nullable)icon;
@end

@implementation LCUpdaterBrowseCardCell {
    UIImageView *_iconView;
    UILabel *_nameLabel;
    UILabel *_versionLabel;
    UILabel *_subtitleLabel;
    UILabel *_sourceLabel;
    UIButton *_actionButton;
    LCUpdaterDetailsControl *_detailsControl;
    NSLayoutConstraint *_detailsTrailingToAction;
    NSLayoutConstraint *_detailsTrailingToEdge;
    void (^_detailsHandler)(void);
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        self.layer.cornerRadius = 12;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        _iconView = LCMakeAppIconView();
        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.numberOfLines = 2;
        _nameLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _nameLabel.adjustsFontForContentSizeCategory = YES;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledMono(13, UIFontWeightMedium);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.numberOfLines = 1;
        _versionLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 2;
        _subtitleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sourceLabel = [[UILabel alloc] init];
        _sourceLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _sourceLabel.textColor = [UIColor tertiaryLabelColor];
        _sourceLabel.numberOfLines = 1;
        _sourceLabel.lineBreakMode = NSLineBreakByWordWrapping;
        _sourceLabel.adjustsFontForContentSizeCategory = YES;
        _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"安装"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _actionButton.accessibilityHint = LCLocalized(@"会先确认，再下载并交给 LiveContainer");
        [_actionButton setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh
                                                       forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_nameLabel, _versionLabel, _subtitleLabel, _sourceLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 3;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIImageView *chevron = [[UIImageView alloc] init];
        chevron.translatesAutoresizingMaskIntoConstraints = NO;
        chevron.image = [UIImage systemImageNamed:@"chevron.right"];
        chevron.tintColor = [UIColor tertiaryLabelColor];
        chevron.contentMode = UIViewContentModeScaleAspectFit;
        UIView *detailsContent = [[UIView alloc] init];
        [detailsContent addSubview:_iconView];
        [detailsContent addSubview:text];
        [detailsContent addSubview:chevron];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:detailsContent.leadingAnchor constant:kCellMargin],
            [_iconView.centerYAnchor constraintEqualToAnchor:detailsContent.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:56],
            [_iconView.heightAnchor constraintEqualToConstant:56],
            [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:detailsContent.topAnchor constant:12],
            [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:detailsContent.bottomAnchor constant:-12],
            [text.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:kIconTextGap],
            [text.topAnchor constraintEqualToAnchor:detailsContent.topAnchor constant:12],
            [text.bottomAnchor constraintEqualToAnchor:detailsContent.bottomAnchor constant:-12],
            [text.trailingAnchor constraintEqualToAnchor:chevron.leadingAnchor constant:-6],
            [chevron.trailingAnchor constraintEqualToAnchor:detailsContent.trailingAnchor constant:-12],
            [chevron.centerYAnchor constraintEqualToAnchor:detailsContent.centerYAnchor],
            [chevron.widthAnchor constraintEqualToConstant:12],
            [chevron.heightAnchor constraintEqualToConstant:20]
        ]];
        _detailsControl = [[LCUpdaterDetailsControl alloc] initWithFrame:CGRectZero];
        [_detailsControl installContentView:detailsContent];
        [self.contentView addSubview:_detailsControl];
        [self.contentView addSubview:_actionButton];
        _detailsTrailingToAction =
            [_detailsControl.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap];
        _detailsTrailingToEdge =
            [_detailsControl.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin];
        NSLayoutConstraint *actionTop =
            [_actionButton.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor
                                                                  constant:kCellPaddingY];
        actionTop.priority = 999;
        NSLayoutConstraint *actionBottom =
            [_actionButton.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor
                                                                   constant:-kCellPaddingY];
        actionBottom.priority = 999;
        [NSLayoutConstraint activateConstraints:@[
            [_detailsControl.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_detailsControl.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_detailsControl.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
            [_detailsControl.widthAnchor constraintGreaterThanOrEqualToConstant:kLCUpdaterCardDetailsMinimumWidth],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            actionTop,
            actionBottom,
            _detailsTrailingToEdge
        ]];
        self.isAccessibilityElement = NO;
        self.accessibilityElements = @[_detailsControl];
    }
    return self;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    LCApplyIconBorder(_iconView);
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void (^)(void))detailsHandler {
    return _detailsHandler;
}
- (void)setDetailsHandler:(void (^)(void))detailsHandler {
    _detailsHandler = [detailsHandler copy];
    _detailsControl.detailsHandler = _detailsHandler;
}
- (UIButton *)installActionControl {
    return _actionButton;
}
- (UIView *)detailsControl {
    return _detailsControl;
}
- (void)configureName:(NSString *)name
              version:(NSString *)version
             subtitle:(NSString *)subtitle
               source:(NSString *)source
detailsAccessibilityLabel:(NSString *)detailsLabel
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)actionStyle
installAccessibilityLabel:(NSString *)installLabel
              iconURL:(NSURL *)iconURL
                 icon:(UIImage *)icon {
    _nameLabel.text = name;
    _versionLabel.text = version;
    _versionLabel.hidden = version.length == 0;
    _subtitleLabel.text = subtitle.length ? subtitle : nil;
    _subtitleLabel.hidden = subtitle.length == 0;
    _sourceLabel.text = source.length ? source : nil;
    _sourceLabel.hidden = source.length == 0;
    BOOL hasAction = actionTitle.length > 0;
    if (hasAction) {
        LCStylePillButton(_actionButton, actionTitle, actionStyle);
        _actionButton.layer.cornerRadius = kActionPillRadius;
    }
    _actionButton.hidden = !hasAction;
    _actionButton.enabled = hasAction;
    _actionButton.accessibilityElementsHidden = !hasAction;
    _actionButton.accessibilityLabel = hasAction ? installLabel : nil;
    _actionButton.accessibilityHint = hasAction ? LCLocalized(@"会先确认，再下载并交给 LiveContainer") : nil;
    [_detailsControl setDetailsAccessibilityLabel:detailsLabel];
    if (hasAction) {
        _detailsTrailingToEdge.active = NO;
        _detailsTrailingToAction.active = YES;
        self.accessibilityElements = @[_detailsControl, _actionButton];
    } else {
        _detailsTrailingToAction.active = NO;
        _detailsTrailingToEdge.active = YES;
        self.accessibilityElements = @[_detailsControl];
    }
    self.accessibilityLabel = nil;
    self.accessibilityHint = nil;
    if (icon) {
        self.iconToken = nil;
        LCApplyIcon(_iconView, icon);
        return;
    }
    NSString *token = iconURL.absoluteString;
    self.iconToken = token;
    LCApplyIcon(_iconView, nil);
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterBrowseCardCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell->_iconView, image);
    }];
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.detailsHandler = nil;
    self.iconToken = nil;
    _iconView.image = nil;
    _iconView.tintColor = nil;
    _nameLabel.text = nil;
    _versionLabel.text = nil;
    _subtitleLabel.text = nil;
    _sourceLabel.text = nil;
    _actionButton.hidden = YES;
    _actionButton.enabled = NO;
    _actionButton.accessibilityLabel = nil;
    _actionButton.accessibilityHint = nil;
    _actionButton.accessibilityElementsHidden = YES;
    [_detailsControl prepareForReuse];
    self.accessibilityLabel = nil;
    self.accessibilityHint = nil;
    self.accessibilityElements = @[_detailsControl];
}
@end

#pragma mark - Forward declarations

static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status);

static NSArray<LCSourceStatus *> *LCUpdaterAllSourceStatuses(LCUpdaterSnapshot *snapshot) {
    NSMutableArray<LCSourceStatus *> *statuses = [NSMutableArray array];
    [statuses addObjectsFromArray:snapshot.jsonStatuses ?: @[]];
    [statuses addObjectsFromArray:snapshot.gitHubStatuses ?: @[]];
    return statuses;
}

static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot *snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets) {
    NSMutableArray<LCUpdaterSourceIdentityInput *> *inputs = [NSMutableArray array];
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length == 0) {
            continue;
        }
        [inputs addObject:[LCUpdaterSourceIdentityInput inputWithStableKey:key
                                                                 humanName:status.name
                                                                 sourceURL:status.url
                                                                  isGitHub:status.isGitHub
                                                            gitHubFullName:status.gitHubFullName]];
    }
    NSArray<LCUpdaterSourceDisplayIdentity *> *identities =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(
            inputs, measuredHeadsBySurface, gridMarkerBudgets,
            LCLocalized(@"未命名源"), LCLocalized(@"来源"));
    NSMutableDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
        [NSMutableDictionary dictionaryWithCapacity:identities.count];
    for (LCUpdaterSourceDisplayIdentity *identity in identities) {
        map[identity.stableKey] = identity;
    }
    return map;
}

static NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot *snapshot) {
    return LCUpdaterSourceDisplayMapWithMeasuredSurfaces(snapshot, nil, nil);
}

static NSString *LCUpdaterMeasuredVisibleHead(NSString *text, UIFont *font, CGFloat width) {
    NSArray<NSString *> *parts =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length) { [words addObject:part]; }
    }
    NSString *collapsed = [words componentsJoinedByString:@" "];
    if (collapsed.length == 0 || width <= 0 || font == nil) {
        return collapsed;
    }
    NSDictionary<NSAttributedStringKey, id> *attributes = @{NSFontAttributeName: font};
    if ([collapsed sizeWithAttributes:attributes].width <= width) {
        return collapsed;
    }
    __block NSMutableString *prefix = [NSMutableString string];
    __block BOOL stopped = NO;
    [collapsed enumerateSubstringsInRange:NSMakeRange(0, collapsed.length)
                                 options:NSStringEnumerationByComposedCharacterSequences
                              usingBlock:^(NSString *substring, __unused NSRange range,
                                           __unused NSRange enclosingRange, BOOL *stop) {
        NSString *candidate = [prefix stringByAppendingString:substring];
        if ([candidate sizeWithAttributes:attributes].width > width) {
            *stop = YES;
            stopped = YES;
            return;
        }
        [prefix appendString:substring];
    }];
    return stopped ? [prefix copy] : collapsed;
}

static NSUInteger LCUpdaterMeasuredGridMarkerBudget(UIFont *font, CGFloat width, NSUInteger lines) {
    if (!font || width <= 0 || lines == 0) {
        return 0;
    }
    NSDictionary<NSAttributedStringKey, id> *attributes = @{NSFontAttributeName: font};
    CGFloat wideLatin = [@"W" sizeWithAttributes:attributes].width;
    CGFloat wideCJK = [@"宽" sizeWithAttributes:attributes].width;
    CGFloat unit = MAX(wideLatin, wideCJK);
    if (unit <= 0) {
        return 0;
    }
    NSUInteger perLine = (NSUInteger)floor(width / unit);
    if (perLine == 0) {
        perLine = 1;
    }
    return perLine * lines;
}

static NSDictionary<NSString *, NSString *> *
LCUpdaterMeasuredSourceHeads(LCUpdaterSnapshot *snapshot, UIFont *font, CGFloat width) {
    NSMutableDictionary<NSString *, NSString *> *heads = [NSMutableDictionary dictionary];
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length) {
            heads[key] = LCUpdaterMeasuredVisibleHead(status.name, font, width) ?: @"";
        }
    }
    return heads;
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus *status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!status) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map ?: @{},
                                                LCUpdaterSourceKeyForStatus(status),
                                                status.name,
                                                status.url,
                                                status.isGitHub,
                                                status.gitHubFullName);
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map,
    NSString *key,
    NSString *fallbackName,
    NSURL *sourceURL,
    BOOL isGitHub,
    NSString *gitHubFullName) {
    NSString *normalizedKey = isGitHub
        ? (LCUpdaterGitHubSourceKey(gitHubFullName) ?: LCUpdaterNormalizedSourceKey(key))
        : (LCUpdaterCanonicalArchiveURLString(sourceURL) ?: LCUpdaterNormalizedSourceKey(key));
    if (normalizedKey.length) {
        key = normalizedKey;
    }
    LCUpdaterSourceDisplayIdentity *identity = key.length ? map[key] : nil;
    if (identity) {
        return identity;
    }
    NSArray<LCUpdaterSourceDisplayIdentity *> *one =
        LCUpdaterResolveSourceDisplayIdentities(@[
            [LCUpdaterSourceIdentityInput inputWithStableKey:key ?: @""
                                                      humanName:fallbackName
                                                      sourceURL:sourceURL
                                                       isGitHub:isGitHub
                                                 gitHubFullName:gitHubFullName]
        ], nil, LCLocalized(@"未命名源"), LCLocalized(@"来源"));
    return one.firstObject;
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForVersion(
    LCSourceVersion *version,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!version) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map, version.sourceKey, version.sourceName,
                                                version.sourceURL, version.isGitHub, nil);
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp *app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!app) {
        return nil;
    }
    NSString *key = LCUpdaterTargetSourceKeyForSourceApp(app);
    return LCUpdaterDisplayIdentityForSourceKey(map, key, app.sourceName,
                                                app.sourceURL, app.isGitHub,
                                                app.gitHubFullName);
}

static LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource *source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!source) {
        return nil;
    }
    if (source.sourceKey.length == 0 && source.sourceName.length == 0 &&
        source.sourceURL == nil && source.gitHubFullName.length == 0) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map, source.sourceKey, source.sourceName,
                                                source.sourceURL, source.isGitHub,
                                                source.gitHubFullName);
}

static NSString *LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity *identity) {
    return identity.wideDisplayName;
}

static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForVersionWithCurrentSources(LCSourceVersion *version) {
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
        LCUpdaterSourceDisplayMap([LCUpdaterService sharedService].latestSnapshot);
    return LCUpdaterDisplayIdentityForVersion(version, map);
}

static LCUpdaterTargetResolution *LCUpdaterResolutionForSourceApp(LCSourceApp *app,
                                                                  LCUpdaterSnapshot *snapshot) {
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForBundleIdentifier(snapshot, app.bundleIdentifier);
    return LCUpdaterResolveSourceTarget(LCUpdaterTargetSourceFromSourceApp(app),
                                        installed.version, installed.buildVersion);
}

static LCUpdaterTargetResolution *LCUpdaterResolutionForMatch(LCAppUpdateMatch *match) {
    if (match.targetResolution) {
        return match.targetResolution;
    }
    return LCUpdaterResolveAggregateTarget(@[], match.installed.version, match.installed.buildVersion);
}

static LCInstalledApp *LCUpdaterInstalledForResolution(LCAppUpdateMatch *match,
                                                       LCInstalledApp *installed) {
    return match.installed ?: installed;
}

static LCSourceVersion *LCUpdaterTargetVersionForResolution(LCUpdaterTargetResolution *resolution) {
    id version = resolution.targetCandidate.originalVersion;
    return [version isKindOfClass:[LCSourceVersion class]] ? (LCSourceVersion *)version : nil;
}

static LCUpdaterTargetResolution *LCUpdaterResolutionForSingleVersion(LCSourceVersion *version,
                                                                      LCInstalledApp *installed) {
    LCUpdaterTargetSource *source = [[LCUpdaterTargetSource alloc] init];
    source.sourceKey = LCUpdaterNormalizedSourceKey(version.sourceKey) ?: LCUpdaterCanonicalArchiveURLString(version.sourceURL) ?: @"";
    source.sourceName = version.sourceName ?: @"";
    source.sourceURL = version.sourceURL;
    source.isGitHub = version.isGitHub;
    LCUpdaterTargetCandidate *candidate = [[LCUpdaterTargetCandidate alloc] init];
    candidate.version = version.version ?: @"";
    candidate.buildVersion = version.buildVersion;
    candidate.releaseDate = version.releaseDate;
    candidate.downloadURL = version.downloadURL;
    candidate.downloadPolicy = LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL,
                                                                   version.sourceURL, version.isGitHub);
    candidate.downloadRejected = version.downloadRejected;
    candidate.originalVersion = version;
    source.candidates = @[candidate];
    return LCUpdaterResolveSourceTarget(source, installed.version, installed.buildVersion);
}

static NSString *LCUpdaterResolutionHeaderStatus(LCUpdaterTargetResolution *resolution,
                                                 LCInstalledApp *installed) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.displayVersion ?: resolution.targetCandidate.version ?: @"?";
    switch (resolution.state) {
        case LCUpdaterTargetStateNoMatchedSource:
            return LCLocalized(@"未匹配软件源");
        case LCUpdaterTargetStateNoInstallableVersion:
            return LCLocalized(@"没有可安装的版本");
        case LCUpdaterTargetStateDownloadUnavailable:
            return LCLocalized(@"下载不可用");
        case LCUpdaterTargetStateUpdate:
            return LCLocalizedFormat(@"可更新到 %@", version);
        case LCUpdaterTargetStateCurrent:
            return LCLocalizedFormat(@"已是最新版本 %@", version);
        case LCUpdaterTargetStateInstall:
        default:
            if (installed.version.length) {
                // Header already shows the installed version above.
                return LCLocalizedFormat(@"可安装 %@", version);
            }
            return LCLocalizedFormat(@"可安装 %@", version);
    }
}

// Grid cells are narrow: plain version only (no build/asset/prerelease
// suffixes from displayVersion) and arrow-compact status.
static NSString *LCUpdaterGridPlainVersion(LCUpdaterTargetResolution *resolution,
                                           NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.version.length ? target.version
        : resolution.targetCandidate.version;
    if (version.length == 0) { version = fallback; }
    return version.length ? version : @"?";
}
static NSString *LCUpdaterResolutionGridStatus(LCUpdaterTargetResolution *resolution,
                                               LCInstalledApp *installed) {
    NSString *version = LCUpdaterGridPlainVersion(resolution, nil);
    switch (resolution.state) {
        case LCUpdaterTargetStateNoMatchedSource:
            return LCLocalized(@"未匹配软件源");
        case LCUpdaterTargetStateNoInstallableVersion:
            return LCLocalized(@"没有可安装的版本");
        case LCUpdaterTargetStateDownloadUnavailable:
            return LCLocalized(@"下载不可用");
        case LCUpdaterTargetStateUpdate:
            return [NSString stringWithFormat:@"→ %@", version];
        case LCUpdaterTargetStateCurrent:
            return LCLocalized(@"已是最新");
        case LCUpdaterTargetStateInstall:
        default:
            // Plain install: the version line above already says it;
            // repeating "Install X" under it was noise.
            return installed.version.length
                ? [NSString stringWithFormat:@"→ %@", version]
                : nil;
    }
}

static NSString *LCUpdaterResolutionActionTitle(LCUpdaterTargetResolution *resolution) {
    // Fixed 68x30 pills carry short titles only. The target version stays
    // in the accessibility label and the install-confirmation dialog.
    switch (resolution.state) {
        case LCUpdaterTargetStateUpdate:
            return LCLocalized(@"更新");
        case LCUpdaterTargetStateCurrent:
            return LCLocalized(@"重装");
        case LCUpdaterTargetStateInstall:
            return LCLocalized(@"安装");
        default:
            return nil;
    }
}

static LCPillStyle LCUpdaterResolutionActionStyle(LCUpdaterTargetResolution *resolution) {
    return resolution.state == LCUpdaterTargetStateCurrent
        ? LCPillStyleSecondary : LCPillStylePrimary;
}

static NSString *LCUpdaterInstallAccessibilityHint(void) {
    return LCLocalized(@"会先确认，再下载并交给 LiveContainer");
}

static NSString *LCUpdaterResolutionVersionString(LCUpdaterTargetResolution *resolution,
                                                  NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.displayVersion ?: resolution.targetCandidate.version;
    if (version.length == 0) {
        version = fallback;
    }
    return version.length ? version : LCLocalized(@"无可用版本");
}

static UIColor *LCUpdaterResolutionStatusColor(LCUpdaterTargetResolution *resolution) {
    if (resolution.state == LCUpdaterTargetStateUpdate ||
        resolution.state == LCUpdaterTargetStateInstall) {
        return [UIColor systemBlueColor];
    }
    if (resolution.state == LCUpdaterTargetStateCurrent) {
        return [UIColor systemGreenColor];
    }
    if (resolution.state == LCUpdaterTargetStateDownloadUnavailable ||
        resolution.state == LCUpdaterTargetStateNoMatchedSource) {
        return [UIColor systemOrangeColor];
    }
    return [UIColor secondaryLabelColor];
}

static NSString *LCUpdaterDetailsAccessibilityLabel(NSString *appName,
                                                    NSString *version,
                                                    LCUpdaterTargetResolution *resolution,
                                                    LCInstalledApp * _Nullable installed,
                                                    NSString * _Nullable subtitle,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (appName.length) { [parts addObject:appName]; }
    if (version.length) { [parts addObject:version]; }
    NSString *state = LCUpdaterResolutionHeaderStatus(resolution, installed);
    if (state.length) { [parts addObject:state]; }
    if (subtitle.length) { [parts addObject:subtitle]; }
    if (sourceIdentity.accessibleLabel.length) { [parts addObject:sourceIdentity.accessibleLabel]; }
    return [parts componentsJoinedByString:LCLocalized(@"、")];
}

static NSString *LCUpdaterInstallAccessibilityLabel(LCUpdaterTargetResolution *resolution,
                                                    NSString *appName,
                                                    NSString *version,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity) {
    NSString *source = sourceIdentity.accessibleLabel ?: @"";
    switch (resolution.state) {
        case LCUpdaterTargetStateUpdate:
            return LCLocalizedFormat(@"更新 %@ 到 %@，来源 %@", appName, version, source);
        case LCUpdaterTargetStateCurrent:
            return LCLocalizedFormat(@"重装 %@ %@，来源 %@", appName, version, source);
        case LCUpdaterTargetStateInstall:
            return LCLocalizedFormat(@"安装 %@ %@，来源 %@", appName, version, source);
        default:
            return nil;
    }
}

@interface LCUpdaterVersionsViewController : UITableViewController
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp * _Nullable)installed
                     versions:(NSArray<LCSourceVersion *> *)versions
                        match:(LCAppUpdateMatch * _Nullable)match
           bundleIdentifier:(NSString * _Nullable)bundleIdentifier
                      iconURL:(NSURL * _Nullable)iconURL;
/// 1.5.20: optional source-metadata introduction, set by the caller before
/// pushing. Shown as its own section when non-empty.
@property (nonatomic, copy, nullable) NSString *appDescription;
/// 1.5.20: optional short tagline shown under the title in the header card.
@property (nonatomic, copy, nullable) NSString *appSubtitle;
/// Set only by source-scoped Browse/Source detail. nil means aggregate scope.
@property (nonatomic, strong, nullable) LCSourceApp *selectedSourceApp;
/// Source identities captured when this detail page was opened.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *sourceDisplayMap;
@end

@interface LCUpdaterAddSourceViewController : UITableViewController
@end

@interface LCUpdaterTokenViewController : UITableViewController <UIDocumentPickerDelegate>
@end

/// 1.5.21: Settings-style single-choice list (checkmark on the current
/// value, explanation as the section footer). Replaces action sheets
/// whose long message iOS 26 renders as oversized capsules that clip
/// the explanation and the last option.
@interface LCUpdaterChoiceViewController : UITableViewController
- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect;
@end

@interface LCUpdaterBindViewController : UITableViewController
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed;
@end


static UIView *LCMakeAppSummaryHeader(CGFloat width,
                                      NSString *name,
                                      LCInstalledApp *installed,
                                      LCAppUpdateMatch *match,
                                      LCUpdaterTargetResolution *resolution,
                                      BOOL directSource,
                                      NSString *bundleIdentifier,
                                      NSURL *iconURL,
                                      NSArray<LCSourceVersion *> *versions,
                                      NSString *subtitle,
                                      NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = LCMakeAppIconView();
    LCApplyIcon(icon, installed.icon);
    if (!installed.icon && iconURL.absoluteString.length) {
        __weak UIImageView *weakIcon = icon;
        [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
            if (image) {
                LCApplyIcon(weakIcon, image);
            }
        }];
    }
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 0;
    [title setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    title.adjustsFontForContentSizeCategory = YES;
    title.text = name.length ? name : (installed.displayName ?: LCLocalized(@"应用"));
    UILabel *tagline = [[UILabel alloc] init];
    tagline.translatesAutoresizingMaskIntoConstraints = NO;
    tagline.font = LCScaledFont(13, UIFontWeightRegular);
    tagline.textColor = [UIColor secondaryLabelColor];
    tagline.numberOfLines = 0;
    tagline.adjustsFontForContentSizeCategory = YES;
    tagline.lineBreakMode = NSLineBreakByWordWrapping;
    [tagline setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    tagline.text = subtitle.length ? subtitle : nil;
    tagline.hidden = subtitle.length == 0;
    UILabel *bundle = [[UILabel alloc] init];
    bundle.translatesAutoresizingMaskIntoConstraints = NO;
    bundle.font = LCScaledFont(12, UIFontWeightRegular);
    bundle.textColor = [UIColor secondaryLabelColor];
    bundle.numberOfLines = 0;
    bundle.adjustsFontForContentSizeCategory = YES;
    bundle.lineBreakMode = NSLineBreakByWordWrapping;
    [bundle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    if (installed) {
        bundle.text = installed.secondaryLabel.length ? installed.secondaryLabel : LCLocalized(@"应用信息不可用");
    } else if (bundleIdentifier.length) {
        bundle.text = LCLocalizedFormat(@"%@ · 尚未安装", bundleIdentifier);
    } else {
        bundle.text = LCLocalized(@"尚未安装");
    }
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledFont(14, UIFontWeightSemibold);
    version.textColor = [UIColor labelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.numberOfLines = 0;
    [version setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    version.text = installed.version.length ? LCLocalizedFormat(@"已安装 %@", installed.version) : LCLocalized(@"当前未安装此应用");
    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(13, UIFontWeightSemibold);
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 0;
    [status setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    status.text = LCUpdaterResolutionHeaderStatus(resolution, installed);
    if (resolution.state == LCUpdaterTargetStateUpdate || resolution.state == LCUpdaterTargetStateInstall) {
        status.textColor = [UIColor systemBlueColor];
    } else if (resolution.state == LCUpdaterTargetStateCurrent) {
        status.textColor = [UIColor systemGreenColor];
    } else if (resolution.state == LCUpdaterTargetStateNoMatchedSource ||
               resolution.state == LCUpdaterTargetStateDownloadUnavailable) {
        status.textColor = [UIColor systemOrangeColor];
    } else {
        status.textColor = [UIColor secondaryLabelColor];
    }
    LCUpdaterSourceDisplayIdentity *metadataIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.metadataSource, displayMap);
    LCUpdaterSourceDisplayIdentity *targetIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, displayMap);
    NSMutableArray<NSString *> *sourceLines = [NSMutableArray array];
    NSMutableArray<NSString *> *accessibleSourceLines = [NSMutableArray array];
    if (directSource) {
        LCUpdaterSourceDisplayIdentity *identity = targetIdentity ?: metadataIdentity;
        if (identity) {
            [sourceLines addObject:LCLocalizedFormat(@"来源：%@",
                                                     LCUpdaterWideSourceLabel(identity))];
            [accessibleSourceLines addObject:LCLocalizedFormat(@"来源：%@",
                                                               identity.accessibleLabel)];
        }
    } else {
        BOOL sameSource = resolution.metadataSourceKey.length && resolution.targetSourceKey.length &&
            [resolution.metadataSourceKey isEqualToString:resolution.targetSourceKey];
        if (metadataIdentity) {
            NSString *key = sameSource && resolution.hasAllowedDownload
                ? @"来源：%@" : @"元数据来源：%@";
            [sourceLines addObject:LCLocalizedFormat(key,
                                                     LCUpdaterWideSourceLabel(metadataIdentity))];
            [accessibleSourceLines addObject:LCLocalizedFormat(key,
                                                               metadataIdentity.accessibleLabel)];
        }
        if (resolution.hasAllowedDownload && targetIdentity && !sameSource) {
            NSString *key = resolution.state == LCUpdaterTargetStateUpdate
                ? @"更新来源：%@"
                : (resolution.state == LCUpdaterTargetStateCurrent
                    ? @"重装来源：%@" : @"安装来源：%@");
            [sourceLines addObject:LCLocalizedFormat(key,
                                                     LCUpdaterWideSourceLabel(targetIdentity))];
            [accessibleSourceLines addObject:LCLocalizedFormat(key,
                                                               targetIdentity.accessibleLabel)];
        }
    }
    UILabel *sources = [[UILabel alloc] init];
    sources.translatesAutoresizingMaskIntoConstraints = NO;
    sources.font = LCScaledFont(12, UIFontWeightRegular);
    sources.textColor = [UIColor secondaryLabelColor];
    sources.adjustsFontForContentSizeCategory = YES;
    sources.numberOfLines = 0;
    sources.lineBreakMode = NSLineBreakByWordWrapping;
    [sources setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    sources.text = [sourceLines componentsJoinedByString:@"\n"];
    sources.accessibilityLabel = accessibleSourceLines.count
        ? [accessibleSourceLines componentsJoinedByString:@"\n"] : nil;
    sources.hidden = sources.text.length == 0;
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, tagline, bundle, version, status, sources]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:kAppIconSize],
        [icon.heightAnchor constraintEqualToConstant:kAppIconSize],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

#pragma mark - Versions

typedef NS_ENUM(NSInteger, LCUpdaterVersionsSectionKind) {
    LCUpdaterVersionsSectionVersions = 0,
    LCUpdaterVersionsSectionDescription,
    LCUpdaterVersionsSectionCopy,
};

@implementation LCUpdaterVersionsViewController {
    NSString *_pageTitle;
    LCInstalledApp *_installed;
    NSArray<LCSourceVersion *> *_versions;
    LCAppUpdateMatch *_match;
    NSString *_bundleIdentifier;
    NSURL *_iconURL;
    LCUpdaterTargetResolution *_resolution;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    BOOL _directSource;
    NSMutableSet<NSNumber *> *_expandedRows;
}
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp *)installed
                     versions:(NSArray<LCSourceVersion *> *)versions
                        match:(LCAppUpdateMatch *)match
           bundleIdentifier:(NSString *)bundleIdentifier
                      iconURL:(NSURL *)iconURL {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _pageTitle = [title copy];
        _installed = installed;
        _versions = [versions copy] ?: @[];
        _match = match;
        _bundleIdentifier = [bundleIdentifier copy];
        _iconURL = iconURL;
        _expandedRows = [NSMutableSet set];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _pageTitle.length ? _pageTitle : LCLocalized(@"历史版本");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 128;
    [self.tableView registerClass:[LCUpdaterVersionCell class] forCellReuseIdentifier:@"ver"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _displayMap = self.sourceDisplayMap ?:
        LCUpdaterSourceDisplayMap([LCUpdaterService sharedService].latestSnapshot);
    _directSource = self.selectedSourceApp != nil;
    if (_directSource) {
        _resolution = LCUpdaterResolveSourceTarget(LCUpdaterTargetSourceFromSourceApp(self.selectedSourceApp),
                                                   _installed.version, _installed.buildVersion);
    } else {
        _resolution = _match ? LCUpdaterResolutionForMatch(_match)
            : LCUpdaterResolveAggregateTarget(@[], _installed.version, _installed.buildVersion);
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    [self reloadAppHeader];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (LCTableHeaderNeedsRefresh(self.tableView, self.tableView.bounds.size.width)) {
        [self reloadAppHeader];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self reloadAppHeader];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    [self reloadAppHeader];
}
- (void)reloadAppHeader {
    LCSizeTableHeader(self.tableView,
                      LCMakeAppSummaryHeader(self.tableView.bounds.size.width,
                                             _pageTitle,
                                             _installed,
                                             _match,
                                             _resolution,
                                             _directSource,
                                             _bundleIdentifier,
                                             _iconURL,
                                             _versions,
                                             self.appSubtitle,
                                             _displayMap));
}
// 1.5.20 section layout: versions first, then the optional introduction,
// then copy actions (bundle ID / latest IPA link). Kinds are computed from
// what is actually available so empty sections never appear.
- (LCSourceVersion *)latestDownloadableVersion {
    return _resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(_resolution) : nil;
}
- (BOOL)hasCopySection {
    return _bundleIdentifier.length > 0 || [self latestDownloadableVersion] != nil;
}
- (BOOL)hasAppDescription {
    // Whitespace-only metadata must not produce a blank 简介 section.
    return [self.appDescription stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
}
- (LCUpdaterVersionsSectionKind)sectionKindAtIndex:(NSInteger)section {
    if (section == 0) {
        return LCUpdaterVersionsSectionVersions;
    }
    if (section == 1 && [self hasAppDescription]) {
        return LCUpdaterVersionsSectionDescription;
    }
    return LCUpdaterVersionsSectionCopy;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    NSInteger count = 1;
    if ([self hasAppDescription]) {
        count++;
    }
    if ([self hasCopySection]) {
        count++;
    }
    return count;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self sectionKindAtIndex:section]) {
        case LCUpdaterVersionsSectionDescription:
            return 1;
        case LCUpdaterVersionsSectionCopy: {
            NSInteger rows = 0;
            if (_bundleIdentifier.length > 0) {
                rows++;
            }
            if ([self latestDownloadableVersion]) {
                rows++;
            }
            return rows;
        }
        case LCUpdaterVersionsSectionVersions:
        default:
            return _versions.count > 0 ? (NSInteger)_versions.count : 1;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self sectionKindAtIndex:section]) {
        case LCUpdaterVersionsSectionDescription:
            return LCLocalized(@"简介");
        case LCUpdaterVersionsSectionCopy:
            return LCLocalized(@"包名与链接");
        case LCUpdaterVersionsSectionVersions:
        default:
            return LCLocalizedFormat(@"历史版本 · %lu", (unsigned long)_versions.count);
    }
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LCUpdaterVersionsSectionKind kind = [self sectionKindAtIndex:indexPath.section];
    if (kind == LCUpdaterVersionsSectionDescription) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"desc"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"desc"];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = LCScaledFont(14, UIFontWeightRegular);
        cell.textLabel.textColor = [UIColor labelColor];
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        NSAttributedString *notes = LCDescriptionAttributedString(self.appDescription);
        if (notes.length) {
            cell.textLabel.attributedText = notes;
        } else {
            NSString *bounded = LCUpdaterBoundedTextPrefix(self.appDescription, 30000, 20000, @"…", NULL);
            cell.textLabel.text = [bounded stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        }
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (kind == LCUpdaterVersionsSectionCopy) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"copy"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"copy"];
        }
        BOOL bundleRow = _bundleIdentifier.length > 0 && indexPath.row == 0;
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.detailTextLabel.numberOfLines = 1;
        cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (bundleRow) {
            cell.textLabel.text = LCLocalized(@"复制包名");
            cell.detailTextLabel.text = _bundleIdentifier;
        } else {
            LCSourceVersion *latest = [self latestDownloadableVersion];
            cell.textLabel.text = LCLocalized(@"复制最新版 IPA 直链");
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForResolutionSource(_resolution.targetSource, _displayMap);
            NSString *context = [NSString stringWithFormat:@"%@ · %@",
                                 latest.displayVersion ?: @"", identity.wideDisplayName ?: @""];
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@",
                                         context, latest.downloadURL.absoluteString];
            cell.accessibilityLabel = LCLocalizedFormat(@"复制最新版本 %@，来源 %@",
                                                        latest.displayVersion ?: @"",
                                                        identity.accessibleLabel ?: @"");
        }
        return cell;
    }
    if (_versions.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_installed) {
            [empty configureSymbol:@"questionmark.circle" title:LCLocalized(@"未匹配软件源") detail:LCLocalized(@"没有找到这个包名对应的 JSON 源或已绑定 GitHub 仓库。") actionTitle:nil];
        } else {
            [empty configureSymbol:@"clock" title:LCLocalized(@"没有可安装的版本") detail:LCLocalized(@"这个应用在当前软件源里还没有可下载的 IPA。") actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterVersionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ver" forIndexPath:indexPath];
    LCSourceVersion *version = _versions[indexPath.row];
    LCUpdaterTargetResolution *rowResolution =
        LCUpdaterResolutionForSingleVersion(version, _installed);
    BOOL current = rowResolution.state == LCUpdaterTargetStateCurrent;
    BOOL targetNotFirst = _resolution.hasAllowedDownload &&
        _resolution.targetIdentity.length &&
        [rowResolution.targetIdentity isEqualToString:_resolution.targetIdentity] &&
        indexPath.row != 0;
    cell.versionLabel.text = [version displayVersion];
    BOOL latest = indexPath.row == 0 && !current;
    cell.badgeLabel.hidden = !(targetNotFirst || current || latest);
    cell.badgeLabel.text = current ? LCLocalized(@"当前")
        : (targetNotFirst ? LCLocalized(@"目标版本") : LCLocalized(@"最新"));
    NSMutableArray *meta = [NSMutableArray array];
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    NSString *size = LCFormatSize(version.size);
    if (size.length) {
        [meta addObject:size];
    }
    LCUpdaterSourceDisplayIdentity *sourceIdentity =
        LCUpdaterDisplayIdentityForVersion(version, _displayMap);
    if (sourceIdentity.wideDisplayName.length) {
        [meta addObject:sourceIdentity.wideDisplayName];
    }
    if (version.assetName.length) {
        [meta addObject:version.assetName];
    }
    if (rowResolution.state == LCUpdaterTargetStateDownloadUnavailable) {
        [meta addObject:LCLocalized(@"下载不可用")];
    } else if (rowResolution.state == LCUpdaterTargetStateNoInstallableVersion && !version.downloadURL) {
        [meta addObject:LCLocalized(@"无下载链接")];
    }
    if (targetNotFirst) {
        [meta addObject:LCLocalized(@"目标版本")];
    }
    cell.metaLabel.text = [meta componentsJoinedByString:@" · "];
    cell.metaLabel.hidden = meta.count == 0;
    NSAttributedString *notes = LCNotesAttributedString(version.localizedDescription);
    cell.notesLabel.attributedText = notes;
    cell.notesLabel.hidden = notes.length == 0;
    // Compact rows: notes preview ~3 lines, expand on demand. "Has more"
    // is approximated by length so short notes show no expand button.
    BOOL expanded = [_expandedRows containsObject:@(indexPath.row)];
    [cell setNotesExpanded:expanded hasMore:notes.length > 180];
    __weak typeof(self) weakSelfForExpand = self;
    NSInteger expandRow = indexPath.row;
    cell.expandHandler = ^{
        [weakSelfForExpand toggleNotesExpandedForRow:expandRow];
    };
    BOOL hasAction = rowResolution.hasAllowedDownload;
    cell.actionButton.hidden = !hasAction;
    cell.actionButton.enabled = hasAction;
    cell.actionButton.accessibilityElementsHidden = !hasAction;
    if (hasAction) {
        NSString *actionTitle = LCUpdaterResolutionActionTitle(rowResolution);
        LCStylePillButton(cell.actionButton, actionTitle, LCUpdaterResolutionActionStyle(rowResolution));
        cell.actionButton.accessibilityLabel = LCLocalizedFormat(@"%@，%@，来源 %@",
            actionTitle, version.displayVersion, sourceIdentity.accessibleLabel ?: @"");
        cell.actionButton.accessibilityHint = LCUpdaterInstallAccessibilityHint();
    } else {
        cell.actionButton.accessibilityLabel = nil;
    }
    __weak typeof(self) weakSelf = self;
    LCSourceVersion *picked = version;
    LCUpdaterTargetResolution *capturedResolution = rowResolution;
    NSString *capturedAction = LCUpdaterResolutionActionTitle(rowResolution);
    LCInstalledApp *capturedInstalled = _installed;
    NSString *capturedTitle = _pageTitle;
    NSString *capturedBundle = _bundleIdentifier;
    LCUpdaterSourceDisplayIdentity *capturedIdentity = sourceIdentity;
    NSURL *capturedIconURL = _iconURL;
    cell.actionHandler = ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller || !capturedResolution.hasAllowedDownload) {
            return;
        }
        LCUpdaterDownloadThenInstallWithSourceIdentity(
            controller,
            capturedInstalled.displayName.length ? capturedInstalled.displayName : capturedTitle,
            capturedInstalled.version,
            picked.displayVersion,
            picked,
            capturedBundle,
            capturedAction,
            capturedIdentity, capturedIconURL, capturedInstalled.icon);
    };
    return cell;
}
- (void)copyText:(NSString *)text context:(nullable NSString *)context {
    if (!text.length) {
        return;
    }
    [UIPasteboard generalPasteboard].string = text;
    NSString *shown = text;
    if (text.length > 60) {
        NSRange cut = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 60)];
        shown = [[text substringToIndex:cut.length] stringByAppendingString:@"…"];
    }
    UIAlertController *done = [UIAlertController alertControllerWithTitle:LCLocalized(@"已复制")
                                                                  message:context.length
                                                                      ? [NSString stringWithFormat:@"%@\n%@", context, shown]
                                                                      : shown
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [done addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:done animated:YES completion:nil];
}
- (void)copyText:(NSString *)text {
    [self copyText:text context:nil];
}
- (void)toggleNotesExpandedForRow:(NSInteger)row {
    NSNumber *key = @(row);
    if ([_expandedRows containsObject:key]) {
        [_expandedRows removeObject:key];
    } else {
        [_expandedRows addObject:key];
    }
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row inSection:0]]
                          withRowAnimation:UITableViewRowAnimationAutomatic];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self sectionKindAtIndex:indexPath.section] == LCUpdaterVersionsSectionVersions &&
        indexPath.row < (NSInteger)_versions.count) {
        [self toggleNotesExpandedForRow:indexPath.row];
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] != LCUpdaterVersionsSectionCopy) {
        return;
    }
    BOOL bundleRow = _bundleIdentifier.length > 0 && indexPath.row == 0;
    if (bundleRow) {
        [self copyText:_bundleIdentifier];
    } else {
        LCSourceVersion *target = [self latestDownloadableVersion];
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForResolutionSource(_resolution.targetSource, _displayMap);
        NSString *context = [NSString stringWithFormat:@"%@ · %@",
                             target.displayVersion ?: @"", identity.wideDisplayName ?: @""];
        [self copyText:target.downloadURL.absoluteString context:context];
    }
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    if ([self sectionKindAtIndex:indexPath.section] != LCUpdaterVersionsSectionVersions ||
        indexPath.row >= (NSInteger)_versions.count) {
        return nil;
    }
    LCSourceVersion *version = _versions[indexPath.row];
    LCUpdaterTargetResolution *rowResolution =
        LCUpdaterResolutionForSingleVersion(version, _installed);
    if (!rowResolution.hasAllowedDownload && !_bundleIdentifier.length) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    NSString *bundleIdentifier = _bundleIdentifier;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *capturedMap = _displayMap;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        if (rowResolution.hasAllowedDownload) {
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForVersion(version, capturedMap);
            NSString *context = [NSString stringWithFormat:@"%@ · %@",
                                 version.displayVersion ?: @"", identity.wideDisplayName ?: @""];
            [actions addObject:[UIAction actionWithTitle:LCLocalized(@"复制 IPA 直链")
                                                   image:[UIImage systemImageNamed:@"link"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
                [weakSelf copyText:version.downloadURL.absoluteString context:context];
            }]];
        }
        if (bundleIdentifier.length) {
            [actions addObject:[UIAction actionWithTitle:LCLocalized(@"复制包名")
                                                   image:[UIImage systemImageNamed:@"doc.on.doc"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
                [weakSelf copyText:bundleIdentifier];
            }]];
        }
        return [UIMenu menuWithTitle:@"" children:actions];
    }];
}
@end

#pragma mark - Downloads page (1.5.17)

/// One-line summary for the Updates tab Downloads row and the Settings
/// Downloads row: "下载中 1 · 已存 1.2 GB", "已暂停 1 · 已存 1.2 GB",
/// "已存 1.2 GB", or "暂无下载". Paused downloads are counted
/// separately from downloading ones (N8).
static NSString *LCUpdaterDownloadsSummary(void) {
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    NSUInteger downloading = 0;
    NSUInteger paused = 0;
    for (LCUpdaterAppDownload *download in [manager allDownloads]) {
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            downloading++;
        } else if (download.state == LCUpdaterAppDownloadStatePaused) {
            paused++;
        }
    }
    int64_t total = [manager totalArchivedBytes];
    NSString *stored = LCFormatSize(@(total));
    BOOL hasStored = stored.length && total > 0;
    if (downloading > 0) {
        if (paused > 0) {
            return hasStored
                ? LCLocalizedFormat(@"下载中 %lu · 已暂停 %lu · 已存 %@", (unsigned long)downloading, (unsigned long)paused, stored)
                : LCLocalizedFormat(@"下载中 %lu · 已暂停 %lu", (unsigned long)downloading, (unsigned long)paused);
        }
        return hasStored
            ? LCLocalizedFormat(@"下载中 %lu · 已存 %@", (unsigned long)downloading, stored)
            : LCLocalizedFormat(@"下载中 %lu", (unsigned long)downloading);
    }
    if (paused > 0) {
        return hasStored
            ? LCLocalizedFormat(@"已暂停 %lu · 已存 %@", (unsigned long)paused, stored)
            : LCLocalizedFormat(@"已暂停 %lu", (unsigned long)paused);
    }
    if (hasStored) {
        return LCLocalizedFormat(@"已存 %@", stored);
    }
    return LCLocalized(@"暂无下载");
}

/// Compact right-side text for the Updates tab Downloads row: just the
/// stored size ("5 MB"), prefixed by active counts when present
/// ("下载中 1 · 5 MB"); "暂无下载" when empty. The full summary above
/// stays for Settings and VoiceOver.
static NSString *LCUpdaterDownloadsCompactSummary(void) {
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    NSUInteger downloading = 0;
    NSUInteger paused = 0;
    for (LCUpdaterAppDownload *download in [manager allDownloads]) {
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            downloading++;
        } else if (download.state == LCUpdaterAppDownloadStatePaused) {
            paused++;
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (downloading > 0) {
        [parts addObject:LCLocalizedFormat(@"下载中 %lu", (unsigned long)downloading)];
    }
    if (paused > 0) {
        [parts addObject:LCLocalizedFormat(@"已暂停 %lu", (unsigned long)paused)];
    }
    int64_t total = [manager totalArchivedBytes];
    NSString *stored = LCFormatSize(@(total));
    if (stored.length && total > 0) {
        [parts addObject:stored];
    }
    if (parts.count == 0) {
        return LCLocalized(@"暂无下载");
    }
    return [parts componentsJoinedByString:@" · "];
}

/// In-progress download row: name + version, status line, progress bar,
/// and two small text buttons (pause/resume + cancel/retry). These are
/// not the 68x30 install/update pills — those stay on install rows only.
@interface LCUpdaterDownloadCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) NSLayoutConstraint *progressHeight;
@property (nonatomic, strong) UIButton *primaryButton;
@property (nonatomic, strong) UIButton *secondaryButton;
@property (nonatomic, copy) void (^primaryHandler)(void);
@property (nonatomic, copy) void (^secondaryHandler)(void);
- (void)configureWithDownload:(LCUpdaterAppDownload *)download;
@end

@implementation LCUpdaterDownloadCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.numberOfLines = 2;
        _statusLabel.adjustsFontForContentSizeCategory = YES;
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        _progressView.translatesAutoresizingMaskIntoConstraints = NO;
        _primaryButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _primaryButton.titleLabel.font = LCScaledFont(14, UIFontWeightSemibold);
        _primaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_primaryButton addTarget:self action:@selector(handlePrimary) forControlEvents:UIControlEventTouchUpInside];
        _secondaryButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _secondaryButton.titleLabel.font = LCScaledFont(14, UIFontWeightRegular);
        [_secondaryButton setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
        _secondaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_secondaryButton addTarget:self action:@selector(handleSecondary) forControlEvents:UIControlEventTouchUpInside];
        [_primaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
        [_secondaryButton.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
        _progressHeight = [_progressView.heightAnchor constraintEqualToConstant:4];
        _progressHeight.active = YES;
        UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[_primaryButton, _secondaryButton]];
        buttons.axis = UILayoutConstraintAxisHorizontal;
        buttons.spacing = 16;
        buttons.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_statusLabel];
        [self.contentView addSubview:_progressView];
        [self.contentView addSubview:buttons];
        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_statusLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_statusLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_statusLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:4],
            [_progressView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_progressView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_progressView.topAnchor constraintEqualToAnchor:_statusLabel.bottomAnchor constant:8],
            [buttons.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [buttons.topAnchor constraintEqualToAnchor:_progressView.bottomAnchor constant:8],
            [buttons.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY]
        ]];
    }
    return self;
}
- (void)handlePrimary {
    if (self.primaryHandler) { self.primaryHandler(); }
}
- (void)handleSecondary {
    if (self.secondaryHandler) { self.secondaryHandler(); }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.primaryHandler = nil;
    self.secondaryHandler = nil;
    self.progressView.progress = 0;
}
- (void)configureWithDownload:(LCUpdaterAppDownload *)download {
    self.titleLabel.text = download.version.length
        ? [NSString stringWithFormat:@"%@ %@", download.appName, download.version]
        : download.appName;
    switch (download.state) {
        case LCUpdaterAppDownloadStateDownloading: {
            self.statusLabel.text = LCUpdaterDownloadProgressText(download);
            self.progressView.hidden = download.progress < 0;
            self.progressHeight.constant = download.progress < 0 ? 0 : 4;
            self.progressView.progress = (float)MAX(0, download.progress);
            [self.primaryButton setTitle:LCLocalized(@"暂停") forState:UIControlStateNormal];
            [self.secondaryButton setTitle:LCLocalized(@"取消") forState:UIControlStateNormal];
            break;
        }
        case LCUpdaterAppDownloadStatePaused: {
            NSString *received = LCFormatSize(@(download.receivedBytes));
            NSString *expected = LCFormatSize(@(download.expectedBytes));
            self.statusLabel.text = (received.length && expected.length)
                ? LCLocalizedFormat(@"已暂停 · %@ / %@", received, expected)
                : LCLocalized(@"已暂停");
            self.progressView.hidden = download.progress < 0;
            self.progressHeight.constant = download.progress < 0 ? 0 : 4;
            self.progressView.progress = (float)MAX(0, download.progress);
            [self.primaryButton setTitle:LCLocalized(@"继续") forState:UIControlStateNormal];
            [self.secondaryButton setTitle:LCLocalized(@"取消") forState:UIControlStateNormal];
            break;
        }
        case LCUpdaterAppDownloadStateFailed: {
            self.statusLabel.text = download.errorMessage.length
                ? LCLocalizedFormat(@"下载失败：%@", download.errorMessage)
                : LCLocalized(@"下载失败");
            self.progressView.hidden = YES;
            self.progressHeight.constant = 0;
            [self.primaryButton setTitle:LCLocalized(@"重试") forState:UIControlStateNormal];
            [self.secondaryButton setTitle:LCLocalized(@"取消") forState:UIControlStateNormal];
            break;
        }
        default: {
            self.statusLabel.text = nil;
            self.progressView.hidden = YES;
            self.progressHeight.constant = 0;
            [self.primaryButton setTitle:@"" forState:UIControlStateNormal];
            [self.secondaryButton setTitle:@"" forState:UIControlStateNormal];
            break;
        }
    }
}
@end

static UIViewController *LCUpdaterPluginPresentableController(UIViewController *preferred) {
    if (!preferred) {
        return nil;
    }
    UIViewController *root = preferred.tabBarController ?: preferred.navigationController ?: preferred;
    if (!root.isViewLoaded || !root.view.window) {
        return nil;
    }
    if ([root isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)root).selectedViewController;
        UINavigationController *nav = [selected isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)selected
            : selected.navigationController;
        return nav.topViewController ?: selected;
    }
    if ([root isKindOfClass:[UINavigationController class]]) {
        return ((UINavigationController *)root).topViewController;
    }
    return root;
}

static void LCUpdaterPresentAlertRetrying(UIViewController *preferred,
                                          UIAlertController *alert,
                                          NSUInteger attempt) {
    UIViewController *presenter = LCUpdaterPluginPresentableController(preferred);
    if (!presenter) {
        LCUpdaterLog(@"Delete result alert skipped (plugin UI is no longer visible)");
        return;
    }
    if (presenter.presentedViewController &&
        !presenter.presentedViewController.isBeingDismissed &&
        attempt < 3) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            LCUpdaterPresentAlertRetrying(preferred, alert, attempt + 1);
        });
        return;
    }
    if (presenter.presentedViewController) {
        LCUpdaterLog(@"Delete result alert skipped (another modal is presented)");
        return;
    }
    [presenter presentViewController:alert animated:YES completion:nil];
}

static void LCUpdaterPresentAlertFromController(UIViewController *preferred, UIAlertController *alert) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCUpdaterPresentAlertRetrying(preferred, alert, 0);
    });
}

@interface LCUpdaterDownloadsViewController : UITableViewController
@end

@implementation LCUpdaterDownloadsViewController {
    NSArray<LCUpdaterAppDownload *> *_downloads;
    NSArray<LCUpdaterArchivedIPA *> *_archives;
    NSMutableSet<NSString *> *_deletingPaths;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    _deletingPaths = [NSMutableSet set];
    self.title = LCLocalized(@"下载");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self.tableView registerClass:[LCUpdaterDownloadCell class] forCellReuseIdentifier:@"download"];
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 88;
    [self reloadFromManager];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsDidChange:) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[LCUpdaterAppDownloadManager sharedManager] reconcileInstallHandoffs];
    [self reloadFromManager];
}
- (void)downloadsDidChange:(__unused NSNotification *)note {
    if (!self.isViewLoaded) {
        return;
    }
    [self reloadFromManager];
}
- (void)reloadFromManager {
    LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
    _downloads = [manager allDownloads];
    _archives = [manager archivedIPAs];
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // 0: in progress, 1: archived, 2: clear all (only when archives exist).
    return _archives.count > 0 ? 3 : 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return MAX(1, (NSInteger)_downloads.count);
    }
    if (section == 1) {
        return MAX(1, (NSInteger)_archives.count);
    }
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"进行中");
    }
    if (section == 1) {
        return LCLocalized(@"已下载");
    }
    return nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1 && _archives.count > 0) {
        int64_t total = [[LCUpdaterAppDownloadManager sharedManager] totalArchivedBytes];
        NSString *size = LCFormatSize(@(total));
        if (size.length) {
            NSUInteger keep = LCUpdaterAppArchiveKeepCount();
            if (keep == 0) {
                return LCLocalizedFormat(@"共 %@，安装成功后自动删除对应 IPA；失败、取消或暂时无法确认时会保留。总量上限 2 GB，超出时自动删除最旧的文件。", size);
            }
            return LCLocalizedFormat(@"共 %@，每个应用保留最近 %lu 份，总量上限 2 GB，超出时自动删除最旧的文件。", size, (unsigned long)keep);
        }
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        if (_downloads.count == 0) {
            LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
            [empty configureSymbol:@"arrow.down.circle" title:LCLocalized(@"暂无进行中的下载") detail:LCLocalized(@"在更新页点“更新”后，下载会在这里显示进度。") actionTitle:nil];
            return empty;
        }
        LCUpdaterDownloadCell *cell = [tableView dequeueReusableCellWithIdentifier:@"download" forIndexPath:indexPath];
        LCUpdaterAppDownload *download = _downloads[indexPath.row];
        [cell configureWithDownload:download];
        __weak typeof(self) weakSelf = self;
        cell.primaryHandler = ^{
            LCUpdaterDownloadsViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
            if (download.state == LCUpdaterAppDownloadStateDownloading) {
                [manager pauseDownload:download];
            } else {
                [manager resumeDownload:download];
            }
            [controller reloadFromManager];
        };
        cell.secondaryHandler = ^{
            LCUpdaterDownloadsViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [[LCUpdaterAppDownloadManager sharedManager] cancelDownload:download];
            [controller reloadFromManager];
        };
        return cell;
    }
    if (indexPath.section == 1) {
        if (_archives.count == 0) {
            LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
            [empty configureSymbol:@"tray.and.arrow.down" title:LCLocalized(@"暂无已下载的 IPA") detail:LCLocalized(@"下载完成的 IPA 会保存在这里，之后不用重新下载就能安装或回退到旧版本。") actionTitle:nil];
            return empty;
        }
        LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
        LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
        [cell configureTitle:archived.appName
                 versionFrom:nil
                   versionTo:archived.version
               emphasizeNew:NO
                  secondary:nil
                     source:nil
                actionTitle:LCLocalized(@"安装")
                actionStyle:LCPillStylePrimary];
        NSMutableArray<NSString *> *meta = [NSMutableArray array];
        NSString *size = LCFormatSize(@(archived.size));
        if (size.length) {
            [meta addObject:size];
        }
        NSString *date = LCFormatDate(archived.modifiedDate);
        if (date.length) {
            [meta addObject:date];
        }
        [cell setMetaText:[meta componentsJoinedByString:@" · "]];
        [cell setActionAccessibilityLabel:LCLocalizedFormat(@"安装 %@ %@", archived.appName, archived.version)];
        __weak typeof(self) weakSelf = self;
        cell.actionHandler = ^{
            LCUpdaterDownloadsViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [controller installArchivedIPA:archived];
        };
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"clear"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"clear"];
    }
    cell.textLabel.text = LCLocalized(@"清空全部下载");
    cell.textLabel.textColor = [UIColor systemRedColor];
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    // Swipe to delete an archived IPA (the in-progress rows have their
    // own Cancel button; the Clear All row is not deletable).
    return indexPath.section == 1 && _archives.count > 0;
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete || indexPath.section != 1 || indexPath.row >= (NSInteger)_archives.count) {
        return;
    }
    LCUpdaterArchivedIPA *archived = _archives[indexPath.row];
    [self deleteArchivedIPA:archived];
}
- (void)clearDeletingPath:(NSString *)path {
    if (path.length) {
        [_deletingPaths removeObject:path];
    }
}
- (void)deleteArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    if (!archived.filePath.length || [_deletingPaths containsObject:archived.filePath]) {
        return;
    }
    [_deletingPaths addObject:archived.filePath];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterAppDownloadManager sharedManager] deleteArchivedIPA:archived completion:^(NSError *error) {
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [controller clearDeletingPath:archived.filePath];
        [controller reloadFromManager];
        if (error) {
            [controller presentArchiveDeleteError:error forArchived:archived];
        }
    }];
}
- (void)presentArchiveDeleteError:(NSError *)error forArchived:(LCUpdaterArchivedIPA *)archived {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"无法删除 IPA")
                                                                   message:error.localizedDescription
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
    BOOL retryable = [error.domain isEqualToString:LCUpdaterAppDownloadsDeleteErrorDomain] &&
        (error.code == LCUpdaterAppDownloadsDeleteErrorBusy || error.code == LCUpdaterAppDownloadsDeleteErrorFailed);
    if (retryable && archived) {
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"重试") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [weakSelf deleteArchivedIPA:archived];
        }]];
    }
    LCUpdaterPresentAlertFromController(self, alert);
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2) {
        [self confirmClearAll];
    }
}
/// Install (or roll back to) an archived IPA: confirm first, then the
/// same file:// handoff as a fresh download. LiveContainer does the
/// replace and shows its own replace dialog; the plugin never swaps
/// .app folders itself.
- (void)installArchivedIPA:(LCUpdaterArchivedIPA *)archived {
    if (!archived.filePath.length) {
        return;
    }
    NSURL *fileURL = [NSURL fileURLWithPath:archived.filePath];
    NSString *installedVersion = nil;
    UIImage *installedIcon = nil;
    LCUpdaterSnapshot *snapshot = [LCUpdaterService sharedService].latestSnapshot;
    if (archived.bundleIdentifier.length) {
        for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
            if ([app.bundleIdentifier isEqualToString:archived.bundleIdentifier]) {
                installedVersion = app.version;
                installedIcon = app.icon;
                break;
            }
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterConfirmInstall(self, archived.appName, installedVersion, archived.version, nil, nil, LCLocalized(@"安装"), nil, installedIcon, ^{
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterAppDownloadManager *manager = [LCUpdaterAppDownloadManager sharedManager];
        NSDictionary *entry = [manager archiveIndexEntryForFileName:archived.fileName];
        NSString *handoffBundle = archived.bundleIdentifier.length
            ? archived.bundleIdentifier
            : LCSafeString(entry[@"bundleIdentifier"]);
        NSNumber *expectedSize = LCSafeNumber(entry[@"actualSize"]) ?: LCSafeNumber(entry[@"size"]);
        NSString *expectedSHA = LCSafeString(entry[@"actualSHA256"]) ?: LCSafeString(entry[@"sha256"]);
        [manager verifyArchivedFileAtPath:archived.filePath
                             expectedSize:expectedSize
                           expectedSHA256:expectedSHA
                               completion:^(BOOL valid) {
            LCUpdaterDownloadsViewController *strongController = weakSelf;
            if (!strongController) {
                return;
            }
            if (valid) {
                [manager beginInstallHandoffForPath:archived.filePath bundleIdentifier:handoffBundle];
                LCUpdaterLog(@"Install handoff (archived, Downloads page): %@ %@ -> %@", archived.appName, archived.version, archived.filePath);
                LCDismissAndInstall(strongController, fileURL);
                return;
            }
            // S1: the archived file no longer matches its download
            // record — delete it and say so instead of installing it.
            LCUpdaterLog(@"Archived IPA failed verification, deleting: %@", archived.filePath);
            [manager deleteArchivedFileAtPath:archived.filePath completion:^(NSError *deleteError) {
                LCUpdaterDownloadsViewController *reloadController = weakSelf;
                if (reloadController) {
                    [reloadController reloadFromManager];
                    NSString *message = deleteError
                        ? LCLocalizedFormat(@"该 IPA 文件与下载记录不一致，且未能删除：%@", deleteError.localizedDescription)
                        : LCLocalized(@"该 IPA 文件与下载记录不一致，已删除，请重新下载。");
                    UIAlertController *damaged = [UIAlertController alertControllerWithTitle:LCLocalized(@"下载文件已损坏")
                                                                                     message:message
                                                                              preferredStyle:UIAlertControllerStyleAlert];
                    [damaged addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                    LCUpdaterPresentAlertFromController(reloadController, damaged);
                }
            }];
        }];
    });
}
- (void)confirmClearAll {
    __weak typeof(self) weakSelf = self;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"清空全部下载？")
                                                                   message:LCLocalized(@"将删除所有可删除的已下载 IPA；仍在安装保护中的文件会保留并说明原因。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"清空") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterDownloadsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterAppDownloadManager sharedManager] clearAllArchivesWithCompletion:^(NSUInteger deletedCount, NSArray<NSString *> *skippedMessages) {
            LCUpdaterDownloadsViewController *strongController = weakSelf;
            if (!strongController) {
                return;
            }
            [strongController reloadFromManager];
            if (skippedMessages.count > 0) {
                NSString *details = LCUpdaterTruncatedNameList(skippedMessages);
                NSString *message = deletedCount > 0
                    ? LCLocalizedFormat(@"已删除 %lu 个文件，以下文件未删除：\n%@", (unsigned long)deletedCount, details)
                    : LCLocalizedFormat(@"以下文件未删除：\n%@", details);
                NSString *title = deletedCount > 0
                    ? LCLocalized(@"部分文件未删除")
                    : LCLocalized(@"无法删除 IPA");
                UIAlertController *partial = [UIAlertController alertControllerWithTitle:title
                                                                                 message:message
                                                                          preferredStyle:UIAlertControllerStyleAlert];
                [partial addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentAlertFromController(strongController, partial);
            }
        }];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

#pragma mark - Updates tab

static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query);
static void LCApplyBrowseButtonFont(UIButtonConfiguration *config);

/// Update page, rebuilt to mirror Installed/Sources (Hui 2026-12-17):
/// count + sort/layout capsule toolbar, list/grid/card layouts
/// sharing the browse layout preference. Data is guest-app updates
/// only (snapshot.updates), so there is no category pill row.
/// Downloads stays as a row in the top stack, reachable in every layout.
@interface LCUpdaterUpdatesViewController : UIViewController <UISearchResultsUpdating,
    UITableViewDataSource, UITableViewDelegate,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@end

@implementation LCUpdaterUpdatesViewController {
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UISearchController *_search;
    BOOL _sortByName;
    LCUpdaterBrowseLayout _layout;
    id<LCUpdaterPreferenceStorage> _preferenceStorage;
    NSArray<LCAppUpdateMatch *> *_items;
    UIView *_headerContainer;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UIButton *_downloadsButton;
    UILabel *_downloadsSummaryLabel;
    UILabel *_updatesCountLabel;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
}
- (void)loadView {
    self.view = [[LCUpdaterExpandedHitRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"更新");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    self.navigationItem.rightBarButtonItem =
        LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"刷新"), self, @selector(manualRefresh));
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.automaticallyShowsCancelButton = YES;
    _search.searchBar.placeholder = LCLocalized(@"搜索应用、包名或来源");
    _search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = YES;
    self.definesPresentationContext = YES;
    _preferenceStorage =
        [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    _layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    _items = @[];

    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    UIView *toolbar = [[UIView alloc] init];
    toolbar.translatesAutoresizingMaskIntoConstraints = NO;
    [toolbar addSubview:_sortLayoutControl];
    // Section-header row: count label left (aligned with the Downloads
    // card margin), sort/layout control right — without a pill row the
    // control alone floating right looked orphaned.
    _updatesCountLabel = [[UILabel alloc] init];
    _updatesCountLabel.font = LCScaledFont(13, UIFontWeightSemibold);
    _updatesCountLabel.textColor = [UIColor secondaryLabelColor];
    _updatesCountLabel.adjustsFontForContentSizeCategory = YES;
    _updatesCountLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [toolbar addSubview:_updatesCountLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_updatesCountLabel.leadingAnchor constraintEqualToAnchor:toolbar.leadingAnchor constant:16],
        [_updatesCountLabel.centerYAnchor constraintEqualToAnchor:toolbar.centerYAnchor],
        [_updatesCountLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_sortLayoutControl.leadingAnchor constant:-8],
        [_sortLayoutControl.trailingAnchor constraintEqualToAnchor:toolbar.trailingAnchor constant:-16],
        [_sortLayoutControl.centerYAnchor constraintEqualToAnchor:toolbar.centerYAnchor],
        [toolbar.heightAnchor constraintEqualToConstant:32]
    ]];
    // Downloads entry (1.5.17), kept in the top stack so every layout
    // can reach it; summary refreshes on download changes.
    _downloadsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _downloadsButton.translatesAutoresizingMaskIntoConstraints = NO;
    // List-row alignment: icon + title/subtitle pinned left, chevron
    // right — UIButtonConfiguration otherwise centers the group.
    _downloadsButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [_downloadsButton addTarget:self action:@selector(openDownloads)
               forControlEvents:UIControlEventTouchUpInside];
    UIImageView *downloadsChevron = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"chevron.right"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
    downloadsChevron.tintColor = [UIColor tertiaryLabelColor];
    downloadsChevron.contentMode = UIViewContentModeScaleAspectFit;
    downloadsChevron.userInteractionEnabled = NO;
    downloadsChevron.translatesAutoresizingMaskIntoConstraints = NO;
    [_downloadsButton addSubview:downloadsChevron];
    [NSLayoutConstraint activateConstraints:@[
        [downloadsChevron.trailingAnchor constraintEqualToAnchor:_downloadsButton.trailingAnchor constant:-16],
        [downloadsChevron.centerYAnchor constraintEqualToAnchor:_downloadsButton.centerYAnchor],
        [downloadsChevron.widthAnchor constraintEqualToConstant:12],
        [downloadsChevron.heightAnchor constraintEqualToConstant:16]
    ]];
    _downloadsSummaryLabel = [[UILabel alloc] init];
    _downloadsSummaryLabel.font = [UIFont systemFontOfSize:13];
    _downloadsSummaryLabel.textColor = [UIColor secondaryLabelColor];
    _downloadsSummaryLabel.textAlignment = NSTextAlignmentRight;
    _downloadsSummaryLabel.adjustsFontForContentSizeCategory = YES;
    _downloadsSummaryLabel.userInteractionEnabled = NO;
    _downloadsSummaryLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_downloadsButton addSubview:_downloadsSummaryLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_downloadsSummaryLabel.trailingAnchor constraintEqualToAnchor:downloadsChevron.leadingAnchor constant:-6],
        [_downloadsSummaryLabel.centerYAnchor constraintEqualToAnchor:_downloadsButton.centerYAnchor],
        [_downloadsSummaryLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:_downloadsButton.leadingAnchor constant:140]
    ]];
    UIView *downloadsWrap = [[UIView alloc] init];
    downloadsWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [downloadsWrap addSubview:_downloadsButton];
    [NSLayoutConstraint activateConstraints:@[
        [_downloadsButton.leadingAnchor constraintEqualToAnchor:downloadsWrap.leadingAnchor constant:16],
        [_downloadsButton.trailingAnchor constraintEqualToAnchor:downloadsWrap.trailingAnchor constant:-16],
        [_downloadsButton.topAnchor constraintEqualToAnchor:downloadsWrap.topAnchor],
        [_downloadsButton.bottomAnchor constraintEqualToAnchor:downloadsWrap.bottomAnchor],
        [_downloadsButton.heightAnchor constraintEqualToConstant:52]
    ]];
    [self refreshDownloadsButton];
    UIStackView *topStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _headerContainer, downloadsWrap, toolbar]];
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 6;
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topStack];
    _topCollapser = [[LCUpdaterTopBarCollapser alloc] initWithStack:topStack hostView:self.view];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _tableView.rowHeight = UITableViewAutomaticDimension;
    _tableView.estimatedRowHeight = 88;
    [_tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [_tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _tableRefresh = [[UIRefreshControl alloc] init];
    [_tableRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = _tableRefresh;
    [self.view addSubview:_tableView];

    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.sectionInset = UIEdgeInsetsMake(12, 16, 16, 16);
    flow.minimumLineSpacing = 12;
    flow.minimumInteritemSpacing = 12;
    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _collectionView.alwaysBounceVertical = YES;
    [_collectionView registerClass:[LCUpdaterBrowseGridCell class] forCellWithReuseIdentifier:@"grid"];
    [_collectionView registerClass:[LCUpdaterBrowseCardCell class] forCellWithReuseIdentifier:@"card"];
    _collectionRefresh = [[UIRefreshControl alloc] init];
    [_collectionRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _collectionRefresh;
    [self.view addSubview:_collectionView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4],
        [topStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.topAnchor constraintEqualToAnchor:topStack.bottomAnchor constant:4],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_collectionView.topAnchor constraintEqualToAnchor:topStack.bottomAnchor constant:4],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    [self refreshControlMenus];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    if (!_snapshot) {
        [self manualRefresh];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsDidChange:) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
}
- (void)refreshDownloadsButton {
    UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
    config.background.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    config.baseForegroundColor = [UIColor labelColor];
    config.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    config.contentInsets = NSDirectionalEdgeInsetsMake(0, 16, 0, 36);
    config.image = [UIImage systemImageNamed:@"arrow.down.circle"];
    config.imagePlacement = NSDirectionalRectEdgeLeading;
    config.imagePadding = 10;
    config.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightRegular];
    NSString *summary = LCUpdaterDownloadsSummary();
    config.title = LCLocalized(@"下载");
    config.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated = [attributes mutableCopy];
            updated[NSFontAttributeName] = [UIFont systemFontOfSize:17];
            return updated;
        };
    _downloadsButton.configuration = config;
    _downloadsSummaryLabel.text = LCUpdaterDownloadsCompactSummary();
    _downloadsButton.accessibilityLabel = summary.length
        ? [NSString stringWithFormat:@"%@，%@", LCLocalized(@"下载"), summary]
        : LCLocalized(@"下载");
}
- (void)openDownloads {
    LCUpdaterDownloadsViewController *page = [[LCUpdaterDownloadsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)downloadsDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self refreshDownloadsButton];
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_topCollapser expandAnimated:NO];
    LCUpdaterBrowseLayout layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    if (layout != _layout) {
        _layout = layout;
        [self refreshControlMenus];
        [self reloadContent];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        [self refreshWarningHeader];
        [_collectionView.collectionViewLayout invalidateLayout];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    [_tableRefresh endRefreshing];
    [_collectionRefresh endRefreshing];
    [self rebuildItems];
    [self refreshWarningHeader];
    [self reloadContent];
    NSUInteger count = snapshot.updateCount;
    self.tabBarItem.badgeValue = count > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)count] : nil;
}
- (void)refreshWarningHeader {
    for (UIView *subview in [_headerContainer.subviews copy]) {
        [subview removeFromSuperview];
    }
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(self.view.bounds.size.width, _snapshot, nil,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        YES);
    if (!header) {
        _headerContainer.hidden = YES;
        return;
    }
    _headerContainer.hidden = NO;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerContainer addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:_headerContainer.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:_headerContainer.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:_headerContainer.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:_headerContainer.bottomAnchor]
    ]];
}
- (void)openSourceManagement {
    LCUpdaterOpenSourceManagement(self.tabBarController);
}
- (void)rebuildItems {
    NSString *query = LCUpdaterNormalizeBrowseQuery(_search.searchBar.text);
    NSMutableArray<LCAppUpdateMatch *> *items = [NSMutableArray array];
    for (LCAppUpdateMatch *match in _snapshot.updates ?: @[]) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [items addObject:match]; }
    }
    if (_sortByName) {
        [items sortUsingComparator:^NSComparisonResult(LCAppUpdateMatch *a, LCAppUpdateMatch *b) {
            return [a.installed.displayName localizedStandardCompare:b.installed.displayName];
        }];
    }
    _items = items;
    _updatesCountLabel.text = LCLocalizedFormat(@"可更新 · %lu", (unsigned long)_items.count);
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    if (_search.isActive) {
        [_topCollapser expandAnimated:YES];
        return;
    }
    [_topCollapser handleScrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDragging:scrollView
                             willDecelerate:decelerate
                                   velocity:[scrollView.panGestureRecognizer
                                       velocityInView:scrollView]];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
}
- (void)reloadContent {
    BOOL showTable = _layout == LCUpdaterBrowseLayoutList || _items.count == 0;
    _tableView.hidden = !showTable;
    _collectionView.hidden = showTable;
    if (@available(iOS 15.0, *)) {
        if (@available(iOS 15.0, *)) { [self setContentScrollView:showTable ? _tableView : _collectionView forEdge:NSDirectionalRectEdgeTop]; }
    }
    [_tableView reloadData];
    [_collectionView reloadData];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self rebuildItems];
    [self reloadContent];
}
- (void)manualRefresh {
    if (!_tableView.hidden) {
        [_tableRefresh beginRefreshing];
    } else if (!_collectionView.hidden) {
        [_collectionRefresh beginRefreshing];
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUpdatesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
#pragma mark - Toolbar
- (NSString *)layoutTitle:(LCUpdaterBrowseLayout)layout {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3: return LCLocalized(@"3 列网格");
        case LCUpdaterBrowseLayoutGrid4: return LCLocalized(@"4 列网格");
        case LCUpdaterBrowseLayoutCards: return LCLocalized(@"横排卡片");
        case LCUpdaterBrowseLayoutList:
        default: return LCLocalized(@"列表");
    }
}
- (void)refreshControlMenus {
    __weak typeof(self) weakSelf = self;
    NSArray<NSString *> *sortTitles = @[LCLocalized(@"默认排序"), LCLocalized(@"名称 A–Z")];
    NSMutableArray<UIMenuElement *> *sortActions = [NSMutableArray array];
    for (NSInteger i = 0; i < 2; i++) {
        BOOL byName = i == 1;
        UIAction *action = [UIAction actionWithTitle:sortTitles[i]
                                               image:[UIImage systemImageNamed:byName ? @"textformat.abc" : @"arrow.up.arrow.down"]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            LCUpdaterUpdatesViewController *controller = weakSelf;
            if (controller && controller->_sortByName != byName) {
                controller->_sortByName = byName;
                LCUpdaterLightHaptic();
                [controller refreshControlMenus];
                [controller rebuildItems];
                [controller reloadContent];
            }
        }];
        action.state = _sortByName == byName ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    _sortLayoutControl.sortButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"排序") children:sortActions];
    [_sortLayoutControl setSortSymbol:@"arrow.up.arrow.down"
                                value:sortTitles[_sortByName ? 1 : 0]];
    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList), @(LCUpdaterBrowseLayoutGrid3),
                                     @(LCUpdaterBrowseLayoutGrid4), @(LCUpdaterBrowseLayoutCards)];
    NSArray<NSString *> *layoutSymbols = @[@"list.bullet", @"square.grid.3x3.fill",
                                           @"square.grid.4x3.fill", @"rectangle.stack.fill"];
    NSMutableArray<UIMenuElement *> *layoutActions = [NSMutableArray array];
    for (NSUInteger i = 0; i < layouts.count; i++) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)layouts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self layoutTitle:layout]
                                               image:[UIImage systemImageNamed:layoutSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            LCUpdaterUpdatesViewController *controller = weakSelf;
            if (controller && controller->_layout != layout) {
                controller->_layout = layout;
                LCUpdaterSaveBrowseLayout(controller->_preferenceStorage, layout);
                LCUpdaterLightHaptic();
                [controller refreshControlMenus];
                [controller reloadContent];
            }
        }];
        action.state = layout == _layout ? UIMenuElementStateOn : UIMenuElementStateOff;
        [layoutActions addObject:action];
    }
    _sortLayoutControl.layoutButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"布局") children:layoutActions];
    [_sortLayoutControl setLayoutSymbol:layoutSymbols[(NSUInteger)_layout]
                                  value:[self layoutTitle:_layout]];
}
#pragma mark - Item presentation
- (void)openVersionsForMatch:(LCAppUpdateMatch *)match {
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:match.installed.displayName.length ? match.installed.displayName : LCLocalized(@"历史版本")
                                                                                        installed:match.installed
                                                                                         versions:match.allVersions
                                                                                            match:match
                                                                                 bundleIdentifier:match.installed.bundleIdentifier
                                                                                          iconURL:match.sourceApp.iconURL];
    page.appDescription = match.sourceApp.appDescription;
    page.appSubtitle = match.sourceApp.subtitle;
    [self.navigationController pushViewController:page animated:YES];
}
- (void)installMatch:(LCAppUpdateMatch *)match
          resolution:(LCUpdaterTargetResolution *)resolution
              target:(LCSourceVersion *)target
        targetVersion:(NSString *)targetVersion
               title:(NSString *)title
            identity:(LCUpdaterSourceDisplayIdentity *)identity {
    if (!resolution.hasAllowedDownload || !target) {
        return;
    }
    LCUpdaterDownloadThenInstallWithSourceIdentity(self,
                                                   match.installed.displayName,
                                                   match.installed.version,
                                                   targetVersion,
                                                   target,
                                                   match.installed.bundleIdentifier,
                                                   title,
                                                   identity,
                                                   match.sourceApp.iconURL,
                                                   match.installed.icon);
}
#pragma mark - Table
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _items.count > 0 ? (NSInteger)_items.count : 1;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        __weak typeof(self) weakSelf = self;
        if (!_snapshot) {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"正在检查更新") detail:LCLocalized(@"正在读取已安装应用和软件源…") actionTitle:nil];
        } else if (_snapshot.jsonStatuses.count == 0 && _snapshot.gitHubStatuses.count == 0) {
            [empty configureSymbol:@"tray.and.arrow.down" title:LCLocalized(@"还没有软件源") detail:LCLocalized(@"添加 JSON 源或 GitHub 仓库后即可检查更新。") actionTitle:LCLocalized(@"添加软件源")];
            empty.actionHandler = ^{
                LCUpdaterPresentAddSource(weakSelf);
            };
        } else if (LCUpdaterNormalizeBrowseQuery(_search.searchBar.text).length > 0) {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"没有匹配的应用") detail:LCLocalized(@"清空搜索或换一个关键词。") actionTitle:nil];
        } else if (LCUpdaterSourceWarningCount(_snapshot) > 0) {
            [empty configureSymbol:@"exclamationmark.triangle" title:LCLocalized(@"软件源状态有异常") detail:LCLocalized(@"部分源无法读取或已回退缓存，更新结果可能不是最新。") actionTitle:LCLocalized(@"查看源管理")];
            empty.actionHandler = ^{
                [weakSelf openSourceManagement];
            };
        } else {
            [empty configureSymbol:@"checkmark.circle" title:LCLocalized(@"暂无可用更新") detail:LCLocalized(@"没有应用需要更新，或还没有匹配到软件源。") actionTitle:LCLocalized(@"刷新检查")];
            empty.actionHandler = ^{
                [weakSelf manualRefresh];
            };
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCAppUpdateMatch *match = _items[indexPath.row];
    if (match.installed.icon) {
        [cell applyIcon:match.installed.icon];
    } else {
        [cell applyIconURL:match.sourceApp.iconURL];
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(match);
    LCSourceVersion *latest = LCUpdaterTargetVersionForResolution(resolution);
    NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, match.installed.version ?: @"?");
    NSString *actionTitle = LCUpdaterResolutionActionTitle(resolution);
    [cell configureTitle:match.installed.displayName
             versionFrom:match.installed.version ?: @"?"
               versionTo:targetVersion
           emphasizeNew:resolution.hasUpdate
              secondary:nil
                 source:nil
            actionTitle:actionTitle
            actionStyle:LCUpdaterResolutionActionStyle(resolution)];
    [cell setActionEnabled:YES];
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(latest.size);
    if (size.length) { [meta addObject:size]; }
    NSString *date = LCFormatDate(latest.releaseDate);
    if (date.length) { [meta addObject:date]; }
    [cell setMetaText:[meta componentsJoinedByString:@" · "]];
    LCUpdaterSourceDisplayIdentity *sourceIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap);
    [cell setActionAccessibilityLabel:
        LCUpdaterInstallAccessibilityLabel(resolution, match.installed.displayName,
                                           targetVersion, sourceIdentity)];
    [cell.actionButton setAccessibilityHint:LCUpdaterInstallAccessibilityHint()];
    __weak typeof(self) weakSelf = self;
    cell.actionHandler = ^{
        [weakSelf installMatch:match resolution:resolution target:latest
                 targetVersion:targetVersion title:actionTitle identity:sourceIdentity];
    };
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < (NSInteger)_items.count) {
        [self openVersionsForMatch:_items[indexPath.row]];
    }
}
#pragma mark - Collection
- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_items.count;
}
- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    LCAppUpdateMatch *match = _items[indexPath.item];
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(match);
    LCSourceVersion *latest = LCUpdaterTargetVersionForResolution(resolution);
    NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, match.installed.version ?: @"?");
    NSString *actionTitle = LCUpdaterResolutionActionTitle(resolution);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap);
    NSString *status = LCLocalizedFormat(@"更新到 %@", targetVersion);
    __weak typeof(self) weakSelf = self;
    if (_layout == LCUpdaterBrowseLayoutCards) {
        LCUpdaterBrowseCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"card" forIndexPath:indexPath];
        NSString *subtitle = [NSString stringWithFormat:@"%@ → %@",
                              match.installed.version ?: @"?", targetVersion];
        [cell configureName:match.installed.displayName
                    version:targetVersion
                   subtitle:subtitle
                     source:identity.wideDisplayName
    detailsAccessibilityLabel:LCLocalizedFormat(@"%@，%@", match.installed.displayName, status)
                actionTitle:actionTitle
                actionStyle:LCUpdaterResolutionActionStyle(resolution)
    installAccessibilityLabel:LCUpdaterInstallAccessibilityLabel(resolution, match.installed.displayName,
                                                                  targetVersion, identity)
                    iconURL:match.installed.icon ? nil : match.sourceApp.iconURL
                       icon:match.installed.icon];
        cell.detailsHandler = ^{ [weakSelf openVersionsForMatch:match]; };
        cell.actionHandler = ^{
            [weakSelf installMatch:match resolution:resolution target:latest
                     targetVersion:targetVersion title:actionTitle identity:identity];
        };
        return cell;
    }
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid" forIndexPath:indexPath];
    [cell configureName:match.installed.displayName
                version:match.installed.version ?: @"?"
                 status:[NSString stringWithFormat:@"→ %@",
                         LCUpdaterGridPlainVersion(resolution, targetVersion)]
                iconURL:match.installed.icon ? nil : match.sourceApp.iconURL
                   icon:match.installed.icon];
    [cell setDetailsAccessibilityLabel:LCLocalizedFormat(@"%@，%@", match.installed.displayName, status)];
    cell.detailsHandler = ^{ [weakSelf openVersionsForMatch:match]; };
    return cell;
}
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < (NSInteger)_items.count) {
        [self openVersionsForMatch:_items[indexPath.item]];
    }
}
- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat available = collectionView.bounds.size.width - 32;
    if (_layout == LCUpdaterBrowseLayoutCards) {
        return CGSizeMake(MAX(available, 1), 104);
    }
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat width = floor((available - spacing) / (CGFloat)columns);
    return CGSizeMake(MAX(width, 1), LCUpdaterGridCellHeight());
}
@end

#pragma mark - Installed tab

static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query) {
    if (query.length == 0) {
        return YES;
    }
    NSString *field = LCUpdaterNormalizeBrowseSearchableField(value).lowercaseString;
    return field.length > 0 && [field containsString:query];
}

static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query) {
    NSString *normalized = LCUpdaterNormalizeBrowseQuery(query).lowercaseString;
    return LCUpdaterStringContainsQuery(match.installed.displayName, normalized) ||
           LCUpdaterStringContainsQuery(match.installed.bundleIdentifier, normalized) ||
           LCUpdaterStringContainsQuery(match.sourceApp.sourceName, normalized);
}

static void LCApplyBrowseButtonFont(UIButtonConfiguration *config);
static CGFloat LCUpdaterMeasuredTextHeight(NSString *text, UIFont *font,
                                           CGFloat width, NSUInteger maxLines);

typedef NS_ENUM(NSInteger, LCUpdaterInstalledFilter) {
    LCUpdaterInstalledFilterAll = 0,
    LCUpdaterInstalledFilterUpdates,
    LCUpdaterInstalledFilterLatest,
    LCUpdaterInstalledFilterUnmatched,
};

@interface LCUpdaterInstalledViewController : UIViewController <UISearchResultsUpdating,
    UITableViewDataSource, UITableViewDelegate,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@end

@interface LCUpdaterInstalledManageViewController : UITableViewController
- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch * _Nullable)match;
@end

/// Installed page, rebuilt to mirror Sources: status filter pills,
/// one-row sort/layout/count toolbar, list/grid/card layouts sharing
/// the browse layout preference. Tap opens version history; the list
/// Manage pill and long-press context menu open the Manage page.
@implementation LCUpdaterInstalledViewController {
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UISearchController *_search;
    LCUpdaterInstalledFilter _filter;
    BOOL _sortByName;
    LCUpdaterBrowseLayout _layout;
    id<LCUpdaterPreferenceStorage> _preferenceStorage;
    NSArray *_items;
    NSUInteger _counts[4];
    UIView *_headerContainer;
    UIScrollView *_pillScrollView;
    UIStackView *_pillStack;
    NSMutableArray<UIButton *> *_pillButtons;
    NSMutableArray<NSLayoutConstraint *> *_pillWidths;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
}
- (void)loadView {
    self.view = [[LCUpdaterExpandedHitRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"已安装");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"刷新"), self, @selector(manualRefresh));
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.automaticallyShowsCancelButton = YES;
    _search.searchBar.placeholder = LCLocalized(@"搜索应用、包名或来源");
    _search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = YES;
    self.definesPresentationContext = YES;
    _preferenceStorage =
        [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    _layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    _items = @[];
    _pillButtons = [NSMutableArray array];
    _pillWidths = [NSMutableArray array];

    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;
    _pillScrollView = [[UIScrollView alloc] init];
    _pillScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _pillScrollView.showsHorizontalScrollIndicator = NO;
    _pillScrollView.alwaysBounceHorizontal = NO;
    _pillScrollView.directionalLockEnabled = YES;
    _pillStack = [[UIStackView alloc] init];
    _pillStack.axis = UILayoutConstraintAxisHorizontal;
    _pillStack.spacing = 8;
    _pillStack.alignment = UIStackViewAlignmentCenter;
    _pillStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_pillScrollView addSubview:_pillStack];
    [NSLayoutConstraint activateConstraints:@[
        [_pillScrollView.heightAnchor constraintEqualToConstant:40],
        [_pillStack.leadingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.leadingAnchor constant:14],
        [_pillStack.trailingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.trailingAnchor constant:-14],
        [_pillStack.topAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.topAnchor constant:4],
        [_pillStack.bottomAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.bottomAnchor constant:-4]
    ]];
    for (NSInteger i = 0; i < 4; i++) {
        UIButton *pill = [self pillButtonForFilter:(LCUpdaterInstalledFilter)i];
        NSLayoutConstraint *width = [pill.widthAnchor constraintEqualToConstant:44];
        width.active = YES;
        [_pillButtons addObject:pill];
        [_pillWidths addObject:width];
        [_pillStack addArrangedSubview:pill];
    }
    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    UIView *pillRow = LCUpdaterPillRowWithControl(_pillScrollView, _sortLayoutControl);
    UIStackView *topStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _headerContainer, pillRow]];
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 6;
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topStack];
    _topCollapser = [[LCUpdaterTopBarCollapser alloc] initWithStack:topStack hostView:self.view];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _tableView.rowHeight = UITableViewAutomaticDimension;
    _tableView.estimatedRowHeight = 72;
    [_tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [_tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _tableRefresh = [[UIRefreshControl alloc] init];
    [_tableRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = _tableRefresh;
    [self.view addSubview:_tableView];

    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.sectionInset = UIEdgeInsetsMake(12, 16, 16, 16);
    flow.minimumLineSpacing = 12;
    flow.minimumInteritemSpacing = 12;
    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _collectionView.alwaysBounceVertical = YES;
    [_collectionView registerClass:[LCUpdaterBrowseGridCell class] forCellWithReuseIdentifier:@"grid"];
    [_collectionView registerClass:[LCUpdaterBrowseCardCell class] forCellWithReuseIdentifier:@"card"];
    _collectionRefresh = [[UIRefreshControl alloc] init];
    [_collectionRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _collectionRefresh;
    [self.view addSubview:_collectionView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4],
        [topStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.topAnchor constraintEqualToAnchor:topStack.bottomAnchor constant:4],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_collectionView.topAnchor constraintEqualToAnchor:topStack.bottomAnchor constant:4],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    [self refreshControlMenus];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    if (!_snapshot) {
        [self manualRefresh];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_topCollapser expandAnimated:NO];
    LCUpdaterBrowseLayout layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    if (layout != _layout) {
        _layout = layout;
        [self refreshControlMenus];
        [self reloadContent];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        [self refreshWarningHeader];
        [self refreshPills];
        [_collectionView.collectionViewLayout invalidateLayout];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self refreshWarningHeader];
        [self reloadContent];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    [_tableRefresh endRefreshing];
    [_collectionRefresh endRefreshing];
    [self rebuildItems];
    [self refreshWarningHeader];
    [self reloadContent];
}
- (LCUpdaterInstalledFilter)statusOfItem:(id)item {
    if (![item isKindOfClass:[LCAppUpdateMatch class]]) {
        return LCUpdaterInstalledFilterUnmatched;
    }
    return [_snapshot.updates containsObject:item]
        ? LCUpdaterInstalledFilterUpdates : LCUpdaterInstalledFilterLatest;
}
- (NSString *)nameOfItem:(id)item {
    return [item isKindOfClass:[LCAppUpdateMatch class]]
        ? ((LCAppUpdateMatch *)item).installed.displayName
        : ((LCInstalledApp *)item).displayName;
}
- (void)rebuildItems {
    NSString *query = LCUpdaterNormalizeBrowseQuery(_search.searchBar.text).lowercaseString;
    NSMutableArray *updates = [NSMutableArray array];
    NSMutableArray *latest = [NSMutableArray array];
    NSMutableArray *unmatched = [NSMutableArray array];
    for (LCAppUpdateMatch *match in _snapshot.updates) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [updates addObject:match]; }
    }
    for (LCAppUpdateMatch *match in _snapshot.upToDate) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [latest addObject:match]; }
    }
    for (LCInstalledApp *app in _snapshot.unmatchedApps) {
        BOOL matches = LCUpdaterStringContainsQuery(app.displayName, query) ||
                       LCUpdaterStringContainsQuery(app.bundleIdentifier, query) ||
                       LCUpdaterStringContainsQuery(app.remark, query);
        if (matches) { [unmatched addObject:app]; }
    }
    _counts[LCUpdaterInstalledFilterAll] = updates.count + latest.count + unmatched.count;
    _counts[LCUpdaterInstalledFilterUpdates] = updates.count;
    _counts[LCUpdaterInstalledFilterLatest] = latest.count;
    _counts[LCUpdaterInstalledFilterUnmatched] = unmatched.count;
    NSMutableArray *items = [NSMutableArray array];
    switch (_filter) {
        case LCUpdaterInstalledFilterUpdates: [items addObjectsFromArray:updates]; break;
        case LCUpdaterInstalledFilterLatest: [items addObjectsFromArray:latest]; break;
        case LCUpdaterInstalledFilterUnmatched: [items addObjectsFromArray:unmatched]; break;
        case LCUpdaterInstalledFilterAll:
        default:
            [items addObjectsFromArray:updates];
            [items addObjectsFromArray:latest];
            [items addObjectsFromArray:unmatched];
            break;
    }
    if (_sortByName) {
        [items sortUsingComparator:^NSComparisonResult(id a, id b) {
            return [[self nameOfItem:a] localizedStandardCompare:[self nameOfItem:b]];
        }];
    }
    _items = items;
    [self refreshPills];
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    if (_search.isActive) {
        [_topCollapser expandAnimated:YES];
        return;
    }
    [_topCollapser handleScrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDragging:scrollView
                             willDecelerate:decelerate
                                   velocity:[scrollView.panGestureRecognizer
                                       velocityInView:scrollView]];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
}
- (void)reloadContent {
    BOOL showTable = _layout == LCUpdaterBrowseLayoutList || _items.count == 0;
    _tableView.hidden = !showTable;
    _collectionView.hidden = showTable;
    if (@available(iOS 15.0, *)) {
        if (@available(iOS 15.0, *)) { [self setContentScrollView:showTable ? _tableView : _collectionView forEdge:NSDirectionalRectEdgeTop]; }
    }
    [_tableView reloadData];
    [_collectionView reloadData];
}
- (void)refreshWarningHeader {
    for (UIView *subview in [_headerContainer.subviews copy]) {
        [subview removeFromSuperview];
    }
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(self.view.bounds.size.width, _snapshot, nil,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        NO);
    if (!header) {
        _headerContainer.hidden = YES;
        return;
    }
    _headerContainer.hidden = NO;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerContainer addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:_headerContainer.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:_headerContainer.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:_headerContainer.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:_headerContainer.bottomAnchor]
    ]];
}
#pragma mark - Pills & toolbar
- (NSString *)titleForFilter:(LCUpdaterInstalledFilter)filter {
    switch (filter) {
        case LCUpdaterInstalledFilterUpdates: return LCLocalized(@"可更新");
        case LCUpdaterInstalledFilterLatest: return LCLocalized(@"已是最新");
        case LCUpdaterInstalledFilterUnmatched: return LCLocalized(@"未匹配软件源");
        case LCUpdaterInstalledFilterAll:
        default: return LCLocalized(@"全部");
    }
}
- (UIButton *)pillButtonForFilter:(LCUpdaterInstalledFilter)filter {
    UIButton *button = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    [button.heightAnchor constraintEqualToConstant:32].active = YES;
    __weak typeof(self) weakSelf = self;
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakSelf selectFilter:filter];
    }] forControlEvents:UIControlEventTouchUpInside];
    return button;
}
- (void)refreshPills {
    CGFloat viewport = MAX(self.view.bounds.size.width, 1.0);
    for (NSInteger i = 0; i < (NSInteger)_pillButtons.count; i++) {
        UIButton *button = _pillButtons[i];
        NSString *base = [self titleForFilter:(LCUpdaterInstalledFilter)i];
        NSString *title = LCLocalizedFormat(@"%@ (%lu)", base, (unsigned long)_counts[i]);
        BOOL selected = (LCUpdaterInstalledFilter)i == _filter;
        UIButtonConfiguration *config = selected
            ? [UIButtonConfiguration filledButtonConfiguration]
            : [UIButtonConfiguration plainButtonConfiguration];
        if (!selected) {
            config.background.backgroundColor = [UIColor secondarySystemBackgroundColor];
            config.baseForegroundColor = [UIColor labelColor];
        }
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
        config.title = title;
        config.titleLineBreakMode = NSLineBreakByTruncatingTail;
        LCApplyBrowseButtonFont(config);
        button.configuration = config;
        button.accessibilityLabel = LCLocalizedFormat(@"%@，%lu 个应用", base, (unsigned long)_counts[i]);
        button.accessibilityTraits = selected
            ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
            : UIAccessibilityTraitButton;
        CGSize textSize = [title sizeWithAttributes:
            @{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]}];
        _pillWidths[i].constant = MIN(ceil(textSize.width) + 28.0, MAX(44.0, viewport - 28.0));
    }
}
- (void)selectFilter:(LCUpdaterInstalledFilter)filter {
    if (filter == _filter) { return; }
    _filter = filter;
    LCUpdaterLightHaptic();
    [self rebuildItems];
    [self reloadContent];
    UIButton *button = _pillButtons[filter];
    [_pillScrollView layoutIfNeeded];
    CGRect frame = [button convertRect:button.bounds toView:_pillScrollView];
    CGFloat offset = LCUpdaterPillScrollOffset(frame.origin.x, frame.size.width,
                                               _pillScrollView.bounds.size.width,
                                               _pillScrollView.contentSize.width, 14.0);
    [_pillScrollView setContentOffset:CGPointMake(offset, 0) animated:YES];
}
- (NSString *)layoutTitle:(LCUpdaterBrowseLayout)layout {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3: return LCLocalized(@"3 列网格");
        case LCUpdaterBrowseLayoutGrid4: return LCLocalized(@"4 列网格");
        case LCUpdaterBrowseLayoutCards: return LCLocalized(@"横排卡片");
        case LCUpdaterBrowseLayoutList:
        default: return LCLocalized(@"列表");
    }
}
- (void)refreshControlMenus {
    __weak typeof(self) weakSelf = self;
    NSArray<NSString *> *sortTitles = @[LCLocalized(@"默认排序"), LCLocalized(@"名称 A–Z")];
    NSMutableArray<UIMenuElement *> *sortActions = [NSMutableArray array];
    for (NSInteger i = 0; i < 2; i++) {
        BOOL byName = i == 1;
        UIAction *action = [UIAction actionWithTitle:sortTitles[i]
                                               image:[UIImage systemImageNamed:byName ? @"textformat.abc" : @"arrow.up.arrow.down"]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            LCUpdaterInstalledViewController *controller = weakSelf;
            if (controller && controller->_sortByName != byName) {
                controller->_sortByName = byName;
                LCUpdaterLightHaptic();
                [controller refreshControlMenus];
                [controller rebuildItems];
                [controller reloadContent];
            }
        }];
        action.state = _sortByName == byName ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    _sortLayoutControl.sortButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"排序") children:sortActions];
    [_sortLayoutControl setSortSymbol:@"arrow.up.arrow.down"
                                value:sortTitles[_sortByName ? 1 : 0]];

    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList), @(LCUpdaterBrowseLayoutGrid3),
                                     @(LCUpdaterBrowseLayoutGrid4), @(LCUpdaterBrowseLayoutCards)];
    NSArray<NSString *> *layoutSymbols = @[@"list.bullet", @"square.grid.3x3.fill",
                                           @"square.grid.4x3.fill", @"rectangle.stack.fill"];
    NSMutableArray<UIMenuElement *> *layoutActions = [NSMutableArray array];
    for (NSUInteger i = 0; i < layouts.count; i++) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)layouts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self layoutTitle:layout]
                                               image:[UIImage systemImageNamed:layoutSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            LCUpdaterInstalledViewController *controller = weakSelf;
            if (controller && controller->_layout != layout) {
                controller->_layout = layout;
                LCUpdaterSaveBrowseLayout(controller->_preferenceStorage, layout);
                LCUpdaterLightHaptic();
                [controller refreshControlMenus];
                [controller reloadContent];
            }
        }];
        action.state = layout == _layout ? UIMenuElementStateOn : UIMenuElementStateOff;
        [layoutActions addObject:action];
    }
    _sortLayoutControl.layoutButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"布局") children:layoutActions];
    [_sortLayoutControl setLayoutSymbol:layoutSymbols[(NSUInteger)_layout]
                                  value:[self layoutTitle:_layout]];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self rebuildItems];
    [self reloadContent];
}
- (void)manualRefresh {
    // Nav-bar refresh feedback: spin the visible list's refresh control.
    if (!_tableView.hidden) {
        [_tableRefresh beginRefreshing];
    } else if (!_collectionView.hidden) {
        [_collectionRefresh beginRefreshing];
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
#pragma mark - Item presentation
- (LCInstalledApp *)installedOfItem:(id)item {
    return [item isKindOfClass:[LCAppUpdateMatch class]]
        ? ((LCAppUpdateMatch *)item).installed : (LCInstalledApp *)item;
}
- (NSString *)statusTextOfItem:(id)item {
    switch ([self statusOfItem:item]) {
        case LCUpdaterInstalledFilterUpdates: {
            LCAppUpdateMatch *match = (LCAppUpdateMatch *)item;
            LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(match);
            return LCLocalizedFormat(@"更新到 %@",
                LCUpdaterResolutionVersionString(resolution, match.installed.version));
        }
        case LCUpdaterInstalledFilterLatest: return LCLocalized(@"已是最新");
        default: return LCLocalized(@"未匹配软件源");
    }
}
- (void)openVersionsForItem:(id)item {
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:installed.displayName
                                                                                        installed:installed
                                                                                         versions:match.allVersions ?: @[]
                                                                                            match:match
                                                                                 bundleIdentifier:installed.bundleIdentifier
                                                                                          iconURL:match ? match.sourceApp.iconURL : nil];
    page.appDescription = match.sourceApp.appDescription;
    page.appSubtitle = match.sourceApp.subtitle;
    [self.navigationController pushViewController:page animated:YES];
}
- (void)showManagePageForApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    LCUpdaterInstalledManageViewController *page =
        [[LCUpdaterInstalledManageViewController alloc] initWithApp:app match:match];
    [self.navigationController pushViewController:page animated:YES];
}
- (UIContextMenuConfiguration *)manageContextMenuForItem:(id)item {
    __weak typeof(self) weakSelf = self;
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        UIAction *manage = [UIAction actionWithTitle:LCLocalized(@"管理")
                                               image:[UIImage systemImageNamed:@"gearshape"]
                                          identifier:nil
                                             handler:^(__unused UIAction *action) {
            [weakSelf showManagePageForApp:installed match:match];
        }];
        return [UIMenu menuWithTitle:@"" children:@[manage]];
    }];
}
#pragma mark - Table
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _items.count > 0 ? (NSInteger)_items.count : 1;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (!_snapshot) {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"正在读取应用") detail:LCLocalized(@"正在扫描 LiveContainer 中已安装的应用…") actionTitle:nil];
        } else if (_snapshot.installedApps.count == 0) {
            [empty configureSymbol:@"apps.iphone" title:LCLocalized(@"没有已安装的应用") detail:LCLocalized(@"安装应用后会显示在这里。") actionTitle:nil];
        } else {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"没有匹配的应用") detail:LCLocalized(@"清空搜索或换一个关键词。") actionTitle:nil];
        }
        return empty;
    }
    id item = _items[indexPath.row];
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:match.sourceApp.iconURL];
    }
    LCUpdaterTargetResolution *resolution = match ? LCUpdaterResolutionForMatch(match) : nil;
    BOOL isUpdate = [self statusOfItem:item] == LCUpdaterInstalledFilterUpdates;
    LCUpdaterSourceDisplayIdentity *identity = resolution
        ? LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap) : nil;
    [cell configureTitle:installed.displayName
             versionFrom:isUpdate ? (installed.version ?: @"?") : nil
               versionTo:match ? (LCUpdaterResolutionVersionString(resolution, installed.version) ?: @"?")
                               : (installed.version ?: @"?")
           emphasizeNew:isUpdate
              secondary:nil
                 source:identity.wideDisplayName
            actionTitle:LCLocalized(@"管理")
            actionStyle:LCPillStyleNeutral];
    [cell setActionAccessibilityLabel:LCLocalizedFormat(@"管理 %@", installed.displayName)];
    __weak typeof(self) weakSelf = self;
    cell.actionHandler = ^{
        [weakSelf showManagePageForApp:installed match:match];
    };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < (NSInteger)_items.count) {
        [self openVersionsForItem:_items[indexPath.row]];
    }
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    if (indexPath.row >= (NSInteger)_items.count) { return nil; }
    return [self manageContextMenuForItem:_items[indexPath.row]];
}
#pragma mark - Collection
- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_items.count;
}
- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    id item = _items[indexPath.item];
    LCInstalledApp *installed = [self installedOfItem:item];
    LCAppUpdateMatch *match = [item isKindOfClass:[LCAppUpdateMatch class]] ? item : nil;
    NSString *status = [self statusTextOfItem:item];
    __weak typeof(self) weakSelf = self;
    if (_layout == LCUpdaterBrowseLayoutCards) {
        LCUpdaterBrowseCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"card" forIndexPath:indexPath];
        LCUpdaterTargetResolution *resolution = match ? LCUpdaterResolutionForMatch(match) : nil;
        LCUpdaterSourceDisplayIdentity *identity = resolution
            ? LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap) : nil;
        [cell configureName:installed.displayName
                    version:installed.version ?: @"?"
                   subtitle:status
                     source:identity.wideDisplayName
    detailsAccessibilityLabel:LCLocalizedFormat(@"%@，%@", installed.displayName, status)
                actionTitle:LCLocalized(@"管理")
                actionStyle:LCPillStyleNeutral
    installAccessibilityLabel:LCLocalizedFormat(@"管理 %@", installed.displayName)
                    iconURL:installed.icon ? nil : match.sourceApp.iconURL
                       icon:installed.icon];
        cell.detailsHandler = ^{ [weakSelf openVersionsForItem:item]; };
        cell.actionHandler = ^{ [weakSelf showManagePageForApp:installed match:match]; };
        return cell;
    }
    NSString *gridStatus = status;
    if ([self statusOfItem:item] == LCUpdaterInstalledFilterUpdates && match) {
        gridStatus = [NSString stringWithFormat:@"→ %@",
            LCUpdaterGridPlainVersion(LCUpdaterResolutionForMatch(match),
                                      installed.version)];
    }
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid" forIndexPath:indexPath];
    [cell configureName:installed.displayName
                version:installed.version ?: @"?"
                 status:gridStatus
                iconURL:installed.icon ? nil : match.sourceApp.iconURL
                   icon:installed.icon];
    [cell setDetailsAccessibilityLabel:LCLocalizedFormat(@"%@，%@", installed.displayName, status)];
    cell.detailsHandler = ^{ [weakSelf openVersionsForItem:item]; };
    return cell;
}
- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.item < (NSInteger)_items.count) {
        [self openVersionsForItem:_items[indexPath.item]];
    }
}
- (UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
    contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                         point:(CGPoint)point {
    (void)point;
    if (indexPath.item >= (NSInteger)_items.count) { return nil; }
    return [self manageContextMenuForItem:_items[indexPath.item]];
}
- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat available = collectionView.bounds.size.width - 32;
    if (_layout == LCUpdaterBrowseLayoutCards) {
        return CGSizeMake(MAX(available, 1), 104);
    }
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat width = floor((available - spacing) / (CGFloat)columns);
    return CGSizeMake(MAX(width, 1), LCUpdaterGridCellHeight());
}
@end

/// Normalized name for bind-candidate matching: lowercase, alphanumeric
/// only — "My App!" and "myapp" compare equal.
static NSString *LCBindNormalizedName(NSString *name) {
    NSString *text = LCSafeString(name).lowercaseString;
    if (text.length == 0) {
        return @"";
    }
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

typedef NS_ENUM(NSInteger, LCUpdaterManageSectionKind) {
    LCUpdaterManageSectionActions = 0,
    LCUpdaterManageSectionSource,
    LCUpdaterManageSectionDescription,
    LCUpdaterManageSectionInfo,
    LCUpdaterManageSectionDanger,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageActionRow) {
    LCUpdaterManageActionUpdate = 0,
    LCUpdaterManageActionReinstall,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageSourceRow) {
    LCUpdaterManageSourceStatus = 0,
    LCUpdaterManageSourceBind,
    LCUpdaterManageSourceChange,
    LCUpdaterManageSourceUnbind,
};

static BOOL LCUpdaterSameInstalledApp(LCInstalledApp *a, LCInstalledApp *b) {
    if (!a || !b) {
        return NO;
    }
    if (a == b) {
        return YES;
    }
    if (a.bundlePath.length && b.bundlePath.length) {
        return [a.bundlePath isEqualToString:b.bundlePath];
    }
    NSString *aFolder = a.folderName ?: @"";
    NSString *bFolder = b.folderName ?: @"";
    return a.bundleIdentifier.length && b.bundleIdentifier.length &&
        [a.bundleIdentifier caseInsensitiveCompare:b.bundleIdentifier] == NSOrderedSame &&
        [aFolder isEqualToString:bFolder];
}

static BOOL LCUpdaterSourceNameLooksLikeRawValue(NSString *text,
                                                 NSURL *url,
                                                 NSString *repo) {
    if (text.length == 0) {
        return YES;
    }
    if (url && [text isEqualToString:url.absoluteString]) {
        return YES;
    }
    if (repo.length && [text caseInsensitiveCompare:repo] == NSOrderedSame) {
        return YES;
    }
    NSString *trimmed =
        [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURLComponents *components = [NSURLComponents componentsWithString:trimmed];
    return components.scheme.length > 0 &&
        (components.host.length > 0 || components.path.length > 0);
}

static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForBinding(NSDictionary *binding,
                                   NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *kind = LCSafeString(binding[@"kind"]);
    NSString *repo = LCSafeString(binding[@"repo"]);
    NSString *urlString = LCSafeString(binding[@"url"]);
    NSURL *url = urlString.length ? LCSafeURL(urlString, nil) : nil;
    BOOL isGitHub = [kind isEqualToString:@"github"] || repo.length > 0;
    NSString *storedName = LCSafeString(binding[@"sourceName"]);
    if (isGitHub) {
        NSString *fullName = repo;
        if (fullName.length == 0 && url) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
                if (part.length) {
                    [parts addObject:part];
                }
            }
            if (parts.count >= 2) {
                fullName = [NSString stringWithFormat:@"%@/%@",
                            parts[parts.count - 2], parts.lastObject];
            }
        }
        NSString *key = LCUpdaterGitHubSourceKey(fullName) ?: @"";
        LCUpdaterSourceDisplayIdentity *mapped = key.length ? map[key] : nil;
        if (mapped) {
            return mapped;
        }
        NSURL *sourceURL = url ?: (fullName.length
            ? [NSURL URLWithString:[@"https://github.com/" stringByAppendingString:fullName]]
            : nil);
        BOOL rawName = LCUpdaterSourceNameLooksLikeRawValue(storedName, url, fullName);
        NSString *humanName = rawName ? @"" : storedName;
        LCUpdaterSourceDisplayIdentity *probe =
            LCUpdaterDisplayIdentityForSourceKey(@{}, key, @"", sourceURL, YES, fullName);
        if (rawName) {
            humanName = sourceURL ? probe.spokenOrigin : LCLocalized(@"未命名源");
        }
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceKey(@{}, key, humanName, sourceURL, YES, fullName);
        if (rawName && identity && [identity.humanName isEqualToString:identity.spokenOrigin]) {
            identity.accessibleLabel = identity.spokenOrigin;
        }
        return identity;
    }
    NSString *key = LCUpdaterCanonicalArchiveURLString(url) ?: LCUpdaterNormalizedSourceKey(urlString) ?: @"";
    LCUpdaterSourceDisplayIdentity *mapped = key.length ? map[key] : nil;
    if (mapped) {
        return mapped;
    }
    BOOL rawName = LCUpdaterSourceNameLooksLikeRawValue(storedName, url, repo);
    LCUpdaterSourceDisplayIdentity *probe =
        LCUpdaterDisplayIdentityForSourceKey(@{}, key, @"", url, NO, nil);
    NSString *humanName = rawName ? (url ? probe.spokenOrigin : LCLocalized(@"未命名源"))
                                  : storedName;
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceKey(@{}, key, humanName, url, NO, nil);
    if (rawName && identity && [identity.humanName isEqualToString:identity.spokenOrigin]) {
        identity.accessibleLabel = identity.spokenOrigin;
    }
    return identity;
}

static void LCUpdaterStyleManageCell(UITableViewCell *cell,
                                     NSString *symbol,
                                     UIColor *tint,
                                     UIColor *titleColor) {
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.textColor = titleColor ?: [UIColor labelColor];
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
    if (symbol.length) {
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightRegular];
        cell.imageView.image = [UIImage systemImageNamed:symbol withConfiguration:config];
        cell.imageView.tintColor = tint ?: [UIColor systemBlueColor];
    } else {
        cell.imageView.image = nil;
        cell.imageView.tintColor = nil;
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
}

static BOOL LCManageHasDescription(LCAppUpdateMatch *match) {
    return [match.sourceApp.appDescription stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
}

@implementation LCUpdaterInstalledManageViewController {
    LCInstalledApp *_app;
    LCAppUpdateMatch *_match;
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, id> *_binding;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    NSMutableArray<NSNumber *> *_sections;
}

- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _app = app;
        _match = match;
        _snapshot = [LCUpdaterService sharedService].latestSnapshot;
        _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
        _binding = [[LCUpdaterService sharedService] appBindingForBundleIdentifier:app.bundleIdentifier];
        _sections = [NSMutableArray array];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"管理");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(snapshotArrived:)
                                                 name:LCUpdaterSnapshotDidRefreshNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    [self applySnapshot:_snapshot];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (LCTableHeaderNeedsRefresh(self.tableView, self.tableView.bounds.size.width)) {
        [self refreshHeader];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self refreshHeader];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    if (self.isViewLoaded) {
        [self refreshHeader];
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    if (snapshot) {
        _snapshot = snapshot;
        _displayMap = LCUpdaterSourceDisplayMap(snapshot);
        for (LCInstalledApp *app in snapshot.installedApps) {
            if (LCUpdaterSameInstalledApp(app, _app)) {
                _app = app;
                break;
            }
        }
        _match = nil;
        NSMutableArray<LCAppUpdateMatch *> *matches = [NSMutableArray array];
        [matches addObjectsFromArray:snapshot.updates ?: @[]];
        [matches addObjectsFromArray:snapshot.upToDate ?: @[]];
        for (LCAppUpdateMatch *match in matches) {
            if (LCUpdaterSameInstalledApp(match.installed, _app)) {
                _match = match;
                _app = match.installed;
                break;
            }
        }
    }
    _binding = [[LCUpdaterService sharedService] appBindingForBundleIdentifier:_app.bundleIdentifier];
    [self rebuildSections];
    [self refreshHeader];
    [self.tableView reloadData];
}

- (void)rebuildSections {
    [_sections removeAllObjects];
    if ([self actionRows].count) {
        [_sections addObject:@(LCUpdaterManageSectionActions)];
    }
    [_sections addObject:@(LCUpdaterManageSectionSource)];
    if (LCManageHasDescription(_match)) {
        [_sections addObject:@(LCUpdaterManageSectionDescription)];
    }
    if (_app.bundleIdentifier.length) {
        [_sections addObject:@(LCUpdaterManageSectionInfo)];
    }
    if (!_app.isShared) {
        [_sections addObject:@(LCUpdaterManageSectionDanger)];
    }
}

- (LCUpdaterManageSectionKind)sectionKind:(NSInteger)section {
    return (LCUpdaterManageSectionKind)_sections[section].integerValue;
}

- (LCSourceVersion *)updateVersion {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    return resolution.state == LCUpdaterTargetStateUpdate && resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(resolution) : nil;
}

- (LCSourceVersion *)reinstallVersion {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    BOOL installable = resolution.state == LCUpdaterTargetStateCurrent ||
        resolution.state == LCUpdaterTargetStateInstall;
    return installable && resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(resolution) : nil;
}

- (NSArray<NSNumber *> *)actionRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if ([self updateVersion]) {
        [rows addObject:@(LCUpdaterManageActionUpdate)];
    }
    if ([self reinstallVersion]) {
        [rows addObject:@(LCUpdaterManageActionReinstall)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)sourceRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(LCUpdaterManageSourceStatus)];
    BOOL bound = _match.bound || (!_match && _binding != nil);
    if (bound) {
        [rows addObject:@(LCUpdaterManageSourceChange)];
        [rows addObject:@(LCUpdaterManageSourceUnbind)];
    } else if (!_match && _app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageSourceBind)];
    }
    return rows;
}

- (void)refreshHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    LCUpdaterTargetResolution *resolution = _match
        ? LCUpdaterResolutionForMatch(_match)
        : LCUpdaterResolveAggregateTarget(@[], _app.version, _app.buildVersion);
    UIView *header = LCMakeAppSummaryHeader(width,
                                            _app.displayName,
                                            _app,
                                            _match,
                                            resolution,
                                            NO,
                                            _app.bundleIdentifier,
                                            _match.sourceApp.iconURL,
                                            _match.allVersions ?: @[],
                                            _match.sourceApp.subtitle,
                                            _displayMap ?: @{});
    LCSizeTableHeader(self.tableView, header);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return (NSInteger)[self actionRows].count;
        case LCUpdaterManageSectionSource:
            return (NSInteger)[self sourceRows].count;
        case LCUpdaterManageSectionDescription:
        case LCUpdaterManageSectionInfo:
        case LCUpdaterManageSectionDanger:
            return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return LCLocalized(@"更新与安装");
        case LCUpdaterManageSectionSource:
            return LCLocalized(@"更新源");
        case LCUpdaterManageSectionDescription:
            return LCLocalized(@"简介");
        case LCUpdaterManageSectionInfo:
            return LCLocalized(@"应用信息");
        case LCUpdaterManageSectionDanger:
            return LCLocalized(@"危险操作");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionSource: {
            if (_match.bound) {
                return LCLocalized(@"已手动绑定这个更新源。");
            }
            if (!_match && _binding) {
                return LCLocalized(@"已保存的绑定源当前不可用，请更换或解除绑定。");
            }
            if (_match) {
                return LCLocalized(@"按包名自动匹配更新源。");
            }
            return LCLocalized(@"未匹配更新源。");
        }
        case LCUpdaterManageSectionInfo:
            return _app.isShared
                ? LCLocalized(@"共享应用不提供卸载。")
                : LCLocalized(@"点按包名可复制。");
        default:
            return nil;
    }
}

- (NSString *)sourceStatusTitle {
    if (_match.bound) {
        return LCLocalized(@"已绑定");
    }
    if (!_match && _binding) {
        return LCLocalized(@"绑定失效");
    }
    if (_match) {
        return LCLocalized(@"自动匹配");
    }
    return LCLocalized(@"未绑定");
}

- (NSString *)matchedSourceDisplayName {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(
            resolution.metadataSource ?: resolution.targetSource, _displayMap);
    if (identity.wideDisplayName.length) {
        return identity.wideDisplayName;
    }
    return resolution.metadataSourceName ?: resolution.targetSource.sourceName
        ?: _match.sourceApp.sourceName;
}

- (NSString *)matchedSourceAccessibleName {
    if (!_match) {
        return nil;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(
            resolution.metadataSource ?: resolution.targetSource, _displayMap);
    if (identity.accessibleLabel.length) {
        return identity.accessibleLabel;
    }
    return [self matchedSourceDisplayName] ?: @"";
}

- (NSString *)sourceStatusDetail {
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *bindingName = bindingIdentity.wideDisplayName ?: @"";
    if (_match.bound) {
        return bindingName.length
            ? bindingName
            : ([self matchedSourceDisplayName] ?: @"");
    }
    if (!_match && _binding) {
        return bindingName;
    }
    if (_match) {
        return [self matchedSourceDisplayName] ?: @"";
    }
    return LCLocalized(@"未绑定");
}

- (NSString *)sourceStatusAccessibleDetail {
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *bindingName = bindingIdentity.accessibleLabel ?: @"";
    if (_match.bound) {
        return bindingName.length
            ? bindingName
            : ([self matchedSourceAccessibleName] ?: @"");
    }
    if (!_match && _binding) {
        return bindingName;
    }
    if (_match) {
        return [self matchedSourceAccessibleName] ?: @"";
    }
    return LCLocalized(@"未绑定");
}

- (UITableViewCell *)actionCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageActionRow)row {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-action"];
    }
    LCSourceVersion *version = row == LCUpdaterManageActionUpdate
        ? [self updateVersion]
        : [self reinstallVersion];
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
    NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, version.displayVersion);
    NSString *title = row == LCUpdaterManageActionUpdate
        ? LCLocalizedFormat(@"更新到 %@", targetVersion)
        : LCUpdaterResolutionActionTitle(resolution);
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (targetVersion.length) {
        [meta addObject:targetVersion];
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap ?: @{});
    if (identity.wideDisplayName.length) {
        [meta addObject:identity.wideDisplayName];
    }
    NSString *size = LCFormatSize(version.size);
    if (size.length) {
        [meta addObject:size];
    }
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    LCUpdaterStyleManageCell(cell,
                             row == LCUpdaterManageActionUpdate ? @"arrow.down.circle" : @"arrow.clockwise",
                             [UIColor systemBlueColor],
                             [UIColor systemBlueColor]);
    cell.textLabel.text = title;
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    return cell;
}

- (UITableViewCell *)sourceCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageSourceRow)row {
    if (row == LCUpdaterManageSourceStatus) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-status"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"manage-source-status"];
        }
        LCUpdaterStyleManageCell(cell, @"link", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"当前更新源");
        NSString *statusTitle = [self sourceStatusTitle];
        NSString *statusDetail = [self sourceStatusDetail];
        NSString *accessibleDetail = [self sourceStatusAccessibleDetail];
        cell.detailTextLabel.text = statusDetail.length
            ? [NSString stringWithFormat:@"%@ · %@", statusTitle, statusDetail]
            : statusTitle;
        cell.accessibilityLabel = accessibleDetail.length
            ? [NSString stringWithFormat:@"%@，%@", statusTitle, accessibleDetail]
            : statusTitle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-source-action"];
    }
    BOOL destructive = row == LCUpdaterManageSourceUnbind;
    NSString *symbol = row == LCUpdaterManageSourceBind ? @"plus.circle"
        : (row == LCUpdaterManageSourceChange ? @"arrow.triangle.2.circlepath" : @"minus.circle");
    NSString *title = row == LCUpdaterManageSourceBind ? LCLocalized(@"绑定更新源")
        : (row == LCUpdaterManageSourceChange ? LCLocalized(@"更换绑定") : LCLocalized(@"解除绑定"));
    LCUpdaterStyleManageCell(cell,
                             symbol,
                             destructive ? [UIColor systemRedColor] : [UIColor systemBlueColor],
                             destructive ? [UIColor systemRedColor] : [UIColor systemBlueColor]);
    cell.textLabel.text = title;
    LCUpdaterSourceDisplayIdentity *bindingIdentity =
        LCUpdaterDisplayIdentityForBinding(_binding, _displayMap);
    NSString *visibleDetail = row == LCUpdaterManageSourceBind
        ? LCLocalized(@"从软件源选择，或手动输入仓库/地址。")
        : (bindingIdentity.wideDisplayName ?: @"");
    NSString *accessibleDetail = row == LCUpdaterManageSourceBind
        ? visibleDetail
        : (bindingIdentity.accessibleLabel ?: visibleDetail);
    cell.detailTextLabel.text = visibleDetail;
    cell.accessibilityLabel = accessibleDetail.length
        ? [NSString stringWithFormat:@"%@，%@", title, accessibleDetail]
        : title;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            return [self actionCellForTableView:tableView
                                            row:(LCUpdaterManageActionRow)rows[indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            return [self sourceCellForTableView:tableView
                                            row:(LCUpdaterManageSourceRow)rows[indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionDescription: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-description"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"manage-description"];
            }
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.textLabel.numberOfLines = 0;
            cell.textLabel.font = LCScaledFont(14, UIFontWeightRegular);
            cell.textLabel.textColor = [UIColor labelColor];
            cell.textLabel.adjustsFontForContentSizeCategory = YES;
            NSAttributedString *notes = LCDescriptionAttributedString(_match.sourceApp.appDescription);
            if (notes.length) {
                cell.textLabel.attributedText = notes;
            } else {
                cell.textLabel.text = [_match.sourceApp.appDescription stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }
            cell.accessoryType = UITableViewCellAccessoryNone;
            return cell;
        }
        case LCUpdaterManageSectionInfo: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-copy"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                              reuseIdentifier:@"manage-copy"];
            }
            LCUpdaterStyleManageCell(cell, @"doc.on.doc", [UIColor systemBlueColor], [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"复制包名");
            cell.detailTextLabel.text = _app.bundleIdentifier;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        case LCUpdaterManageSectionDanger: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-danger"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"manage-danger"];
            }
            LCUpdaterStyleManageCell(cell, @"trash", [UIColor systemRedColor], [UIColor systemRedColor]);
            cell.textLabel.text = LCLocalized(@"卸载");
            return cell;
        }
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            LCUpdaterManageActionRow row =
                (LCUpdaterManageActionRow)rows[indexPath.row].integerValue;
            LCSourceVersion *version = row == LCUpdaterManageActionUpdate
                ? [self updateVersion]
                : [self reinstallVersion];
            LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForMatch(_match);
            if (!resolution.hasAllowedDownload || !version) {
                return;
            }
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, _displayMap ?: @{});
            NSString *targetVersion = LCUpdaterResolutionVersionString(resolution, version.displayVersion);
            NSString *action = row == LCUpdaterManageActionUpdate
                ? LCLocalizedFormat(@"更新到 %@", targetVersion)
                : LCUpdaterResolutionActionTitle(resolution);
            LCUpdaterDownloadThenInstallWithSourceIdentity(self,
                                                           _app.displayName,
                                                           _app.version,
                                                           targetVersion,
                                                           version,
                                                           _app.bundleIdentifier,
                                                           action,
                                                           identity,
                                                           _match.sourceApp.iconURL,
                                                           _app.icon);
            return;
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            LCUpdaterManageSourceRow row =
                (LCUpdaterManageSourceRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterManageSourceStatus) {
                return;
            }
            if (row == LCUpdaterManageSourceBind || row == LCUpdaterManageSourceChange) {
                [self showBindPickerForApp:_app indexPath:indexPath];
            } else if (row == LCUpdaterManageSourceUnbind) {
                [self unbindApp:_app];
            }
            return;
        }
        case LCUpdaterManageSectionDescription:
            return;
        case LCUpdaterManageSectionInfo:
            [UIPasteboard generalPasteboard].string = _app.bundleIdentifier;
            [self showManageAlertWithTitle:LCLocalized(@"已复制")
                                   message:_app.bundleIdentifier
                                      popOnOK:NO];
            return;
        case LCUpdaterManageSectionDanger:
            [self confirmUninstallApp:_app];
            return;
    }
}

- (void)showManageAlertWithTitle:(NSString *)title
                         message:(NSString *)message
                        popOnOK:(BOOL)popOnOK {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        if (!popOnOK) {
            return;
        }
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)refreshAfterSourceChange {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                                                            object:snapshot];
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller applySnapshot:snapshot];
        }
    }];
}

/// Candidate source apps that plausibly ARE this app: same bundle ID, same
/// normalized name, or no bundle ID at all. One candidate → confirm; several
/// → pick; none → manual entry of a GitHub repo or JSON source URL.
- (void)showBindPickerForApp:(LCInstalledApp *)app indexPath:(NSIndexPath *)indexPath {
    NSArray<LCSourceApp *> *library = _snapshot.library ?: @[];
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap =
        _displayMap ?: LCUpdaterSourceDisplayMap(_snapshot);
    NSString *wantedName = LCBindNormalizedName(app.displayName);
    NSMutableArray<LCSourceApp *> *candidates = [NSMutableArray array];
    for (LCSourceApp *sourceApp in library) {
        BOOL sameID = sourceApp.bundleIdentifier.length &&
            [sourceApp.bundleIdentifier caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame;
        BOOL sameName = wantedName.length && [LCBindNormalizedName(sourceApp.name) isEqualToString:wantedName];
        BOOL noID = sourceApp.bundleIdentifier.length == 0;
        if (sameID || sameName || noID) {
            [candidates addObject:sourceApp];
        }
    }
    BOOL hasBinding = _binding != nil;
    if (candidates.count == 0) {
        if (!hasBinding) {
            [self showManualBindEntryForApp:app];
            return;
        }
    } else if (candidates.count == 1 && !hasBinding) {
        [self confirmBindApp:app toSourceApp:candidates.firstObject];
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:LCLocalized(@"绑定更新源")
                                                                   message:app.displayName
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    if (indexPath) {
        sheet.popoverPresentationController.sourceView = self.tableView;
        sheet.popoverPresentationController.sourceRect = [self.tableView rectForRowAtIndexPath:indexPath];
    }
    __weak typeof(self) weakSelf = self;
    for (LCSourceApp *candidate in candidates) {
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceApp(candidate, displayMap);
        NSString *sourceLabel = identity.wideDisplayName.length
            ? [NSString stringWithFormat:@"%@ · %@",
               identity.wideDisplayName, identity.spokenOrigin]
            : identity.accessibleLabel;
        NSString *title = sourceLabel.length
            ? [NSString stringWithFormat:@"%@ · %@", candidate.name ?: @"", sourceLabel]
            : candidate.name;
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller confirmBindApp:app toSourceApp:candidate];
            }
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:LCLocalized(@"手动输入…")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller showManualBindEntryForApp:app];
        }
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirmBindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap =
        _displayMap ?: LCUpdaterSourceDisplayMap(_snapshot);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(sourceApp, displayMap);
    NSString *sourceLabel = identity.wideDisplayName.length
        ? [NSString stringWithFormat:@"%@ · %@",
           identity.wideDisplayName, identity.spokenOrigin]
        : identity.accessibleLabel;
    NSString *detail = sourceLabel.length
        ? [NSString stringWithFormat:@"%@ · %@", sourceApp.name ?: @"", sourceLabel]
        : (sourceApp.name ?: @"");
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:LCLocalized(@"绑定更新源？")
                                                                     message:[NSString stringWithFormat:@"%@\n%@", app.displayName, detail]
                                                              preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"绑定") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller bindApp:app toSourceApp:sourceApp];
        }
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)bindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSMutableDictionary *binding = [NSMutableDictionary dictionary];
    if (sourceApp.isGitHub) {
        binding[@"kind"] = @"github";
        binding[@"repo"] = sourceApp.gitHubFullName ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    } else {
        binding[@"kind"] = @"json";
        binding[@"url"] = LCUpdaterCanonicalArchiveURLString(sourceApp.sourceURL) ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    }
    binding[@"appName"] = sourceApp.name ?: @"";
    [[LCUpdaterService sharedService] saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
    [self refreshAfterSourceChange];
}

- (void)showManualBindEntryForApp:(LCInstalledApp *)app {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"绑定更新源")
                                                                   message:LCLocalized(@"输入 GitHub 仓库（owner/repo）或 JSON 源地址。会先添加为软件源，再绑定到这个应用。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"owner/repo 或 https://example.com/apps.json");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.keyboardType = UIKeyboardTypeURL;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"绑定") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        NSString *input = alert.textFields.firstObject.text;
        if (!controller || !input.length) {
            return;
        }
        LCUpdaterService *service = [LCUpdaterService sharedService];
        NSMutableDictionary *binding = [NSMutableDictionary dictionary];
        if ([LCUpdaterService inputLooksLikeGitHubRepo:input]) {
            NSString *owner = nil;
            NSString *repoName = nil;
            if (![LCGitHubRepo parseInput:input owner:&owner repo:&repoName]) {
                [controller showBindError:LCLocalized(@"无法识别为 GitHub 仓库链接，请使用 https://github.com/owner/repo 或 owner/repo。")];
                return;
            }
            NSError *addError = [service addGitHubRepoFromInput:input];
            if (addError && addError.code != 5) {
                [controller showBindError:addError.localizedDescription];
                return;
            }
            binding[@"kind"] = @"github";
            binding[@"repo"] = [NSString stringWithFormat:@"%@/%@", owner, repoName];
            binding[@"sourceName"] = [NSString stringWithFormat:@"GitHub · %@/%@", owner, repoName];
        } else {
            NSError *addError = [service addJSONSourceURLString:input];
            if (addError && addError.code != 3) {
                [controller showBindError:addError.localizedDescription];
                return;
            }
            NSURL *url = LCSafeURL([input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]], nil);
            binding[@"kind"] = @"json";
            binding[@"url"] = LCUpdaterCanonicalArchiveURLString(url) ?: @"";
            binding[@"sourceName"] = url.host.length ? url.host : LCLocalized(@"JSON 源");
        }
        binding[@"appName"] = app.displayName ?: @"";
        [service saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
        [controller refreshAfterSourceChange];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)unbindApp:(LCInstalledApp *)app {
    [[LCUpdaterService sharedService] removeAppBindingForBundleIdentifier:app.bundleIdentifier];
    [self refreshAfterSourceChange];
}

- (void)showBindError:(NSString *)message {
    [self showManageAlertWithTitle:LCLocalized(@"绑定失败") message:message popOnOK:NO];
}

- (void)confirmUninstallApp:(LCInstalledApp *)app {
    NSArray<NSString *> *containers = [[LCUpdaterService sharedService] dataContainerPathsForApp:app];
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:LCLocalizedFormat(@"卸载 %@？", app.displayName)
                                                                     message:LCLocalized(@"这会删除应用本身。LiveContainer 的应用列表在下次打开时刷新。")
                                                              preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"卸载") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (containers.count == 0) {
            [controller runUninstallApp:app deleteData:NO];
            return;
        }
        UIAlertController *data = [UIAlertController alertControllerWithTitle:LCLocalized(@"同时删除应用数据？")
                                                                      message:LCLocalizedFormat(@"找到 %lu 个数据目录（存档、设置等）。删除后无法恢复；钥匙串里的残留项无法从插件中清除。", (unsigned long)containers.count)
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [data addAction:[UIAlertAction actionWithTitle:LCLocalized(@"保留数据") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:NO];
            }
        }]];
        [data addAction:[UIAlertAction actionWithTitle:LCLocalized(@"删除数据") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:YES];
            }
        }]];
        [controller presentViewController:data animated:YES completion:nil];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)runUninstallApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] uninstallInstalledApp:app deleteData:deleteData completion:^(BOOL success, NSString *message) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (success) {
            [controller refreshAfterSourceChange];
        }
        [controller showManageAlertWithTitle:success ? LCLocalized(@"已卸载") : LCLocalized(@"卸载失败")
                                    message:message
                                   popOnOK:success];
    }];
}

@end

#pragma mark - Browse tab

static void LCUpdaterConfigureSourceAppCell(LCUpdaterAppCell *cell,
                                            LCSourceApp *app,
                                            LCUpdaterSnapshot *snapshot,
                                            NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                            UIViewController *controller,
                                            BOOL showSourceName,
                                            LCUpdaterTargetResolution *cachedResolution) {
    LCUpdaterTargetResolution *resolution = cachedResolution ?:
        LCUpdaterResolutionForSourceApp(app, snapshot);
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, displayMap);
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *versionTo = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"无可用版本"));
    NSString *actionTitle = LCUpdaterResolutionActionTitle(resolution);
    NSString *secondary = nil;
    if (!actionTitle.length) {
        secondary = LCUpdaterResolutionHeaderStatus(resolution, installed);
    }
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:app.iconURL];
    }
    [cell configureTitle:app.name
             versionFrom:resolution.state == LCUpdaterTargetStateUpdate
                ? (installed.version ?: @"?") : nil
               versionTo:versionTo
           emphasizeNew:resolution.state == LCUpdaterTargetStateUpdate
              secondary:secondary
                 source:showSourceName ? identity.wideDisplayName : nil
            actionTitle:actionTitle
            actionStyle:LCUpdaterResolutionActionStyle(resolution)];
    [cell setActionAccessibilityLabel:
        LCUpdaterInstallAccessibilityLabel(resolution, app.name, versionTo, identity)];
    NSString *capturedName = app.name ?: @"";
    NSString *capturedBundle = app.bundleIdentifier.length
        ? app.bundleIdentifier : installed.bundleIdentifier;
    LCUpdaterTargetResolution *capturedResolution = resolution;
    LCSourceVersion *capturedTarget = target;
    LCUpdaterSourceDisplayIdentity *capturedIdentity = identity;
    NSURL *capturedIconURL = app.iconURL;
    UIImage *capturedIcon = installed.icon;
    __weak UIViewController *weakController = controller;
    cell.actionHandler = capturedResolution.hasAllowedDownload
        ? ^{
            UIViewController *host = weakController;
            if (!host || !capturedTarget) { return; }
            LCUpdaterDownloadThenInstallWithSourceIdentity(
                host,
                capturedName,
                installed.version,
                LCUpdaterResolutionVersionString(capturedResolution, nil),
                capturedTarget,
                capturedBundle,
                LCUpdaterResolutionActionTitle(capturedResolution),
                capturedIdentity, capturedIconURL, capturedIcon);
        } : nil;
    cell.accessibilityLabel = LCUpdaterDetailsAccessibilityLabel(
        app.name, versionTo, resolution, installed, nil,
        showSourceName ? identity : nil);
    cell.accessibilityHint = LCLocalized(@"显示版本历史与应用详情");
}

static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status) {
    if (status.isGitHub) {
        return LCUpdaterGitHubSourceKey(status.gitHubFullName) ?: @"";
    }
    return LCUpdaterCanonicalArchiveURLString(status.url) ?: status.name ?: @"";
}

/// 1.5.20: source pills replace the grouped/collapsible sections, and the
/// entries can be shown as a list (default), 3/4-column grids, or cards,
/// sorted by default order / recently updated / name. Layout and sort
/// persist; the pill selection does not (all sources on each open).
static char kLCUpdaterPillKeyAssociation;
static char kLCUpdaterPillTitleAssociation;
static char kLCUpdaterPillWidthConstraintAssociation;
static char kLCUpdaterPillHeightConstraintAssociation;

// Card subtitle text: the source subtitle when present, otherwise the
// first paragraph of the description, capped at 120 characters. The card
// shows at most two lines and sizeForItemAtIndexPath measures this text
// for every card, so feeding it a multi-KB description (as before) wasted
// layout time on text that could never be displayed. Configure and
// sizing must use this same helper so measured and shown text agree.
static NSString *LCBrowseCardSubtitleText(NSString *subtitle, NSString *appDescription) {
    NSString *boundedSubtitle = LCUpdaterBoundedTextPrefix(subtitle, 1024, 240, nil, NULL);
    NSString *boundedDescription = LCUpdaterBoundedTextPrefix(appDescription, 1024, 240, nil, NULL);
    NSCharacterSet *trimSet = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *text = [boundedSubtitle stringByTrimmingCharactersInSet:trimSet];
    if (text.length == 0) {
        text = [boundedDescription stringByTrimmingCharactersInSet:trimSet];
    }
    if (text.length == 0) {
        return nil;
    }
    NSRange paragraphEnd = [text rangeOfString:@"\n\n"];
    if (paragraphEnd.location != NSNotFound) {
        text = [text substringToIndex:paragraphEnd.location];
    }
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSString *limited = LCUpdaterBoundedTextPrefix(text, 1024, 120, nil, NULL);
    if (limited.length < text.length) { text = limited; }
    return text;
}

// Browse pill/menu buttons are configuration-based; setting
// titleLabel.font directly is overwritten whenever the configuration is
// reassigned (pill selection restyle, menu title refresh), silently
// falling back to the configuration's default font. Route the font
// through the configuration's text-attributes transformer instead.
// 1.5.21: fixed 13pt semibold, matching the reference pill spec
// (32pt height, 16pt radius, single line) the user asked to follow.
static void LCApplyBrowseButtonFont(UIButtonConfiguration *config) {
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated = [attributes mutableCopy];
            updated[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            return updated;
        };
}

static CGFloat LCUpdaterMeasuredTextHeight(NSString *text,
                                           UIFont *font,
                                           CGFloat width,
                                           NSUInteger maxLines) {
    if (text.length == 0 || !font) {
        return 0;
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineBreakMode = NSLineBreakByWordWrapping;
    CGRect bounds = [text boundingRectWithSize:CGSizeMake(MAX(width, 1), CGFLOAT_MAX)
                                       options:NSStringDrawingUsesLineFragmentOrigin
                                    attributes:@{NSFontAttributeName: font,
                                                 NSParagraphStyleAttributeName: style}
                                       context:nil];
    CGFloat height = ceil(bounds.size.height);
    if (maxLines > 0) {
        height = MIN(height, ceil(font.lineHeight) * (CGFloat)maxLines);
    }
    return MAX(height, ceil(font.lineHeight));
}

static NSString *LCUpdaterBrowseEntryStableKey(LCSourceApp *app) {
    if (!app) {
        return @"";
    }
    return [NSString stringWithFormat:@"%@\n%@\n%@",
            LCUpdaterTargetSourceKeyForSourceApp(app) ?: @"",
            app.bundleIdentifier ?: @"",
            app.name ?: @""];
}

@interface LCUpdaterBrowseViewController : UIViewController <UISearchResultsUpdating,
    UITableViewDataSource, UITableViewDelegate,
    UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@end

@implementation LCUpdaterBrowseViewController {
    LCUpdaterSnapshot *_snapshot;
    NSArray<LCSourceStatus *> *_sources;
    NSArray<NSArray<LCSourceApp *> *> *_nameSortedAppsBySource;
    NSArray<LCSourceApp *> *_entries;
    NSString *_selectedSourceKey;
    LCUpdaterBrowseLayout _layout;
    LCUpdaterBrowseSort _sort;
    id<LCUpdaterPreferenceStorage> _preferenceStorage;
    UISearchController *_search;
    UIView *_headerContainer;
    UIScrollView *_pillScrollView;
    UIStackView *_pillStack;
    NSLayoutConstraint *_pillScrollHeight;
    UIView *_errorContainer;
    UILabel *_errorLabel;
    UIButton *_errorRetryButton;
    LCUpdaterSortLayoutControl *_sortLayoutControl;
    UITableView *_tableView;
    UICollectionView *_collectionView;
    UIRefreshControl *_tableRefresh;
    UIRefreshControl *_collectionRefresh;
    NSUInteger _searchGeneration;
    CGFloat _lastLayoutWidth;
    LCUpdaterTopBarCollapser *_topCollapser;
    LCUpdaterBrowseStateResolution *_browseState;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    NSString *_displayMapSignature;
    NSUInteger _snapshotGeneration;
    NSMutableDictionary<NSString *, LCUpdaterTargetResolution *> *_resolutionCache;
    NSMutableDictionary<NSString *, NSValue *> *_sizeCache;
    UIButton *_allPillButton;
    NSMutableDictionary<NSString *, UIButton *> *_pillButtons;
    BOOL _retrying;
    NSString *_retrySourceKey;
    NSUInteger _retryGeneration;
}
- (void)loadView {
    self.view = [[LCUpdaterExpandedHitRootView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"软件源");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    // 1.5.1: "+" shortcut for adding a source (same flow as 源管理);
    // the refresh after adding reaches this tab via the snapshot
    // notification, so no extra wiring is needed.
    self.navigationItem.rightBarButtonItems = @[
        LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"刷新"), self, @selector(manualRefresh)),
        LCSymbolBarItem(@"plus", LCLocalized(@"添加"), self, @selector(addSource))
    ];
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.automaticallyShowsCancelButton = YES;
    _search.searchBar.placeholder = LCLocalized(@"搜索应用、包名或源名称");
    _search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = YES;
    self.definesPresentationContext = YES;

    _preferenceStorage =
        [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    _layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    _sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    _sources = @[];
    _entries = @[];
    _pillButtons = [NSMutableDictionary dictionary];
    _displayMap = @{};
    _resolutionCache = [NSMutableDictionary dictionary];
    _sizeCache = [NSMutableDictionary dictionary];

    _headerContainer = [[UIView alloc] init];
    _headerContainer.translatesAutoresizingMaskIntoConstraints = NO;

    _pillScrollView = [[UIScrollView alloc] init];
    _pillScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _pillScrollView.showsHorizontalScrollIndicator = YES;
    _pillScrollView.alwaysBounceHorizontal = NO;
    _pillScrollView.directionalLockEnabled = YES;
    _pillStack = [[UIStackView alloc] init];
    _pillStack.axis = UILayoutConstraintAxisHorizontal;
    _pillStack.spacing = 8;
    _pillStack.alignment = UIStackViewAlignmentCenter;
    _pillStack.translatesAutoresizingMaskIntoConstraints = NO;
    [_pillScrollView addSubview:_pillStack];
    _pillScrollHeight = [_pillScrollView.heightAnchor constraintEqualToConstant:40];
    _pillScrollHeight.priority = UILayoutPriorityRequired;
    [NSLayoutConstraint activateConstraints:@[
        _pillScrollHeight,
        [_pillStack.leadingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.leadingAnchor constant:14],
        [_pillStack.trailingAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.trailingAnchor constant:-14],
        [_pillStack.topAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.topAnchor constant:4],
        [_pillStack.bottomAnchor constraintEqualToAnchor:_pillScrollView.contentLayoutGuide.bottomAnchor constant:-4]
    ]];
    _allPillButton = [self pillButtonWithKey:nil];

    _errorLabel = [[UILabel alloc] init];
    _errorLabel.font = LCScaledFont(12, UIFontWeightRegular);
    _errorLabel.textColor = [UIColor systemOrangeColor];
    _errorLabel.numberOfLines = 0;
    _errorLabel.lineBreakMode = NSLineBreakByWordWrapping;
    _errorLabel.adjustsFontForContentSizeCategory = YES;
    _errorLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_errorLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                 forAxis:UILayoutConstraintAxisHorizontal];
    [_errorLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisVertical];
    _errorRetryButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _errorRetryButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *retryConfig = [UIButtonConfiguration grayButtonConfiguration];
    retryConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    retryConfig.contentInsets = NSDirectionalEdgeInsetsMake(8, 12, 8, 12);
    retryConfig.title = LCLocalized(@"重试");
    _errorRetryButton.configuration = retryConfig;
    [_errorRetryButton addTarget:self
                          action:@selector(retrySelectedSource)
                forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [_errorRetryButton.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        [_errorRetryButton.heightAnchor constraintGreaterThanOrEqualToConstant:44]
    ]];
    _errorContainer = [[UIView alloc] init];
    _errorContainer.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *errorRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        _errorLabel, _errorRetryButton
    ]];
    errorRow.axis = UILayoutConstraintAxisHorizontal;
    errorRow.alignment = UIStackViewAlignmentCenter;
    errorRow.spacing = 8;
    errorRow.translatesAutoresizingMaskIntoConstraints = NO;
    [_errorContainer addSubview:errorRow];
    [NSLayoutConstraint activateConstraints:@[
        [errorRow.leadingAnchor constraintEqualToAnchor:_errorContainer.leadingAnchor constant:16],
        [errorRow.trailingAnchor constraintEqualToAnchor:_errorContainer.trailingAnchor constant:-16],
        [errorRow.topAnchor constraintEqualToAnchor:_errorContainer.topAnchor constant:4],
        [errorRow.bottomAnchor constraintEqualToAnchor:_errorContainer.bottomAnchor constant:-4]
    ]];
    _errorContainer.hidden = YES;

    _sortLayoutControl = [[LCUpdaterSortLayoutControl alloc] init];
    UIView *pillRow = LCUpdaterPillRowWithControl(_pillScrollView, _sortLayoutControl);

    UIStackView *topStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        _headerContainer, pillRow, _errorContainer]];
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 6;
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topStack];
    _topCollapser = [[LCUpdaterTopBarCollapser alloc] initWithStack:topStack hostView:self.view];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _tableView.rowHeight = UITableViewAutomaticDimension;
    _tableView.estimatedRowHeight = 88;
    [_tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [_tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _tableRefresh = [[UIRefreshControl alloc] init];
    [_tableRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _tableView.refreshControl = _tableRefresh;
    [self.view addSubview:_tableView];

    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.sectionInset = UIEdgeInsetsMake(12, 16, 16, 16);
    flow.minimumLineSpacing = 12;
    flow.minimumInteritemSpacing = 12;
    _collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    _collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    _collectionView.dataSource = self;
    _collectionView.delegate = self;
    _collectionView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _collectionView.alwaysBounceVertical = YES;
    [_collectionView registerClass:[LCUpdaterBrowseGridCell class] forCellWithReuseIdentifier:@"grid"];
    [_collectionView registerClass:[LCUpdaterBrowseCardCell class] forCellWithReuseIdentifier:@"card"];
    _collectionRefresh = [[UIRefreshControl alloc] init];
    [_collectionRefresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    _collectionView.refreshControl = _collectionRefresh;
    [self.view addSubview:_collectionView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:4],
        [topStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.topAnchor constraintEqualToAnchor:topStack.bottomAnchor constant:4],
        [_tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_collectionView.topAnchor constraintEqualToAnchor:topStack.bottomAnchor constant:4],
        [_collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];

    [self refreshControlMenus];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_topCollapser expandAnimated:NO];
    // Pick up layout/sort restored from a config backup while this page
    // already existed.
    LCUpdaterBrowseLayout layout = LCUpdaterLoadBrowseLayout(_preferenceStorage);
    LCUpdaterBrowseSort sort = LCUpdaterLoadBrowseSort(_preferenceStorage);
    if (layout != _layout || sort != _sort) {
        BOOL layoutChanged = layout != _layout;
        _layout = layout;
        _sort = sort;
        [self refreshControlMenus];
        if (layoutChanged) {
            [self rebuildPills];
        }
        [self applyFilter];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self scrollSelectedPillIntoViewAnimated:NO];
    });
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width;
    if (width >= 1.0 && fabs(width - _lastLayoutWidth) > 0.5) {
        _lastLayoutWidth = width;
        [self refreshWarningHeader];
        [self rebuildPills];
        [self refreshControlMenus];
        [self applyFilter];
        [_collectionView.collectionViewLayout invalidateLayout];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    if (@available(iOS 13.0, *)) {
        boldChanged = previousTraitCollection.legibilityWeight !=
            self.traitCollection.legibilityWeight;
    }
    if (categoryChanged || boldChanged) {
        [self handleMetricsChange];
    }
}

- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    [self handleMetricsChange];
}

- (void)handleMetricsChange {
    if (!self.isViewLoaded) {
        return;
    }
    [self refreshWarningHeader];
    [self rebuildPills];
    [self refreshControlMenus];
    [self applyFilter];
    [_collectionView.collectionViewLayout invalidateLayout];
}

- (NSString *)layoutTitle:(LCUpdaterBrowseLayout)layout {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3: return LCLocalized(@"3 列网格");
        case LCUpdaterBrowseLayoutGrid4: return LCLocalized(@"4 列网格");
        case LCUpdaterBrowseLayoutCards: return LCLocalized(@"横排卡片");
        case LCUpdaterBrowseLayoutList:
        default: return LCLocalized(@"列表");
    }
}

- (NSString *)sortTitle:(LCUpdaterBrowseSort)sort {
    switch (sort) {
        case LCUpdaterBrowseSortRecent: return LCLocalized(@"最近更新");
        case LCUpdaterBrowseSortName: return LCLocalized(@"名称 A–Z");
        case LCUpdaterBrowseSortDefault:
        default: return LCLocalized(@"默认排序");
    }
}

- (void)refreshControlMenus {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *layoutActions = [NSMutableArray array];
    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList), @(LCUpdaterBrowseLayoutGrid3),
                                     @(LCUpdaterBrowseLayoutGrid4), @(LCUpdaterBrowseLayoutCards)];
    NSArray<NSString *> *layoutSymbols = @[@"list.bullet", @"square.grid.3x3.fill",
                                           @"square.grid.4x3.fill", @"rectangle.stack.fill"];
    for (NSUInteger i = 0; i < layouts.count; i++) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)layouts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self layoutTitle:layout]
                                               image:[UIImage systemImageNamed:layoutSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            [weakSelf selectLayout:layout];
        }];
        action.state = layout == _layout ? UIMenuElementStateOn : UIMenuElementStateOff;
        [layoutActions addObject:action];
    }
    _sortLayoutControl.layoutButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"布局") children:layoutActions];
    [_sortLayoutControl setLayoutSymbol:layoutSymbols[(NSUInteger)_layout]
                                  value:[self layoutTitle:_layout]];

    NSMutableArray<UIMenuElement *> *sortActions = [NSMutableArray array];
    NSArray<NSNumber *> *sorts = @[@(LCUpdaterBrowseSortDefault), @(LCUpdaterBrowseSortRecent),
                                   @(LCUpdaterBrowseSortName)];
    NSArray<NSString *> *sortSymbols = @[@"arrow.up.arrow.down", @"clock", @"textformat.abc"];
    for (NSUInteger i = 0; i < sorts.count; i++) {
        LCUpdaterBrowseSort sort = (LCUpdaterBrowseSort)sorts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self sortTitle:sort]
                                               image:[UIImage systemImageNamed:sortSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            [weakSelf selectSort:sort];
        }];
        action.state = sort == _sort ? UIMenuElementStateOn : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    _sortLayoutControl.sortButton.menu =
        [UIMenu menuWithTitle:LCLocalized(@"排序") children:sortActions];
    [_sortLayoutControl setSortSymbol:@"arrow.up.arrow.down"
                                value:[self sortTitle:_sort]];
}

- (void)selectLayout:(LCUpdaterBrowseLayout)layout {
    if (layout == _layout) {
        return;
    }
    _layout = layout;
    LCUpdaterSaveBrowseLayout(_preferenceStorage, layout);
    LCUpdaterLightHaptic();
    [self refreshControlMenus];
    [self rebuildPills];
    [self applyFilter];
    [_collectionView.collectionViewLayout invalidateLayout];
}

- (void)selectSort:(LCUpdaterBrowseSort)sort {
    if (sort == _sort) {
        return;
    }
    _sort = sort;
    LCUpdaterSaveBrowseSort(_preferenceStorage, sort);
    LCUpdaterLightHaptic();
    [self refreshControlMenus];
    [self applyFilter];
}

- (void)close {
    // Inside the manager this dismisses the whole sheet; presented on its own
    // it dismisses just this page.
    UIViewController *presenter = self.tabBarController ?: self.presentingViewController;
    [presenter dismissViewControllerAnimated:YES completion:nil];
}

/// 1.5.1: same Add Source flow as 源管理 (LCUpdaterPresentAddSource).
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}

- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}

- (void)refreshWarningHeader {
    for (UIView *subview in [_headerContainer.subviews copy]) {
        [subview removeFromSuperview];
    }
    CGFloat width = MAX(self.view.bounds.size.width, 1.0);
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(width, _snapshot, _displayMap,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        NO);
    if (!header) {
        _headerContainer.hidden = YES;
        return;
    }
    _headerContainer.hidden = NO;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [_headerContainer addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:_headerContainer.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:_headerContainer.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:_headerContainer.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:_headerContainer.bottomAnchor]
    ]];
    [self.view setNeedsLayout];
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    NSString *previousKey = [_selectedSourceKey copy];
    BOOL wasRetrying = _retrying;
    id focusedBefore = UIAccessibilityFocusedElement(
        UIAccessibilityNotificationVoiceOverIdentifier);
    UIButton *removedButton = previousKey.length ? _pillButtons[previousKey] : nil;
    BOOL retryWasRemovedSource = wasRetrying && previousKey.length &&
        [previousKey isEqualToString:_retrySourceKey];
    _snapshot = snapshot;
    _snapshotGeneration++;
    _displayMapSignature = nil;
    [_resolutionCache removeAllObjects];
    [_sizeCache removeAllObjects];
    [_tableRefresh endRefreshing];
    [_collectionRefresh endRefreshing];
    NSArray *sources = [(_snapshot.jsonStatuses ?: @[]) arrayByAddingObjectsFromArray:_snapshot.gitHubStatuses ?: @[]];
    _sources = [sources sortedArrayUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    NSMutableArray<NSArray<LCSourceApp *> *> *sortedBySource =
        [NSMutableArray arrayWithCapacity:_sources.count];
    for (LCSourceStatus *status in _sources) {
        [sortedBySource addObject:
            [status.apps sortedArrayUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
                return [a.name localizedStandardCompare:b.name];
            }] ?: @[]];
    }
    _nameSortedAppsBySource = sortedBySource;
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    BOOL selectedRemoved = previousKey.length && ![availableKeys containsObject:previousKey];
    if (selectedRemoved) {
        _selectedSourceKey = nil;
    }
    if (_retrySourceKey.length && ![availableKeys containsObject:_retrySourceKey]) {
        _retrying = NO;
        _retrySourceKey = nil;
        _retryGeneration++;
    }
    BOOL focusWasRemoved = selectedRemoved &&
        ((removedButton && focusedBefore == removedButton) ||
         (wasRetrying && focusedBefore == _errorRetryButton) ||
         (retryWasRemovedSource && [focusedBefore isKindOfClass:[UIButton class]]));
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [self refreshWarningHeader];
    [self rebuildPills];
    [self applyFilter];
    if (selectedRemoved) {
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
                                        LCLocalized(@"来源已移除，显示全部来源。"));
        if (focusWasRemoved && UIAccessibilityIsVoiceOverRunning()) {
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification,
                                            _allPillButton);
        }
    }
}

- (void)manualRefresh {
    if (_layout == LCUpdaterBrowseLayoutList || _entries.count == 0) {
        [_tableRefresh beginRefreshing];
    } else {
        [_collectionRefresh beginRefreshing];
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}

- (LCUpdaterTargetResolution *)resolutionForApp:(LCSourceApp *)app {
    // Pointer + stable key: duplicate same-source/bundle/name entries in
    // one snapshot must not share a cached resolution.
    NSString *key = [NSString stringWithFormat:@"%p|%@", app,
                     LCUpdaterBrowseEntryStableKey(app)];
    LCUpdaterTargetResolution *cached = key.length ? _resolutionCache[key] : nil;
    if (cached) {
        return cached;
    }
    LCUpdaterTargetResolution *resolution = LCUpdaterResolutionForSourceApp(app, _snapshot);
    if (key.length && resolution) {
        _resolutionCache[key] = resolution;
    }
    return resolution;
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)
measuredSourceHeadsForCurrentSurfacesWithViewport:(CGFloat)viewport {
    if (!_snapshot) {
        return @[];
    }
    CGFloat safeViewport = MAX(viewport, 1.0);
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *surfaces = [NSMutableArray array];
    BOOL accessibilitySize =
        UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory);
    if (accessibilitySize) {
        CGFloat maxPillWidth = MAX(44.0, safeViewport - 32.0);
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(13, UIFontWeightSemibold),
                                         MAX(20.0, MIN(maxPillWidth - 28.0, safeViewport)))];
    }
    if (_layout == LCUpdaterBrowseLayoutList) {
        CGFloat cellWidth = MAX(safeViewport - 32.0, 1.0);
        // Fixed 68x30 action pill: no all-apps traversal to measure titles.
        CGFloat textWidth = MAX(40.0, cellWidth - kCellMargin - kAppIconSize - kIconTextGap -
                                      kTextButtonGap - kActionPillWidth - kCellMargin);
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(12, UIFontWeightRegular),
                                         textWidth)];
    } else if (_layout == LCUpdaterBrowseLayoutGrid3 ||
               _layout == LCUpdaterBrowseLayoutGrid4) {
        CGFloat available = MAX(safeViewport - 32.0, 1.0);
        NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
        CGFloat spacing = 12.0 * (CGFloat)(columns - 1);
        CGFloat cellWidth = floor((available - spacing) / (CGFloat)columns);
        CGFloat textWidth = MAX(cellWidth - 8.0, 1.0) * 2.0;
        [surfaces addObject:
            LCUpdaterMeasuredSourceHeads(_snapshot,
                                         LCScaledFont(11, UIFontWeightRegular),
                                         textWidth)];
    }
    return surfaces;
}

- (NSDictionary<NSString *, NSNumber *> *)gridMarkerBudgetsForCurrentViewport:(CGFloat)viewport {
    NSMutableDictionary<NSString *, NSNumber *> *budgets = [NSMutableDictionary dictionary];
    if (!_snapshot || (_layout != LCUpdaterBrowseLayoutGrid3 &&
                       _layout != LCUpdaterBrowseLayoutGrid4)) {
        return budgets;
    }
    CGFloat safeViewport = MAX(viewport, 1.0);
    CGFloat available = MAX(safeViewport - 32.0, 1.0);
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12.0 * (CGFloat)(columns - 1);
    CGFloat cellWidth = floor((available - spacing) / (CGFloat)columns);
    CGFloat textWidth = MAX(cellWidth - 8.0, 1.0);
    NSUInteger budget = LCUpdaterMeasuredGridMarkerBudget(
        LCScaledFont(11, UIFontWeightRegular), textWidth, 2);
    if (budget == 0) {
        return budgets;
    }
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(_snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length) {
            budgets[key] = @(budget);
        }
    }
    return budgets;
}

- (void)rebuildPills {
    CGFloat viewport = self.view.bounds.size.width;
    if (viewport < 1.0) {
        viewport = UIScreen.mainScreen.bounds.size.width;
    }
    NSString *signature = [NSString stringWithFormat:@"%lu|%ld|%.2f|%@|%d",
        (unsigned long)_snapshotGeneration, (long)_layout, viewport,
        self.traitCollection.preferredContentSizeCategory ?: @"",
        UIAccessibilityIsBoldTextEnabled() ? 1 : 0];
    if (![signature isEqualToString:_displayMapSignature]) {
        _displayMapSignature = signature;
        _displayMap = LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
            _snapshot, [self measuredSourceHeadsForCurrentSurfacesWithViewport:viewport],
            [self gridMarkerBudgetsForCurrentViewport:viewport]);
    }
    NSUInteger totalApps = 0;
    for (LCSourceStatus *status in _sources) {
        totalApps += status.apps.count;
    }
    NSMutableArray<NSString *> *orderedKeys = [NSMutableArray arrayWithObject:@""];
    for (LCSourceStatus *status in _sources) {
        [orderedKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    NSMutableSet<NSString *> *wanted = [NSMutableSet setWithArray:orderedKeys];
    for (NSString *key in [_pillButtons.allKeys copy]) {
        if (![wanted containsObject:key]) {
            UIButton *gone = _pillButtons[key];
            [_pillStack removeArrangedSubview:gone];
            [gone removeFromSuperview];
            [_pillButtons removeObjectForKey:key];
        }
    }
    for (UIView *view in [_pillStack.arrangedSubviews copy]) {
        [_pillStack removeArrangedSubview:view];
    }
    CGFloat tallest = 32.0;
    for (NSString *key in orderedKeys) {
        UIButton *button = nil;
        NSString *baseTitle = nil;
        NSString *accessibleBase = nil;
        NSUInteger count = totalApps;
        if (key.length == 0) {
            button = _allPillButton;
            baseTitle = LCLocalized(@"全部");
            accessibleBase = LCLocalized(@"全部");
        } else {
            for (LCSourceStatus *status in _sources) {
                if ([LCUpdaterSourceKeyForStatus(status) isEqualToString:key]) {
                    count = status.apps.count;
                    LCUpdaterSourceDisplayIdentity *identity = _displayMap[key];
                    baseTitle = identity.wideDisplayName.length
                        ? identity.wideDisplayName : status.name;
                    accessibleBase = identity.accessibleLabel.length
                        ? identity.accessibleLabel
                        : [NSString stringWithFormat:@"%@, %@",
                           status.name ?: @"", LCUpdaterDisplayIdentityForSourceKey(
                               _displayMap, key, status.name, status.url, status.isGitHub,
                               status.gitHubFullName).spokenOrigin ?: @""];
                    break;
                }
            }
            if (!baseTitle.length) {
                continue;
            }
            button = _pillButtons[key];
            if (!button) {
                button = [self pillButtonWithKey:key];
                _pillButtons[key] = button;
            }
        }
        NSString *visibleTitle = LCLocalizedFormat(@"%@ (%lu)", baseTitle, (unsigned long)count);
        NSString *accessible = LCLocalizedFormat(@"%@，%lu 个应用", accessibleBase, (unsigned long)count);
        objc_setAssociatedObject(button, &kLCUpdaterPillTitleAssociation, visibleTitle,
                                 OBJC_ASSOCIATION_COPY_NONATOMIC);
        button.accessibilityLabel = accessible;
        [_pillStack addArrangedSubview:button];
        [self updatePillButtonMetrics:button];
        NSLayoutConstraint *height = objc_getAssociatedObject(
            button, &kLCUpdaterPillHeightConstraintAssociation);
        tallest = MAX(tallest, ceil(height.constant));
    }
    _pillScrollHeight.constant = MAX(40.0, tallest + 8.0);
    [self refreshPillSelection];
    [_pillScrollView layoutIfNeeded];
    BOOL fits = _pillScrollView.contentSize.width <= _pillScrollView.bounds.size.width + 0.5;
    _pillScrollView.scrollEnabled = !fits;
    _pillScrollView.alwaysBounceHorizontal = !fits;
    _pillScrollView.showsHorizontalScrollIndicator = !fits;
    if (fits) {
        _pillScrollView.contentOffset = CGPointZero;
    } else {
        CGFloat maxOffset = MAX(_pillScrollView.contentSize.width -
                                _pillScrollView.bounds.size.width, 0);
        CGPoint offset = _pillScrollView.contentOffset;
        _pillScrollView.contentOffset = CGPointMake(MIN(MAX(offset.x, 0), maxOffset), 0);
    }
}

- (UIButton *)pillButtonWithKey:(NSString *)key {
    UIButton *button = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                             forAxis:UILayoutConstraintAxisVertical];
    NSLayoutConstraint *width = [button.widthAnchor constraintEqualToConstant:44];
    NSLayoutConstraint *height = [button.heightAnchor constraintEqualToConstant:32];
    [NSLayoutConstraint activateConstraints:@[width, height]];
    objc_setAssociatedObject(button, &kLCUpdaterPillWidthConstraintAssociation, width,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, &kLCUpdaterPillHeightConstraintAssociation, height,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak typeof(self) weakSelf = self;
    __weak UIButton *weakButton = button;
    NSString *pillKey = [key copy];
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakSelf selectSourceKey:pillKey scrollToButton:weakButton];
    }] forControlEvents:UIControlEventTouchUpInside];
    // Stash key and display title for selection restyling.
    objc_setAssociatedObject(button, &kLCUpdaterPillKeyAssociation, pillKey,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    return button;
}

- (void)updatePillButtonMetrics:(UIButton *)button {
    CGFloat viewport = MAX(self.view.bounds.size.width, _lastLayoutWidth);
    if (viewport < 1.0) {
        viewport = UIScreen.mainScreen.bounds.size.width;
    }
    NSString *title = objc_getAssociatedObject(button, &kLCUpdaterPillTitleAssociation);
    UIButtonConfiguration *config = button.configuration ?: [UIButtonConfiguration plainButtonConfiguration];
    config.title = title;
    config.titleLineBreakMode = NSLineBreakByTruncatingTail;
    config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
    LCApplyBrowseButtonFont(config);
    button.configuration = config;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = NO;
    CGSize textSize = [title sizeWithAttributes:
        @{NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]}];
    CGFloat width = MIN(ceil(textSize.width) + 28.0, MAX(44.0, viewport - 28.0));
    NSLayoutConstraint *widthConstraint = objc_getAssociatedObject(
        button, &kLCUpdaterPillWidthConstraintAssociation);
    NSLayoutConstraint *heightConstraint = objc_getAssociatedObject(
        button, &kLCUpdaterPillHeightConstraintAssociation);
    widthConstraint.constant = width;
    heightConstraint.constant = 32.0;
}

- (void)refreshPillSelection {
    for (UIView *subview in _pillStack.arrangedSubviews) {
        if (![subview isKindOfClass:[UIButton class]]) {
            continue;
        }
        UIButton *button = (UIButton *)subview;
        NSString *key = objc_getAssociatedObject(button, &kLCUpdaterPillKeyAssociation);
        BOOL selected = (key == nil && _selectedSourceKey == nil) ||
                        [key isEqualToString:_selectedSourceKey];
        NSString *title = objc_getAssociatedObject(button, &kLCUpdaterPillTitleAssociation);
        UIButtonConfiguration *config = selected
            ? [UIButtonConfiguration filledButtonConfiguration]
            : [UIButtonConfiguration plainButtonConfiguration];
        if (!selected) {
            config.background.backgroundColor = [UIColor secondarySystemBackgroundColor];
            config.baseForegroundColor = [UIColor labelColor];
        }
        config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        config.contentInsets = NSDirectionalEdgeInsetsMake(6, 14, 6, 14);
        config.title = title;
        config.titleLineBreakMode = NSLineBreakByTruncatingTail;
        config.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
        LCApplyBrowseButtonFont(config);
        button.configuration = config;
        button.titleLabel.numberOfLines = 1;
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        button.accessibilityTraits = selected
            ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
            : UIAccessibilityTraitButton;
        button.accessibilityValue = selected ? LCLocalized(@"已选择") : nil;
    }
}

- (void)selectSourceKey:(NSString *)key scrollToButton:(UIButton *)button {
    if ((key == nil && _selectedSourceKey == nil) ||
        [key isEqualToString:_selectedSourceKey]) {
        return;
    }
    _selectedSourceKey = [key copy];
    LCUpdaterLightHaptic();
    [self applyFilter];
    if (!button) {
        button = _selectedSourceKey.length ? _pillButtons[_selectedSourceKey] : _allPillButton;
    }
    [self scrollPillButtonIntoView:button animated:YES];
}

- (void)scrollSelectedPillIntoViewAnimated:(BOOL)animated {
    UIButton *button = _selectedSourceKey.length ? _pillButtons[_selectedSourceKey] : _allPillButton;
    [self scrollPillButtonIntoView:button animated:animated];
}

- (void)scrollPillButtonIntoView:(UIButton *)button animated:(BOOL)animated {
    if (!button) {
        return;
    }
    [_pillScrollView layoutIfNeeded];
    CGRect frame = [button convertRect:button.bounds toView:_pillScrollView];
    // convertRect:toView: yields bounds coordinates (origin = contentOffset);
    // convert to content coordinates, then clamp via policy so a
    // long-name pill is never scrolled into the hidden left area.
    CGFloat offset = LCUpdaterPillScrollOffset(frame.origin.x, frame.size.width,
                                               _pillScrollView.bounds.size.width,
                                               _pillScrollView.contentSize.width, 14.0);
    [_pillScrollView setContentOffset:CGPointMake(offset, 0) animated:animated];
}

- (LCSourceStatus *)selectedSourceStatus {
    if (!_selectedSourceKey) {
        return nil;
    }
    for (LCSourceStatus *status in _sources) {
        if ([LCUpdaterSourceKeyForStatus(status) isEqualToString:_selectedSourceKey]) {
            return status;
        }
    }
    return nil;
}

- (NSString *)browseEntryKeyForCell:(UIView *)cell {
    if ([cell isKindOfClass:[UITableViewCell class]]) {
        NSIndexPath *indexPath = [_tableView indexPathForCell:(UITableViewCell *)cell];
        if (indexPath && indexPath.row < (NSInteger)_entries.count) {
            return LCUpdaterBrowseEntryStableKey(_entries[indexPath.row]);
        }
    } else if ([cell isKindOfClass:[UICollectionViewCell class]]) {
        NSIndexPath *indexPath = [_collectionView indexPathForCell:(UICollectionViewCell *)cell];
        if (indexPath && indexPath.item < (NSInteger)_entries.count) {
            return LCUpdaterBrowseEntryStableKey(_entries[indexPath.item]);
        }
    }
    return nil;
}

- (NSString *)focusedInstallEntryKeyForElement:(id)focused {
    if (!focused) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterAppCell class]]) {
            continue;
        }
        LCUpdaterAppCell *appCell = (LCUpdaterAppCell *)cell;
        if ((id)appCell.actionButton == focused) {
            return [self browseEntryKeyForCell:cell];
        }
    }
    for (UICollectionViewCell *cell in _collectionView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterBrowseCardCell class]]) {
            continue;
        }
        LCUpdaterBrowseCardCell *cardCell = (LCUpdaterBrowseCardCell *)cell;
        if ((id)cardCell.installActionControl == focused) {
            return [self browseEntryKeyForCell:cell];
        }
    }
    return nil;
}

- (UIButton *)visibleInstallControlForEntryKey:(NSString *)entryKey {
    if (entryKey.length == 0) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterAppCell class]] ||
            ![entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            continue;
        }
        UIButton *button = ((LCUpdaterAppCell *)cell).actionButton;
        if (button && !button.hidden && !button.accessibilityElementsHidden) {
            return button;
        }
    }
    for (UICollectionViewCell *cell in _collectionView.visibleCells) {
        if (![cell isKindOfClass:[LCUpdaterBrowseCardCell class]] ||
            ![entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            continue;
        }
        UIButton *button = ((LCUpdaterBrowseCardCell *)cell).installActionControl;
        if (button && !button.hidden && !button.accessibilityElementsHidden) {
            return button;
        }
    }
    return nil;
}

- (UIView *)visibleDetailsTargetForEntryKey:(NSString *)entryKey {
    if (entryKey.length == 0) {
        return nil;
    }
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if ([cell isKindOfClass:[LCUpdaterAppCell class]] &&
            [entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            return cell;
        }
    }
    for (UICollectionViewCell *cell in _collectionView.visibleCells) {
        if (![entryKey isEqualToString:[self browseEntryKeyForCell:cell] ?: @""]) {
            continue;
        }
        if ([cell isKindOfClass:[LCUpdaterBrowseCardCell class]]) {
            return ((LCUpdaterBrowseCardCell *)cell).detailsControl;
        }
        if ([cell isKindOfClass:[LCUpdaterBrowseGridCell class]]) {
            return ((LCUpdaterBrowseGridCell *)cell).detailsControl;
        }
    }
    return nil;
}

- (void)applyFilter {
    id focusedBefore = UIAccessibilityIsVoiceOverRunning()
        ? UIAccessibilityFocusedElement(UIAccessibilityNotificationVoiceOverIdentifier) : nil;
    NSString *focusedInstallKey = [self focusedInstallEntryKeyForElement:focusedBefore];
    NSMutableArray<NSString *> *availableKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _sources) {
        [availableKeys addObject:LCUpdaterSourceKeyForStatus(status)];
    }
    _selectedSourceKey = LCUpdaterBrowseEffectiveSourceKey(_selectedSourceKey, availableKeys);

    NSString *query = LCUpdaterNormalizeBrowseQuery(_search.searchBar.text);
    NSMutableArray<LCSourceApp *> *entries = [NSMutableArray array];
    for (NSUInteger i = 0; i < _sources.count; i++) {
        LCSourceStatus *status = _sources[i];
        if (_selectedSourceKey &&
            ![LCUpdaterSourceKeyForStatus(status) isEqualToString:_selectedSourceKey]) {
            continue;
        }
        // Per-source name order is cached at snapshot time; filtering
        // preserves it, so the default sort needs no further work.
        NSArray<LCSourceApp *> *apps = i < _nameSortedAppsBySource.count
            ? _nameSortedAppsBySource[i] : status.apps;
        for (LCSourceApp *app in apps) {
            if (LCUpdaterBrowseMatchesQuery(query, app.name, app.bundleIdentifier,
                                            app.sourceName, app.gitHubFullName)) {
                [entries addObject:app];
            }
        }
    }
    _entries = LCUpdaterBrowseSortedItems(entries, _sort,
        ^NSString *(LCSourceApp *app) { return app.name; },
        ^NSDate *(LCSourceApp *app) { return app.latestVersion.releaseDate; },
        ^NSString *(LCSourceApp *app) { return app.sourceName; },
        ^NSString *(LCSourceApp *app) { return app.bundleIdentifier; });

    LCSourceStatus *selected = [self selectedSourceStatus];
    BOOL selectedExists = selected != nil;
    BOOL selectedFailed = selected.errorMessage.length > 0;
    NSUInteger selectedUsableCount = selected.apps.count;
    _browseState = LCUpdaterResolveBrowseState(
        _snapshot != nil,
        selectedExists,
        selectedFailed,
        selectedUsableCount,
        _sources.count,
        query,
        _entries.count);
    if (_browseState.showsTopErrorBar && selected.errorMessage.length) {
        _errorLabel.text = selected.errorMessage;
        _errorContainer.hidden = NO;
    } else {
        _errorLabel.text = nil;
        _errorContainer.hidden = YES;
    }
    BOOL retryingSelected = _retrying &&
        [LCUpdaterSourceKeyForStatus(selected) isEqualToString:_retrySourceKey];
    NSString *retryTitle = retryingSelected ? LCLocalized(@"正在重试…") : LCLocalized(@"重试");
    UIButtonConfiguration *retryConfig = _errorRetryButton.configuration;
    retryConfig.title = retryTitle;
    _errorRetryButton.configuration = retryConfig;
    _errorRetryButton.enabled = !retryingSelected;
    _errorRetryButton.accessibilityLabel = [self retryControlTitleForSelectedSource:selected];
    [self refreshPillSelection];
    [self updateContentVisibility];
    [_tableView reloadData];
    [_collectionView reloadData];
    if (focusedInstallKey.length > 0) {
        [_tableView layoutIfNeeded];
        [_collectionView layoutIfNeeded];
        if (![self visibleInstallControlForEntryKey:focusedInstallKey] &&
            UIAccessibilityIsVoiceOverRunning()) {
            UIView *detailsTarget = [self visibleDetailsTargetForEntryKey:focusedInstallKey];
            UIView *target = detailsTarget ?:
                ([_sortLayoutControl.sortButton isDescendantOfView:self.view]
                    ? _sortLayoutControl.sortButton : nil);
            if (target) {
                UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, target);
            }
        }
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    if (_search.isActive) {
        [_topCollapser expandAnimated:YES];
        return;
    }
    [_topCollapser handleScrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDragging:scrollView
                             willDecelerate:decelerate
                                   velocity:[scrollView.panGestureRecognizer
                                       velocityInView:scrollView]];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tableView && scrollView != _collectionView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
}
- (void)updateContentVisibility {
    // Empty states always render in the table so the existing empty cell
    // (with its add-source / retry actions) covers every layout.
    BOOL showTable = _layout == LCUpdaterBrowseLayoutList || _entries.count == 0;
    _tableView.hidden = !showTable;
    _collectionView.hidden = showTable;
    if (@available(iOS 15.0, *)) {
        if (@available(iOS 15.0, *)) { [self setContentScrollView:showTable ? _tableView : _collectionView forEdge:NSDirectionalRectEdgeTop]; }
    }
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    // Debounce typing; clearing the query applies immediately.
    NSUInteger generation = ++_searchGeneration;
    if (LCUpdaterNormalizeBrowseQuery(_search.searchBar.text).length == 0) {
        [self applyFilter];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (controller && controller->_searchGeneration == generation) {
            [controller applyFilter];
        }
    });
}

- (void)openVersionsForApp:(LCSourceApp *)app {
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                        installed:installed
                                                                                         versions:app.versions
                                                                                            match:match
                                                                                 bundleIdentifier:app.bundleIdentifier
                                                                                          iconURL:app.iconURL];
    page.appDescription = app.appDescription;
    page.appSubtitle = app.subtitle;
    page.selectedSourceApp = app;
    page.sourceDisplayMap = _displayMap;
    [self.navigationController pushViewController:page animated:YES];
}

- (void)retrySelectedSource {
    if (_retrying || !_snapshot) {
        return;
    }
    LCSourceStatus *selected = [self selectedSourceStatus];
    if (!selected) {
        return;
    }
    _retrying = YES;
    _retrySourceKey = [LCUpdaterSourceKeyForStatus(selected) copy];
    NSUInteger generation = ++_retryGeneration;
    [self applyFilter];
    NSString *sourceKey = [_retrySourceKey copy];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:selected
                                                        completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller || controller->_retryGeneration != generation ||
            !controller->_retrying ||
            ![controller->_retrySourceKey isEqualToString:sourceKey]) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        if (controller->_retryGeneration == generation) {
            controller->_retrying = NO;
            controller->_retrySourceKey = nil;
            controller->_retryGeneration++;
            [controller applyFilter];
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                          object:snapshot];
    }];
}

- (NSString *)retryControlTitleForSelectedSource:(LCSourceStatus *)selected {
    BOOL retryingSelected = _retrying && selected &&
        [LCUpdaterSourceKeyForStatus(selected) isEqualToString:_retrySourceKey];
    if (retryingSelected) {
        return LCLocalized(@"正在重试…");
    }
    LCUpdaterSourceDisplayIdentity *identity =
        selected ? LCUpdaterDisplayIdentityForSourceKey(
            _displayMap, LCUpdaterSourceKeyForStatus(selected), selected.name,
            selected.url, selected.isGitHub, selected.gitHubFullName) : nil;
    NSString *source = identity.spokenOrigin.length ? identity.spokenOrigin :
        (selected.name ?: LCLocalized(@"来源"));
    return LCLocalizedFormat(@"重新加载 %@", source);
}

#pragma mark UITableView

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _entries.count > 0 ? (NSInteger)_entries.count : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_entries.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        empty.actionHandler = nil;
        empty.actionButton.enabled = YES;
        empty.actionButton.accessibilityLabel = nil;
        __weak typeof(self) weakSelf = self;
        LCSourceStatus *selected = [self selectedSourceStatus];
        LCUpdaterSourceDisplayIdentity *identity = selected
            ? LCUpdaterDisplayIdentityForSourceKey(
                _displayMap, LCUpdaterSourceKeyForStatus(selected), selected.name,
                selected.url, selected.isGitHub, selected.gitHubFullName)
            : nil;
        BOOL retryingSelected = _retrying && selected &&
            [LCUpdaterSourceKeyForStatus(selected) isEqualToString:_retrySourceKey];
        switch (_browseState.state) {
            case LCUpdaterBrowsePresentationStateLoading: {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"正在加载软件源") detail:LCLocalized(@"正在读取所有 JSON 源和 GitHub Releases…") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateNoMatches: {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"没有匹配的应用") detail:LCLocalized(@"试试其他关键词，或清空搜索。") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateNoSources: {
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"软件源还是空的") detail:LCLocalized(@"添加 JSON 源或 GitHub 仓库后，应用会按来源显示在这里。") actionTitle:LCLocalized(@"添加软件源")];
            empty.actionButton.accessibilityLabel = LCLocalized(@"添加软件源");
            empty.actionHandler = ^{
                LCUpdaterPresentAddSource(weakSelf);
            };
            break;
            }
            case LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty: {
            [empty configureSymbol:@"exclamationmark.triangle"
                              title:LCLocalized(@"此源加载失败")
                             detail:LCLocalizedFormat(@"%@ · %@",
                                                      selected.errorMessage ?: @"",
                                                      identity.accessibleLabel ?: @"")
                        actionTitle:retryingSelected ? LCLocalized(@"正在重试…") : LCLocalized(@"重试")];
            empty.actionButton.enabled = !retryingSelected;
            empty.actionButton.accessibilityLabel =
                [self retryControlTitleForSelectedSource:selected];
            empty.actionHandler = ^{
                LCUpdaterBrowseViewController *controller = weakSelf;
                if (controller) {
                    LCUpdaterLightHaptic();
                    [controller retrySelectedSource];
                }
            };
            break;
            }
            case LCUpdaterBrowsePresentationStateEmptySelectedSource: {
            [empty configureSymbol:@"tray" title:LCLocalized(@"此源没有应用") detail:LCLocalized(@"源返回的内容中没有可安装的 IPA。") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateEmptyAllSources: {
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"没有可浏览的应用") detail:LCLocalized(@"软件源没有返回应用，请检查源状态。") actionTitle:nil];
            break;
            }
            case LCUpdaterBrowsePresentationStateContent:
            default:
            break;
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCSourceApp *app = _entries[indexPath.row];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    LCUpdaterConfigureSourceAppCell(cell, app, _snapshot, _displayMap ?: @{},
                                    self, _selectedSourceKey == nil,
                                    [self resolutionForApp:app]);
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row >= (NSInteger)_entries.count) {
        return;
    }
    [self openVersionsForApp:_entries[indexPath.row]];
}

#pragma mark UICollectionView

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)_entries.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    LCSourceApp *app = _entries[indexPath.item];
    BOOL showSource = _selectedSourceKey == nil;
    LCUpdaterTargetResolution *resolution = [self resolutionForApp:app];
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForSourceApp(app, _displayMap);
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"无可用版本"));
    NSString *capturedName = app.name ?: @"";
    NSString *capturedBundle = app.bundleIdentifier.length
        ? app.bundleIdentifier : installed.bundleIdentifier;
    __weak typeof(self) weakSelf = self;
    if (_layout == LCUpdaterBrowseLayoutCards) {
        LCUpdaterBrowseCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"card"
                                                                                  forIndexPath:indexPath];
        NSString *subtitle = LCBrowseCardSubtitleText(app.subtitle, app.appDescription);
        NSString *detailsLabel = LCUpdaterDetailsAccessibilityLabel(
            app.name, version, resolution, installed, subtitle,
            showSource ? identity : nil);
        [cell configureName:app.name
                    version:version
                   subtitle:subtitle
                     source:showSource ? identity.wideDisplayName : nil
    detailsAccessibilityLabel:detailsLabel
                actionTitle:LCUpdaterResolutionActionTitle(resolution)
                actionStyle:LCUpdaterResolutionActionStyle(resolution)
    installAccessibilityLabel:LCUpdaterInstallAccessibilityLabel(
                resolution, app.name, version, identity)
                    iconURL:app.iconURL
                       icon:installed.icon];
        cell.detailsHandler = ^{
            LCUpdaterBrowseViewController *controller = weakSelf;
            if (controller) {
                [controller openVersionsForApp:app];
            }
        };
        LCUpdaterTargetResolution *capturedResolution = resolution;
        LCSourceVersion *capturedTarget = target;
        LCUpdaterSourceDisplayIdentity *capturedIdentity = identity;
        NSString *capturedVersion = version;
        NSString *capturedInstalledVersion = installed.version;
        NSString *capturedActionTitle = LCUpdaterResolutionActionTitle(resolution);
        NSURL *capturedIconURL = app.iconURL;
        UIImage *capturedIcon = installed.icon;
        cell.actionHandler = capturedResolution.hasAllowedDownload
            ? ^{
                LCUpdaterBrowseViewController *controller = weakSelf;
                if (!controller || !capturedTarget) { return; }
                LCUpdaterDownloadThenInstallWithSourceIdentity(
                    controller, capturedName, capturedInstalledVersion,
                    capturedVersion, capturedTarget, capturedBundle,
                    capturedActionTitle, capturedIdentity, capturedIconURL, capturedIcon);
            } : nil;
        return cell;
    }
    LCUpdaterBrowseGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"grid"
                                                                              forIndexPath:indexPath];
    [cell configureName:app.name
                version:LCUpdaterGridPlainVersion(resolution, version)
                 status:LCUpdaterResolutionGridStatus(resolution, installed)
                iconURL:app.iconURL
                   icon:installed.icon];
    [cell setDetailsAccessibilityLabel:LCUpdaterDetailsAccessibilityLabel(
        app.name, version, resolution, installed, nil,
        showSource ? identity : nil)];
    cell.detailsHandler = ^{
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (controller) {
            [controller openVersionsForApp:app];
        }
    };
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    if (indexPath.item >= (NSInteger)_entries.count) {
        return;
    }
    [self openVersionsForApp:_entries[indexPath.item]];
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)layout
  sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    CGFloat available = collectionView.bounds.size.width - 32; // section insets
    LCSourceApp *app = indexPath.item < (NSInteger)_entries.count
        ? _entries[indexPath.item] : nil;
    BOOL showSource = _selectedSourceKey == nil;
    NSString *sizeKey = [NSString stringWithFormat:@"%p|%@|%ld|%.2f|%d|%@|%d",
        app, LCUpdaterBrowseEntryStableKey(app), (long)_layout, available,
        showSource ? 1 : 0,
        self.traitCollection.preferredContentSizeCategory ?: @"",
        UIAccessibilityIsBoldTextEnabled() ? 1 : 0];
    NSValue *cachedSize = _sizeCache[sizeKey];
    if (cachedSize) {
        return cachedSize.CGSizeValue;
    }
    LCUpdaterTargetResolution *resolution = app ? [self resolutionForApp:app] : nil;
    NSString *version = LCUpdaterResolutionVersionString(
        resolution, app.latestVersion.displayVersion ?: LCLocalized(@"无可用版本"));
    LCUpdaterSourceDisplayIdentity *identity = app
        ? LCUpdaterDisplayIdentityForSourceApp(app, _displayMap) : nil;
    if (_layout == LCUpdaterBrowseLayoutCards) {
        NSString *subtitle = LCBrowseCardSubtitleText(app.subtitle, app.appDescription);
        NSString *actionTitle = LCUpdaterResolutionActionTitle(resolution);
        CGFloat actionWidth = actionTitle.length ? kActionPillWidth : 0;
        CGFloat detailsWidth = MAX(available - (actionTitle.length
                                                ? actionWidth + kTextButtonGap + kCellMargin : 0), 1);
        CGFloat textWidth = MAX(detailsWidth - (16 + 56 + 12 + 6 + 12 + 12), 40);
        NSArray<NSString *> *lines = @[
            app.name ?: @"",
            version ?: @"",
            subtitle ?: @"",
            showSource ? (identity.wideDisplayName ?: @"") : @""
        ];
        NSArray<UIFont *> *fonts = @[
            LCScaledFont(16, UIFontWeightSemibold),
            LCScaledMono(13, UIFontWeightMedium),
            LCScaledFont(12, UIFontWeightRegular),
            LCScaledFont(12, UIFontWeightRegular)
        ];
        CGFloat textHeight = 0;
        NSUInteger visibleLines = 0;
        const NSUInteger lineCaps[4] = {2, 1, 2, 1};
        for (NSUInteger i = 0; i < lines.count; i++) {
            if (lines[i].length == 0) {
                continue;
            }
            textHeight += LCUpdaterMeasuredTextHeight(lines[i], fonts[i], textWidth, lineCaps[i]);
            visibleLines++;
        }
        if (visibleLines > 1) {
            textHeight += 3.0 * (CGFloat)(visibleLines - 1);
        }
        CGFloat actionHeight = actionTitle.length ? kActionPillHeight : 0;
        CGFloat height = MAX(MAX(56.0, textHeight), actionHeight) + 24.0;
        CGSize size = CGSizeMake(MAX(available, 1), ceil(height));
        _sizeCache[sizeKey] = [NSValue valueWithCGSize:size];
        return size;
    }
    NSUInteger columns = LCUpdaterBrowseColumnCount(_layout);
    CGFloat spacing = 12 * (CGFloat)(columns - 1);
    CGFloat width = floor((available - spacing) / (CGFloat)columns);
    CGSize size = CGSizeMake(MAX(width, 1), LCUpdaterGridCellHeight());
    _sizeCache[sizeKey] = [NSValue valueWithCGSize:size];
    return size;
}

@end

#pragma mark - Bind GitHub repo

@implementation LCUpdaterBindViewController {
    LCGitHubRepo *_repo;
    NSArray<LCInstalledApp *> *_installed;
}
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _repo = repo;
        _installed = [installed copy] ?: @[];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"绑定应用");
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)_installed.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? LCLocalized(@"当前绑定") : LCLocalized(@"已安装的应用");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? LCLocalized(@"绑定后，这个仓库的 Releases 会按该包名参与更新检查。") : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"b"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"b"];
        cell.detailTextLabel.numberOfLines = 2;
    }
    if (indexPath.section == 0) {
        cell.textLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"未绑定");
        cell.detailTextLabel.text = LCLocalized(@"点击清除绑定");
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textColor = _repo.bundleIdentifier.length ? [UIColor labelColor] : [UIColor secondaryLabelColor];
        return cell;
    }
    LCInstalledApp *app = _installed[indexPath.row];
    cell.textLabel.text = app.displayName;
    cell.detailTextLabel.text = app.secondaryLabel;
    cell.textLabel.textColor = [UIColor labelColor];
    BOOL selected = _repo.bundleIdentifier.length && [app.bundleIdentifier caseInsensitiveCompare:_repo.bundleIdentifier] == NSOrderedSame;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        _repo.bundleIdentifier = nil;
    } else {
        _repo.bundleIdentifier = _installed[indexPath.row].bundleIdentifier;
        _repo.displayName = _installed[indexPath.row].displayName;
    }
    [[LCUpdaterService sharedService] saveGitHubRepo:_repo];
    [tableView reloadData];
}
@end

#pragma mark - Add source

@implementation LCUpdaterAddSourceViewController {
    UITextField *_field;
    UILabel *_hint;
    BOOL _previewing;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"添加源");
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"添加") style:UIBarButtonItemStyleDone target:self action:@selector(confirm)];
    [self.tableView registerClass:[UITableViewCell class] forCellReuseIdentifier:@"c"];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_field becomeFirstResponder];
}
- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return LCLocalized(@"JSON 源或 GitHub 仓库");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return LCLocalized(@"支持 AltStore / SideStore 风格的 JSON 源地址，以及 GitHub 仓库链接（https://github.com/owner/repo 或 owner/repo）。系统会自动识别类型。");
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"c" forIndexPath:indexPath];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (!_field) {
        _field = [[UITextField alloc] initWithFrame:CGRectZero];
        _field.translatesAutoresizingMaskIntoConstraints = NO;
        _field.placeholder = LCLocalized(@"https://example.com/apps.json 或 owner/repo");
        _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _field.autocorrectionType = UITextAutocorrectionTypeNo;
        _field.keyboardType = UIKeyboardTypeURL;
        _field.clearButtonMode = UITextFieldViewModeWhileEditing;
        _field.returnKeyType = UIReturnKeyDone;
        _field.font = LCScaledFont(15, UIFontWeightRegular);
        _field.adjustsFontForContentSizeCategory = YES;
        [_field addTarget:self action:@selector(textChanged) forControlEvents:UIControlEventEditingChanged];
        [_field addTarget:self action:@selector(confirm) forControlEvents:UIControlEventEditingDidEndOnExit];
        _hint = [[UILabel alloc] init];
        _hint.translatesAutoresizingMaskIntoConstraints = NO;
        _hint.font = LCScaledFont(12, UIFontWeightRegular);
        _hint.adjustsFontForContentSizeCategory = YES;
        _hint.textColor = [UIColor secondaryLabelColor];
        _hint.numberOfLines = 0;
        _hint.text = LCLocalized(@"输入后将自动判断源类型。");
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_field, _hint]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
            [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
            [_field.heightAnchor constraintGreaterThanOrEqualToConstant:28]
        ]];
        objc_setAssociatedObject(self, "lc_add_cell", cell, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (_field.superview.superview != cell.contentView && _field.superview) {
        // Keep the existing input view if the table reloads this single row.
    }
    return cell;
}
- (void)textChanged {
    if (_previewing) { return; }
    NSString *text = _field.text;
    if ([text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        _hint.text = LCLocalized(@"输入后将自动判断源类型。");
        _hint.textColor = [UIColor secondaryLabelColor];
        return;
    }
    if ([LCUpdaterService inputLooksLikeGitHubRepo:text]) {
        _hint.text = LCLocalized(@"将添加为 GitHub 仓库源。");
        _hint.textColor = [UIColor systemPurpleColor];
    } else {
        _hint.text = LCLocalized(@"将添加为 JSON 软件源。");
        _hint.textColor = [UIColor systemBlueColor];
    }
}
- (void)showInlineError:(NSString *)message {
    _hint.text = message.length ? message : LCLocalized(@"无法添加");
    _hint.textColor = [UIColor systemRedColor];
    LCUpdaterNotifyHaptic(NO);
}
// Preview first, add second: the user sees the source name and app/version
// count before committing, and a failed fetch shows inline in red instead of
// an alert — and never triggers a full refresh of every other source.
- (void)confirm {
    if (_previewing) { return; }
    NSString *text = _field.text;
    _previewing = YES;
    _hint.text = LCLocalized(@"正在预览来源…");
    _hint.textColor = [UIColor secondaryLabelColor];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] previewSourceFromInput:text completion:^(NSString *title, NSString *detail, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_previewing = NO;
        if (error || !title.length) {
            [controller showInlineError:error.localizedDescription];
            return;
        }
        NSString *message = detail.length ? [NSString stringWithFormat:@"%@\n%@", title, detail]
                                          : title;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"添加这个源？")
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"添加") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            LCUpdaterAddSourceViewController *inner = weakSelf;
            if (!inner) { return; }
            NSError *addError = [[LCUpdaterService sharedService] addSourceFromInput:text];
            if (addError) {
                [inner showInlineError:addError.localizedDescription];
                return;
            }
            LCUpdaterNotifyHaptic(YES);
            [inner dismissViewControllerAnimated:YES completion:^{
                LCUpdaterRefreshAfterSourceChange();
            }];
        }]];
        [controller presentViewController:alert animated:YES completion:nil];
    }];
}
@end

static void LCUpdaterPresentAddSource(UIViewController *host) {
    if (!host) {
        return;
    }
    LCUpdaterAddSourceViewController *page = [[LCUpdaterAddSourceViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [host presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Token


#pragma mark - Plugin self-update helpers

/// Joins two complete localized sentences. English needs the separating
/// space after the first full stop; Chinese does not want one.
static NSString *LCUpdaterJoinSentences(NSString *first, NSString *second) {
    if (!first.length) {
        return second ?: @"";
    }
    if (!second.length) {
        return first;
    }
    return [first stringByAppendingFormat:@"%@%@", LCUpdaterUsesEnglish() ? @" " : @"", second];
}

/// Returns YES only when the prompt was actually presented, so callers can
/// avoid marking a one-per-session prompt as consumed when the host is busy.
static BOOL LCUpdaterShowRestartPrompt(UIViewController *host, NSString *message) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter || presenter.presentedViewController) {
        return NO;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"需要重启")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"稍后") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"立即重启") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSError *error = nil;
        if (![[LCUpdaterSelfUpdate sharedUpdater] restartLiveContainer:&error]) {
            UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
            UIAlertController *fail = [UIAlertController alertControllerWithTitle:LCLocalized(@"未能自动重启")
                                                                         message:error.localizedDescription ?: LCLocalized(@"请从多任务中划掉 LiveContainer 后再打开。")
                                                                  preferredStyle:UIAlertControllerStyleAlert];
            [fail addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:fail animated:YES completion:nil];
        }
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
    return YES;
}

static void LCUpdaterStartPluginInstall(UIViewController *host) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter) {
        return;
    }
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在更新插件")
                                                                  message:LCLocalized(@"正在下载、校验并重新签名 LCAppUpdater.dylib…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *weakWait = wait;
    [presenter presentViewController:wait animated:YES completion:^{
        // 1.5.7: the progress block used to be nil, so this alert sat on
        // one static line while the download ran. Now it shows the live
        // download percent, then the verify/sign stage (the download
        // reports real progress since 1.5.7 switched it to a download
        // task; the 100% call marks the end of the download, after which
        // validation and ZSign run with no finer progress to report).
        [[LCUpdaterSelfUpdate sharedUpdater] installLatestWithProgress:^(int64_t received, int64_t expected) {
            UIAlertController *alert = weakWait;
            if (!alert) { return; }
            if (expected > 0 && received < expected) {
                double pct = (double)received / (double)expected * 100.0;
                alert.message = LCLocalizedFormat(@"正在下载 LCAppUpdater.dylib… %.0f%%", pct);
            } else if (expected > 0) {
                alert.message = LCLocalized(@"正在校验并签名…");
            } else {
                // Size unknown (no Content-Length): show bytes, no percent.
                alert.message = LCLocalizedFormat(@"正在下载 LCAppUpdater.dylib… %@", LCFormatSize(@(received)));
            }
        } completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [wait dismissViewControllerAnimated:YES completion:^{
                UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(top, message)) {
                        LCUpdaterLog(@"Restart prompt not shown (host busy) after plugin self-update: %@", message);
                    }
                    return;
                }
                UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? LCLocalized(@"更新完成") : LCLocalized(@"更新失败")
                                                                                message:message
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                [top presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}

static void LCUpdaterPresentPluginUpdate(UIViewController *host) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!presenter || !info.isNewer) {
        return;
    }
    // Same confirm sheet as app/tweak updates (Hui 2026-12-17: every
    // update prompt uses the new sheet, plugin self-update included).
    // Notes render in the sheet's scrollable card; only when the
    // excerpt cap truncates them does a footnote point at the full
    // text (Settings "查看完整更新说明"). Cancel/swipe-down just
    // closes; onConfirm fires after dismissal so the install wait
    // alert can present from the host.
    BOOL notesTruncated = NO;
    if (info.notes.length) {
        (void)LCUpdaterBoundedTextPrefix(info.notes, 8192, 2000, @"…", &notesTruncated);
    }
    LCUpdaterConfirmInstallViewController *sheet =
        [[LCUpdaterConfirmInstallViewController alloc] init];
    sheet.appName = @"LCAppUpdater";
    sheet.subtitle = LCLocalized(@"发现插件更新");
    sheet.fromVersion = LCUpdaterVersion;
    sheet.toVersion = info.version.length ? info.version : @"?";
    sheet.metaLine = info.size
        ? LCLocalizedFormat(@"大小：%@", LCFormatSize(info.size)) : nil;
    sheet.notesText = LCUpdaterConfirmNotesText(info.notes)
        ?: LCUpdaterConfirmNotesText(LCLocalized(@"该版本没有提供更新说明。"));
    sheet.footnote = notesTruncated
        ? LCLocalized(@"说明已截断，完整版见设置页。") : nil;
    sheet.confirmTitle = LCLocalized(@"立即更新");
    sheet.placeholderSymbol = @"arrow.down.app";
    sheet.onConfirm = ^{
        LCUpdaterStartPluginInstall(presenter);
    };
    LCUpdaterPresentConfirmSheet(presenter, sheet);
}

static UIView *LCUpdaterMakeSelfUpdateBanner(UIViewController *host, CGFloat width) {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!info.isNewer) {
        return nil;
    }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.adjustsFontForContentSizeCategory = YES;
    title.text = LCLocalized(@"发现插件更新");
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.adjustsFontForContentSizeCategory = YES;
    version.attributedText = LCVersionTransitionText(LCUpdaterVersion, info.version, YES);
    UIButton *update = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
    [update addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        LCUpdaterPresentPluginUpdate(host);
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:icon];
    [card addSubview:title];
    [card addSubview:version];
    [card addSubview:update];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:kAppIconSize],
        [icon.heightAnchor constraintEqualToConstant:kAppIconSize],
        [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [title.trailingAnchor constraintEqualToAnchor:update.leadingAnchor constant:-kTextButtonGap],
        [version.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [version.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [version.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:5],
        [version.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [update.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [update.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-8]
    ]];
    return wrap;
}

/// Config backup whitelist (1.5.1): this plugin's own user configuration
/// only, with the expected class for each key. The GitHub token is NEVER
/// in this list — a credential must never land in an exported file.
/// Transient state is excluded too: the pending install queue, the
/// reopen-hint flag, the legacy floating-button flag, the fixed self-update
/// repo (its setter is a no-op in 1.5.1), and the tweak original-payload
/// hashes. Note the JSON sources live under LCAltStoreSourceURLs (not
/// LCAppUpdater-prefixed) — included here by constant because it is the
/// software-sources list.
static NSDictionary<NSString *, Class> *LCConfigBackupWhitelist(void) {
    static NSDictionary<NSString *, Class> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            LCUpdaterJSONSourceDefaultsKey: [NSArray class],
            LCUpdaterGitHubReposDefaultsKey: [NSArray class],
            LCUpdaterTweakSourcesDefaultsKey: [NSDictionary class],
            LCUpdaterAppBindingsDefaultsKey: [NSDictionary class],
            // 1.5.9: the GitHub account name is a public username, not a
            // credential, so it may be backed up. The token stays out.
            LCUpdaterGitHubAccountDefaultsKey: [NSString class],
            LCUpdaterLanguageDefaultsKey: [NSString class],
            LCUpdaterSourceRefreshIntervalDefaultsKey: [NSNumber class],
            // 1.5.17: per-app archive keep count (NSNumber, 0-3).
            LCUpdaterAppArchiveKeepCountDefaultsKey: [NSNumber class],
            LCUpdaterFloatingPageModeDefaultsKey: [NSString class],
            // 1.5.20: browse-page layout and sort preferences.
            LCUpdaterBrowseLayoutDefaultsKey: [NSString class],
            LCUpdaterBrowseSortDefaultsKey: [NSString class],
            LCUpdaterBetaChannelDefaultsKey: [NSNumber class],
            kPillSideKey: [NSNumber class],
            kPillYKey: [NSNumber class],
        };
    });
    return map;
}

/// 1.5.16: diagnostics log viewer (Livebox idea). Read-only text view
/// over Caches/LCAppUpdater.log; share exports the file, "清空" truncates
/// it. The log itself redacts the GitHub token and the home path.
@interface LCUpdaterLogViewController : UIViewController
@end

@implementation LCUpdaterLogViewController {
    UITextView *_textView;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"日志");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _textView = [[UITextView alloc] init];
    _textView.editable = NO;
    _textView.selectable = YES;
    _textView.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular]];
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.textColor = [UIColor labelColor];
    _textView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    _textView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_textView];
    [NSLayoutConstraint activateConstraints:@[
        [_textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_textView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [_textView.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [_textView.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor]
    ]];
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"清空") style:UIBarButtonItemStylePlain target:self action:@selector(confirmClearLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(shareLog)]
    ];
    [self reloadLog];
}
- (void)reloadLog {
    NSString *text = LCUpdaterLogContents();
    _textView.text = text.length ? text : LCLocalized(@"日志为空。");
}
- (void)shareLog {
    NSURL *url = LCUpdaterLogFileURL();
    if (!url || ![[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"日志为空")
                                                                       message:LCLocalized(@"还没有任何日志可以导出。")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.lastObject;
    [self presentViewController:share animated:YES completion:nil];
}
- (void)confirmClearLog {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"清空日志")
                                                                   message:LCLocalized(@"确定要清空日志吗？此操作无法撤销。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"清空") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterLogClear();
        [weakSelf reloadLog];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

@implementation LCUpdaterChoiceViewController {
    NSString *_footer;
    NSArray<NSString *> *_options;
    NSInteger _selectedIndex;
    void (^_onSelect)(NSInteger index);
}

- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = title;
        _footer = [footer copy];
        _options = [options copy];
        _selectedIndex = selectedIndex;
        _onSelect = [onSelect copy];
    }
    return self;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_options.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _footer;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuseID = @"LCUpdaterChoiceCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseID];
    }
    cell.textLabel.text = _options[(NSUInteger)indexPath.row];
    cell.textLabel.numberOfLines = 0;
    BOOL selected = indexPath.row == _selectedIndex;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityTraits = selected
        ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
        : UIAccessibilityTraitButton;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == _selectedIndex) {
        return;
    }
    _selectedIndex = indexPath.row;
    LCUpdaterLightHaptic();
    [tableView reloadData];
    if (_onSelect) {
        _onSelect(indexPath.row);
    }
}

@end

@implementation LCUpdaterTokenViewController {
    NSString *_statusMessage;
    BOOL _checkingUpdate;
    BOOL _lastCheckFailed;
    // Last GitHub verify result (in-memory only; the token itself stays in
    // UserDefaults exactly as before — never moved to the Keychain silently).
    NSString *_githubVerifyMessage;
    NSString *_rateLimitText;
    BOOL _verifyingGitHub;
    // Config backup/restore (1.5.1): which document picker is showing —
    // 1 = exporting a backup, 2 = importing one. Distinguishes the two
    // flows in the shared UIDocumentPickerDelegate callbacks below.
    NSInteger _configBackupMode;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"设置");
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    // 1.3.0: no Save button. Settings save instantly, so closing with X
    // can never silently lose an edit.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 6;
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshHeaderCard];
    [self.tableView reloadData];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeaderCard];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)selfUpdateChanged {
    [self refreshHeaderCard];
    [self.tableView reloadData];
}

/// Header card (1.5.0): icon tile + name + version + update state in one
/// glance, with the Update pill laid out inside the card by Auto Layout.
/// The old design put the pill in a table cell's accessoryView — an
/// Auto Layout button there is laid out at the cell's left edge and
/// overlaps the title. Never use an Auto Layout view as accessoryView.
- (void)refreshHeaderCard {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = [self makeHeaderCardWithWidth:width];
    LCSizeTableHeader(self.tableView, header);
}

- (UIView *)makeHeaderCardWithWidth:(CGFloat)width {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 20;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:26 weight:UIImageSymbolWeightSemibold];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    icon.layer.cornerRadius = 14;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *name = [[UILabel alloc] init];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.font = LCScaledFont(20, UIFontWeightBold);
    name.textColor = [UIColor labelColor];
    name.adjustsFontForContentSizeCategory = YES;
    name.text = @"LCAppUpdater";
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.textColor = [UIColor secondaryLabelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.text = LCLocalizedFormat(@"版本 %@", LCUpdaterVersion);
    UILabel *state = [[UILabel alloc] init];
    state.translatesAutoresizingMaskIntoConstraints = NO;
    state.font = LCScaledFont(13, UIFontWeightRegular);
    state.adjustsFontForContentSizeCategory = YES;
    state.numberOfLines = 1;
    if (_checkingUpdate) {
        state.text = LCLocalized(@"正在检查更新…");
        state.textColor = [UIColor secondaryLabelColor];
    } else if (info.isNewer) {
        state.text = info.isPrerelease
            ? LCLocalizedFormat(@"发现测试版 %@", info.version)
            : LCLocalizedFormat(@"发现新版本 %@", info.version);
        state.textColor = [UIColor systemBlueColor];
    } else if (_lastCheckFailed) {
        state.text = LCLocalized(@"检查更新失败");
        state.textColor = [UIColor systemRedColor];
    } else {
        state.text = LCLocalizedFormat(@"已是最新版本 %@", LCUpdaterVersion);
        state.textColor = [UIColor systemGreenColor];
    }
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, version, state]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2.0;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:56],
        [icon.heightAnchor constraintEqualToConstant:56],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-8]
    ]];
    if (info.isNewer && !_checkingUpdate) {
        UIButton *update = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
        [update addTarget:self action:@selector(installPluginUpdate) forControlEvents:UIControlEventTouchUpInside];
        update.accessibilityLabel = LCLocalizedFormat(@"更新到 %@", info.version ?: @"");
        [card addSubview:update];
        [constraints addObjectsFromArray:@[
            [update.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
            [update.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [text.trailingAnchor constraintEqualToAnchor:update.leadingAnchor constant:-kTextButtonGap]
        ]];
    } else {
        [constraints addObject:[text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // 1.5.0: three sections — Sources, Plugin update, GitHub auth. The
    // version and About rows moved into the header card above.
    // 1.5.1: + Config backup (export / restore).
    // 1.5.16: + Diagnostics (log viewer).
    // 1.5.17: + Downloads (archive keep count + Downloads page).
    // 1.5.18: + Interface (floating button page mode).
    return 7;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        // 1.5.16: 源管理 + 源刷新间隔 (item 9).
        return 2;
    }
    if (section == 1) {
        LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        // 1.5.1: rows are check + "view full release notes" (when there
        // are notes to show). The repo is fixed to the default and is
        // neither displayed nor editable here; version and install live
        // in the header card.
        return ((info.isNewer && info.notes.length) ? 2 : 1) + 1; // + beta toggle
    }
    if (section == 3) {
        // 1.5.17: 下载管理 + 每个应用保留份数 (0-3 since 1.5.18).
        return 2;
    }
    if (section == 4) {
        return 1; // 1.5.18: floating-button page mode
    }
    if (section == 5) {
        return 2; // Back up config, Restore config
    }
    if (section == 6) {
        return 1; // 1.5.16: View log
    }
    return 6; // 1.5.9: 账号状态，Token 状态，编辑账号与 Token，验证连接，清除凭据，Token 说明
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"软件源");
    }
    if (section == 1) {
        return LCLocalized(@"插件更新");
    }
    if (section == 3) {
        return LCLocalized(@"下载");
    }
    if (section == 4) {
        return LCLocalized(@"界面与显示");
    }
    if (section == 5) {
        return LCLocalized(@"配置备份");
    }
    if (section == 6) {
        return LCLocalized(@"诊断");
    }
    return LCLocalized(@"GitHub 授权");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0 || section == 3 || section == 4 || section == 5 || section == 6) {
        return nil;
    }
    if (section == 1) {
        if (_statusMessage.length) {
            return _statusMessage;
        }
        // 1.5.1: one short line only — the repo is fixed (see
        // LCUpdaterSelfUpdate) and no longer shown or edited here.
        return LCLocalized(@"安装后需重启 LiveContainer 生效。");
    }
    // 1.5.6: no footer when there is no rate-limit status to show — the
    // "token is only used for the GitHub API, stored locally" note already
    // lives on the "About Tokens" (info) row, so repeating it here was
    // the redundant text.
    if (_rateLimitText.length) {
        return _rateLimitText;
    }
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 28;
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self tableView:tableView titleForFooterInSection:section].length ? UITableViewAutomaticDimension : 8;
}
- (void)styleSettingsCell:(UITableViewCell *)cell {
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.image = nil; // callers that want an icon set it below
}
/// Leading SF Symbol for a Settings row (1.5.0), same 16pt pattern as
/// the tab cells. Call after styleSettingsCell:.
- (void)setSettingsRowIcon:(UITableViewCell *)cell symbol:(NSString *)symbol tint:(UIColor *)tint {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium];
    cell.imageView.image = [UIImage systemImageNamed:symbol withConfiguration:config];
    cell.imageView.contentMode = UIViewContentModeCenter;
    cell.imageView.tintColor = tint ?: [UIColor systemBlueColor];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && indexPath.row == 1) {
        // 1.5.16 (item 9): how long a source's cache counts as fresh
        // before it is re-fetched. One row, four choices.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"refreshinterval"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"refreshinterval"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"clock.arrow.2.circlepath" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"源刷新间隔");
        cell.detailTextLabel.text = [self refreshIntervalLabel];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sources"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sources"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.full" tint:[UIColor systemBlueColor]];
        cell.textLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        cell.textLabel.text = LCLocalized(@"源管理");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        NSUInteger jsonCount = [[LCUpdaterService sharedService] jsonSourceURLs].count;
        NSUInteger repoCount = [[LCUpdaterService sharedService] gitHubRepos].count;
        cell.detailTextLabel.text = LCLocalizedFormat(@"JSON 源：%lu · GitHub 仓库：%lu",
                                                      (unsigned long)jsonCount,
                                                      (unsigned long)repoCount);
        return cell;
    }
    if (indexPath.section == 1) {
        LCUpdaterSelfUpdateInfo *sectionInfo = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        NSInteger betaRow = (sectionInfo.isNewer && sectionInfo.notes.length) ? 2 : 1;
        if (indexPath.row == betaRow) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"beta"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"beta"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"testtube.2" tint:[UIColor systemOrangeColor]];
            cell.textLabel.text = LCLocalized(@"接收测试版更新");
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = LCUpdaterBetaChannelEnabled();
            toggle.accessibilityLabel = LCLocalized(@"接收测试版更新");
            [toggle addTarget:self action:@selector(betaChannelToggled:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"chk"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"chk"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.clockwise" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = _checkingUpdate ? LCLocalized(@"正在检查…") : LCLocalized(@"检查插件更新");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
            if (info && !info.isNewer) {
                cell.detailTextLabel.text = LCLocalizedFormat(@"已是最新版本 %@", info.version);
            } else if (info.isNewer) {
                cell.detailTextLabel.text = info.isPrerelease
                    ? LCLocalizedFormat(@"发现测试版 %@", info.version)
                    : LCLocalizedFormat(@"发现新版本 %@", info.version);
            } else {
                // 1.5.1: no repo shown here — the repo is fixed, and the
                // check row shows only the check state.
                cell.detailTextLabel.text = nil;
            }
            cell.selectionStyle = _checkingUpdate ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            return cell;
        }
        // Row 1 (only when a newer version has notes): full release notes.
        // The Current Version row and the Install row moved into the
        // header card (1.5.0); the install pill no longer sits in a cell.
        // The repo row is gone in 1.5.1: the repo is fixed to the default
        // and is not displayed or editable.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notes"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"notes"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"doc.text" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"查看完整更新说明");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 2) {
        // 1.5.9: GitHub Access redesigned after dompling/LC-SS-widget-export
        // (LCFloatingMenu GitHub page; AGPL — approach only, no code copied).
        // The inline Token input row is gone: three versions of alignment
        // fixes (1.5.7 icon, 1.5.8 imageView, 1.5.9 constants) could not
        // make a secure field + eye + label sit right in a table cell, so
        // the Token is never shown in the table any more. Status is
        // read-only text; editing happens in one alert (see
        // editGitHubCredentials). No new storage: the token stays in
        // UserDefaults (LCAppUpdaterGitHubToken), the account is a new
        // UserDefaults key (LCAppUpdaterGitHubAccount) — dompling uses the
        // LC host Keychain, which this plugin does not migrate to.
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghaccount"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghaccount"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"person" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"账号");
            NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
            cell.detailTextLabel.text = account.length ? account : LCLocalized(@"未配置");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghtoken"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghtoken"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"lock" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Token");
            BOOL hasToken = [[LCUpdaterService sharedService] gitHubToken].length > 0;
            cell.detailTextLabel.text = hasToken ? LCLocalized(@"已保存") : LCLocalized(@"未配置");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 2) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghedit"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghedit"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"pencil" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"编辑账号与 Token");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            return cell;
        }
        if (indexPath.row == 3) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghverify"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ghverify"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"checkmark.shield" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = _verifyingGitHub ? LCLocalized(@"正在验证连接…") : LCLocalized(@"验证连接");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            // 1.5.6: no explanatory subtitle — the title is the action, and
            // the verify result (when there is one) is the subtitle. The
            // full Token explanation lives on the "About Tokens" row.
            cell.detailTextLabel.text = _githubVerifyMessage.length ? _githubVerifyMessage : nil;
            cell.selectionStyle = _verifyingGitHub ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (indexPath.row == 4) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghclear"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghclear"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"trash" tint:[UIColor systemRedColor]];
            cell.textLabel.text = LCLocalized(@"清除凭据");
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.textLabel.textAlignment = NSTextAlignmentNatural;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tokinfo"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"tokinfo"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"info.circle" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Token 说明");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 3) {
        // 1.5.17: Downloads — open the Downloads page, or pick how many
        // archived IPAs to keep per app (0-3 since 1.5.18, default 2). Both rows are
        // functional, not display-only.
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"downloads"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"downloads"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.down.circle" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"下载管理");
            cell.detailTextLabel.text = LCUpdaterDownloadsSummary();
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"archivekeep"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"archivekeep"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.and.arrow.down" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"每个应用保留份数");
        NSUInteger keep = LCUpdaterAppArchiveKeepCount();
        cell.detailTextLabel.text = keep == 0
            ? LCLocalized(@"安装成功后删除")
            : LCLocalizedFormat(@"%lu 份", (unsigned long)keep);
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 4) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"floatingpage"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"floatingpage"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"square.on.square" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"悬浮按钮显示页面");
        cell.detailTextLabel.text = LCUpdaterFloatingPageModeLabel(LCUpdaterFloatingPageModeGet());
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 5) {
        // 1.5.6: no subtitles — the row titles are the actions. Tapping a
        // row shows a short explanation alert first, then the file picker
        // (see confirmExportConfigBackup / confirmImportConfigBackup).
        BOOL isBackup = (indexPath.row == 0);
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:isBackup ? @"square.and.arrow.up" : @"square.and.arrow.down" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(isBackup ? @"备份配置" : @"恢复配置");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        return cell;
    }
    if (indexPath.section == 6) {
        // 1.5.16: diagnostics log viewer.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"log"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"log"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"doc.text.magnifyingglass" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"查看日志");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"about"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"about"];
    }
    return cell; // unreachable; every section is handled above
}

/// 1.5.16 (item 10): push the log viewer.
- (void)openLogViewer {
    LCUpdaterLogViewController *controller = [[LCUpdaterLogViewController alloc] init];
    [self.navigationController pushViewController:controller animated:YES];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0 && indexPath.row == 1) {
        [self pickRefreshInterval];
        return;
    }
    if (indexPath.section == 0) {
        LCUpdaterOpenSourceManagement(self.tabBarController);
        return;
    }
    if (indexPath.section == 3 && indexPath.row == 0) {
        LCUpdaterDownloadsViewController *page = [[LCUpdaterDownloadsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 3 && indexPath.row == 1) {
        [self pickArchiveKeepCount];
        return;
    }
    if (indexPath.section == 4 && indexPath.row == 0) {
        [self pickFloatingPageMode];
        return;
    }
    if (indexPath.section == 6) {
        [self openLogViewer];
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 0 && !_checkingUpdate) {
        [self checkPluginUpdate];
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 1) {
        LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        if (info.isNewer && info.notes.length) {
            LCUpdaterPresentFullNotes(self, LCLocalizedFormat(@"更新说明 · %@", info.version ?: @""), info.notes, YES);
        }
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 2) {
        [self editGitHubCredentials];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 3 && !_verifyingGitHub) {
        [self verifyGitHubConnection];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 4) {
        [self clearGitHubCredentials];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 5) {
        // 1.5.1: the full Token explanation moved off the footer onto
        // this detail page; the footer stays one short line.
        // 1.5.9: + the account sentence — the account is optional and only
        // used to check that the token belongs to the expected user.
        LCUpdaterPresentFullNotes(self, LCLocalized(@"Token 说明"),
            LCLocalized(@"账号可选，用于核对 Token 对应的用户；留空也可以正常使用。未配置 Token 时，GitHub API 限制为每小时 60 次请求。若更新仓库是私有的，检查插件更新也会返回 404，必须填写具备 Contents: Read 权限的 Token。建议使用权限尽量小的 fine-grained token。Token 保存在 LiveContainer 的 UserDefaults（LCAppUpdaterGitHubToken）中，不是钥匙串。"), NO);
        return;
    }
    if (indexPath.section == 5 && indexPath.row == 0) {
        [self confirmExportConfigBackup];
        return;
    }
    if (indexPath.section == 5 && indexPath.row == 1) {
        [self confirmImportConfigBackup];
        return;
    }
}
/// 1.5.16 (item 9): label for the current source-cache TTL.
- (NSString *)refreshIntervalLabel {
    NSTimeInterval ttl = LCUpdaterSourceCacheTTL();
    if (ttl == 3600) {
        return LCLocalized(@"1 小时");
    }
    if (ttl == 28800) {
        return LCLocalized(@"8 小时");
    }
    if (ttl == 0) {
        return LCLocalized(@"每次都刷新");
    }
    return LCLocalized(@"15 分钟");
}
/// 1.5.16 (item 9): four TTL choices in an action sheet. Takes effect on
/// the next check; nothing already cached is thrown away.
- (void)pickRefreshInterval {
    NSTimeInterval current = LCUpdaterSourceCacheTTL();
    NSArray<NSNumber *> *values = @[@(900), @(3600), @(28800), @(0)];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < values.count; i++) {
        NSTimeInterval value = values[i].doubleValue;
        [labels addObject:value == 3600 ? LCLocalized(@"1 小时")
            : value == 28800 ? LCLocalized(@"8 小时")
            : value == 0 ? LCLocalized(@"每次都刷新")
            : LCLocalized(@"15 分钟")];
        if (value == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"源刷新间隔")
               footer:LCLocalized(@"超过间隔的源才会在下次打开时重新下载；下拉刷新和刷新按钮总会强制刷新。")
              options:labels
        selectedIndex:selected
             onSelect:^(NSInteger index) {
                 [[NSUserDefaults standardUserDefaults] setObject:values[(NSUInteger)index]
                                                           forKey:LCUpdaterSourceRefreshIntervalDefaultsKey];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
/// 1.5.17: how many archived IPAs to keep per app (0-3 since 1.5.18, default 2).
/// Takes effect at once: lowering it prunes the extras right away.
/// The 2 GB global cap still applies on top.
- (void)pickArchiveKeepCount {
    NSUInteger current = LCUpdaterAppArchiveKeepCount();
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    for (NSUInteger value = 0; value <= 3; value++) {
        [labels addObject:value == 0
            ? LCLocalized(@"0 份（安装成功后删除）")
            : LCLocalizedFormat(@"%lu 份", (unsigned long)value)];
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"每个应用保留份数")
               footer:LCLocalized(@"每个应用最多保留几个已下载的 IPA 版本；超过 2 GB 时仍会自动删除最旧的文件。选择 0 份时，仅在确认安装成功且文件不再被使用后自动删除对应 IPA；安装失败、取消或暂时无法确认时会保留文件。")
              options:labels
        selectedIndex:(NSInteger)MIN(current, 3)
             onSelect:^(NSInteger index) {
                 [[NSUserDefaults standardUserDefaults] setObject:@(index)
                                                           forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
                 [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
- (void)pickFloatingPageMode {
    LCUpdaterFloatingPageMode current = LCUpdaterFloatingPageModeGet();
    NSArray<NSNumber *> *modes = @[
        @(LCUpdaterFloatingPageModeAppsOnly),
        @(LCUpdaterFloatingPageModeSourcesOnly),
        @(LCUpdaterFloatingPageModeBoth)
    ];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < modes.count; i++) {
        LCUpdaterFloatingPageMode mode = (LCUpdaterFloatingPageMode)modes[i].integerValue;
        [labels addObject:LCUpdaterFloatingPageModeLabel(mode)];
        if (mode == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"悬浮按钮显示页面")
               footer:LCLocalized(@"选择悬浮按钮在 LiveContainer 的哪些页面显示。长按底部标签栏仍可作为备用入口；由于该入口在部分机型或版本上不可靠，不提供完全隐藏。")
              options:labels
        selectedIndex:selected
             onSelect:^(NSInteger index) {
                 LCUpdaterFloatingPageModeSet((LCUpdaterFloatingPageMode)modes[(NSUInteger)index].integerValue);
                 [[LCUpdaterUI sharedUI] reloadOverlayPreference];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
- (void)installPluginUpdate {
    LCUpdaterPresentPluginUpdate(self);
}
- (void)betaChannelToggled:(UISwitch *)toggle {
    [[NSUserDefaults standardUserDefaults] setBool:toggle.on
                                            forKey:LCUpdaterBetaChannelDefaultsKey];
    LCUpdaterLightHaptic();
    // Re-check immediately so the offered build matches the channel.
    // Mid-check toggles queue one follow-up check instead of letting
    // the in-flight (old-channel) result present.
    if (!_checkingUpdate) {
        [self checkPluginUpdate];
    }
    // Mid-check: the updater discards the old-channel result and
    // re-runs itself; this completion then carries the new result.
}
- (void)checkPluginUpdate {
    _checkingUpdate = YES;
    _statusMessage = LCLocalized(@"正在检查更新…");
    [self refreshHeaderCard];
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_checkingUpdate = NO;
        if (error) {
            controller->_lastCheckFailed = YES;
            LCUpdaterNotifyHaptic(NO);
            controller->_statusMessage = error.localizedDescription;
            [controller refreshHeaderCard];
            [controller.tableView reloadData];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"检查更新失败")
                                                                           message:error.localizedDescription
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
            [controller presentViewController:alert animated:YES completion:nil];
            return;
        }
        controller->_lastCheckFailed = NO;
        if (info.isNewer) {
            LCUpdaterNotifyHaptic(YES);
            controller->_statusMessage = info.isPrerelease
                ? LCLocalizedFormat(@"发现测试版 %@。", info.version)
                : LCLocalizedFormat(@"发现新版本 %@。", info.version);
            [controller refreshHeaderCard];
            [controller.tableView reloadData];
            LCUpdaterPresentPluginUpdate(controller);
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        controller->_statusMessage = LCLocalizedFormat(@"已是最新版本 %@。", LCUpdaterVersion);
        [controller refreshHeaderCard];
        [controller.tableView reloadData];
    }];
}
/// Config backup (1.5.6): explain first, then pick a file. The old
/// subtitles said the same thing on every visit; now the explanation
/// only appears when the row is tapped, and the file picker follows
/// the Export tap.
- (void)confirmExportConfigBackup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"备份配置")
                                                                   message:LCLocalized(@"导出源、插件源与绑定到 JSON 文件。Token 不会包含在备份中。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *export = [UIAlertAction actionWithTitle:LCLocalized(@"导出") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf exportConfigBackup];
    }];
    [alert addAction:export];
    alert.preferredAction = export;
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)confirmImportConfigBackup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"恢复配置")
                                                                   message:LCLocalized(@"从备份 JSON 文件恢复源、插件源与绑定。备份中不含 Token，恢复后 Token 不变。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *choose = [UIAlertAction actionWithTitle:LCLocalized(@"选择文件") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf importConfigBackup];
    }];
    [alert addAction:choose];
    alert.preferredAction = choose;
    [self presentViewController:alert animated:YES completion:nil];
}
/// Config backup (1.5.1): collect the whitelisted preferences, write a
/// {name, version, exportTime, preferences} JSON document to a temp file,
/// and let the user pick where to save it with the Files picker. Same
/// concept as the backup/restore in LCFloatingMenu (LC-SS-widget-export),
/// implemented from scratch here — no code from that AGPL-3.0 repo.
- (void)exportConfigBackup {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *prefs = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, Class> *allowed = LCConfigBackupWhitelist();
    for (NSString *key in allowed) {
        id value = [defaults objectForKey:key];
        Class expected = allowed[key];
        if (!value || ![value isKindOfClass:expected]) { continue; }
        if (expected == [NSNumber class] && !LCUpdaterConfigNumberIsValid(value)) {
            continue;
        }
        // NSString/NSNumber are always JSON-safe; containers are checked.
        if (([value isKindOfClass:[NSArray class]] || [value isKindOfClass:[NSDictionary class]]) &&
            ![NSJSONSerialization isValidJSONObject:value]) { continue; }
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            // Bindings persisted before credential redaction must not
            // leak source-URL credentials into an exported file.
            value = LCUpdaterSanitizedAppBindings(value);
        }
        prefs[key] = value;
    }
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    NSDictionary *doc = @{
        @"name": @"LCAppUpdater",
        @"version": LCUpdaterVersion ?: @"",
        @"exportTime": [iso stringFromDate:[NSDate date]],
        @"preferences": prefs,
    };
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:doc options:NSJSONWritingPrettyPrinted error:&error];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"LCAppUpdater.json"];
    if (!data || ![data writeToFile:path options:NSDataWritingAtomic error:&error]) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"备份失败") message:LCLocalized(@"无法生成备份文件。") success:NO];
        return;
    }
    NSURL *fileURL = [NSURL fileURLWithPath:path];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[fileURL] asCopy:YES];
    _configBackupMode = 1;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

/// Config restore (1.5.1): pick a .json backup file and apply it.
- (void)importConfigBackup {
    UTType *jsonType = [UTType typeWithFilenameExtension:@"json"];
    if (!jsonType) { jsonType = UTTypeJSON; }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[jsonType] asCopy:YES];
    _configBackupMode = 2;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)restoreConfigFromURL:(NSURL *)url {
    BOOL accessing = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (accessing) { [url stopAccessingSecurityScopedResource]; }
    if (!data) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"恢复失败") message:LCLocalized(@"无法读取备份文件。") success:NO];
        return;
    }
    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    NSDictionary *doc = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    NSDictionary *prefs = nil;
    if (doc) {
        id inner = doc[@"preferences"];
        // Either the {preferences: {...}} document shape or a bare
        // preferences dictionary is accepted.
        prefs = [inner isKindOfClass:[NSDictionary class]] ? inner : doc;
    }
    if (!prefs) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"恢复失败") message:LCLocalized(@"不是有效的 LCAppUpdater 备份文件") success:NO];
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary<NSString *, Class> *allowed = LCConfigBackupWhitelist();
    NSUInteger restored = 0;
    BOOL needsRelaunchNote = NO;
    BOOL archiveKeepChanged = NO;
    for (NSString *key in prefs) {
        Class expected = allowed[key];
        if (!expected) { continue; } // never write arbitrary keys; the token is not whitelisted
        id value = prefs[key];
        if (![value isKindOfClass:expected]) { continue; }
        if (expected == [NSNumber class]) {
            if (!LCUpdaterConfigNumberIsValid(value)) { continue; }
            if ([key isEqualToString:LCUpdaterAppArchiveKeepCountDefaultsKey]) {
                value = @(LCUpdaterNormalizeAppArchiveKeepCount(value));
            } else if ([key isEqualToString:LCUpdaterSourceRefreshIntervalDefaultsKey]) {
                double interval = [(NSNumber *)value doubleValue];
                if (interval != 0 && interval != 900 && interval != 3600 && interval != 28800) {
                    continue;
                }
                value = @(interval);
            }
        }
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            value = LCUpdaterSanitizedAppBindings(value);
        }
        [defaults setObject:value forKey:key];
        restored++;
        if ([key isEqualToString:LCUpdaterAppArchiveKeepCountDefaultsKey]) {
            archiveKeepChanged = YES;
        }
        if ([key isEqualToString:LCUpdaterLanguageDefaultsKey] || [key isEqualToString:kPillSideKey] || [key isEqualToString:kPillYKey]) {
            needsRelaunchNote = YES;
        }
    }
    if (restored == 0) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"恢复失败") message:LCLocalized(@"不是有效的 LCAppUpdater 备份文件") success:NO];
        return;
    }
    // Sources, tweak sources and bindings are read from defaults on
    // demand, so they take effect as soon as the snapshot refreshes.
    // Floating-button page mode applies now; language and the saved pill
    // position apply on next launch.
    [[LCUpdaterUI sharedUI] reloadOverlayPreference];
    // Restored tweak sources may re-identify cached check results.
    [[LCUpdaterTweakManager sharedManager] pruneStaleUpdateResults];
    if (archiveKeepChanged) {
        [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (controller) { [controller.tableView reloadData]; }
    }];
    [self.tableView reloadData];
    NSString *message = LCLocalizedFormat(@"已恢复 %lu 项配置。", (unsigned long)restored);
    if (needsRelaunchNote) {
        message = [message stringByAppendingString:LCLocalized(@"语言与悬浮按钮位置在下次打开插件时生效。")];
    }
    [self showConfigBackupAlertWithTitle:LCLocalized(@"已恢复配置") message:message success:YES];
}

- (void)showConfigBackupAlertWithTitle:(NSString *)title message:(NSString *)message success:(BOOL)success {
    LCUpdaterNotifyHaptic(success);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                     message:message
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UIDocumentPickerDelegate (config backup / restore)

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (_configBackupMode == 1) {
        _configBackupMode = 0;
        [self showConfigBackupAlertWithTitle:LCLocalized(@"已导出配置") message:LCLocalized(@"备份文件已保存。") success:YES];
        return;
    }
    if (_configBackupMode != 2 || urls.count == 0) {
        _configBackupMode = 0;
        return;
    }
    _configBackupMode = 0;
    [self restoreConfigFromURL:urls.firstObject];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    _configBackupMode = 0;
}

/// GitHub Access (1.5.9): edit / verify / clear, after dompling's
/// LCFloatingMenu GitHub page (AGPL — flow only, this code is our own).
/// The token is never shown in the table any more; it lives only in the
/// edit alert's secure field while the user types it.
- (void)showGitHubMessage:(NSString *)message {
    if (self.presentedViewController) { return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"GitHub 授权")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)editGitHubCredentials {
    if (self.presentedViewController) { return; }
    NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"GitHub 访问配置")
                                                                   message:LCLocalized(@"账号可以留空。Token 留空会保留已保存的 Token。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = LCLocalized(@"GitHub 账号（可选）");
        field.text = account ?: @"";
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = LCLocalized(@"Token（留空保留原值）");
        field.secureTextEntry = YES;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.textContentType = UITextContentTypePassword;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"保存") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterTokenViewController *controller = weakSelf;
        UIAlertController *editor = weakAlert;
        if (!controller || !editor) { return; }
        [[LCUpdaterService sharedService] setGitHubAccount:editor.textFields[0].text];
        // An empty token keeps the saved one; only a non-empty value
        // overwrites it. The field is cleared so the token never lingers
        // in the alert.
        NSString *token = editor.textFields[1].text;
        if (token.length) {
            [[LCUpdaterService sharedService] setGitHubToken:token];
        }
        editor.textFields[1].text = @"";
        // A changed token invalidates the last verify result and the
        // rate-limit line.
        controller->_githubVerifyMessage = nil;
        controller->_rateLimitText = nil;
        [controller.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)clearGitHubCredentials {
    if (self.presentedViewController) { return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"清除 GitHub 凭据？")
                                                                   message:LCLocalized(@"将删除已保存的账号与 Token，之后检查更新会使用匿名访问。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"清除") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        [[LCUpdaterService sharedService] setGitHubAccount:nil];
        [[LCUpdaterService sharedService] setGitHubToken:nil];
        controller->_githubVerifyMessage = nil;
        controller->_rateLimitText = nil;
        [controller.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)verifyGitHubConnection {
    if (_verifyingGitHub || self.presentedViewController) { return; }
    if (![[LCUpdaterService sharedService] gitHubToken].length) {
        NSString *message = LCLocalized(@"请先配置 Token，再验证连接。");
        _githubVerifyMessage = message;
        [self.tableView reloadData];
        [self showGitHubMessage:message];
        return;
    }
    _verifyingGitHub = YES;
    _githubVerifyMessage = nil;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubTokenWithCompletion:^(BOOL valid, NSString *login, NSInteger remaining, NSInteger limit, NSDate *resetDate, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_verifyingGitHub = NO;
        NSString *message = nil;
        if (error || !valid) {
            LCUpdaterNotifyHaptic(NO);
            message = error.localizedDescription ?: LCLocalized(@"Token 无效");
        } else if (![login isKindOfClass:NSString.class] || !login.length || login.length > 100) {
            LCUpdaterNotifyHaptic(NO);
            message = LCLocalized(@"GitHub 返回的账号信息不完整，请稍后重试。");
        } else {
            NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
            if (account.length && [account caseInsensitiveCompare:login] != NSOrderedSame) {
                LCUpdaterNotifyHaptic(NO);
                message = LCLocalized(@"Token 对应的账号与已配置账号不一致，请检查账号或 Token。");
            } else {
                LCUpdaterNotifyHaptic(YES);
                message = LCLocalizedFormat(@"连接成功，当前账号：%@", login);
            }
        }
        controller->_githubVerifyMessage = message;
        if (remaining >= 0 && limit > 0) {
            NSString *reset = resetDate ? LCFormatDateTime(resetDate) : LCLocalized(@"未知");
            controller->_rateLimitText = LCLocalizedFormat(@"GitHub API 剩余额度：%ld / %ld，重置于 %@",
                                                           (long)remaining, (long)limit, reset);
        } else {
            controller->_rateLimitText = nil;
        }
        [controller.tableView reloadData];
        [controller showGitHubMessage:message];
    }];
}
@end

#pragma mark - Sources tab

static LCUpdaterSourceHealth LCUpdaterSourceHealthForStatus(LCSourceStatus *status) {
    NSUInteger appCount = status.apps.count ?: status.appCount;
    if (status.errorMessage.length && appCount == 0) {
        return LCUpdaterSourceHealthFailed;
    }
    if (status.errorMessage.length || status.usedCache) {
        return LCUpdaterSourceHealthCached;
    }
    return LCUpdaterSourceHealthHealthy;
}

static LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status) {
    if (!status.isGitHub || status.gitHubFullName.length == 0) {
        return nil;
    }
    for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
        if ([repo.fullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame) {
            return repo;
        }
    }
    return nil;
}

static void LCUpdaterConfirmSourceDeletion(UIViewController *host,
                                           LCSourceStatus *status,
                                           LCGitHubRepo *repo,
                                           void (^completion)(void)) {
    NSString *title = status.isGitHub ? LCLocalized(@"删除 GitHub 仓库源？") : LCLocalized(@"删除 JSON 软件源？");
    NSString *message = status.isGitHub
        ? LCLocalized(@"只会从本插件删除这个仓库；删除后不再参与更新检查。")
        : LCLocalized(@"这个地址会同时从 LiveContainer 的源列表中移除。");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"删除") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        if (status.isGitHub) {
            LCGitHubRepo *target = repo ?: LCUpdaterRepoForStatus(status);
            if (target) {
                [[LCUpdaterService sharedService] removeGitHubRepo:target];
            }
        } else if (status.url) {
            [[LCUpdaterService sharedService] removeJSONSourceURL:status.url];
        }
        if (completion) {
            completion();
        }
    }]];
    [host presentViewController:alert animated:YES completion:nil];
}

@interface LCUpdaterSourceDetailViewController : UITableViewController
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo * _Nullable)repo;
@end

@interface LCUpdaterSourcesViewController : UITableViewController
- (void)removeSourceFromDisplay:(LCSourceStatus *)status;
@end

@implementation LCUpdaterSourcesViewController {
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UIRefreshControl *_refresh;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"源管理");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"plus", LCLocalized(@"添加"), self, @selector(addSource));
    [self.tableView registerClass:[LCUpdaterSourceCell class] forCellReuseIdentifier:@"src"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sourcesChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    [self refreshSelfUpdateBanner];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshSelfUpdateBanner];
    }
}
- (void)selfUpdateChanged {
    [self refreshSelfUpdateBanner];
}
- (void)refreshSelfUpdateBanner {
    UIView *banner = LCUpdaterMakeSelfUpdateBanner(self, self.tableView.bounds.size.width ?: self.view.bounds.size.width);
    LCSizeTableHeader(self.tableView, banner);
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)sourcesChanged {
    [_refresh beginRefreshing];
    [self.tableView reloadData];
}
- (void)removeSourceFromDisplay:(LCSourceStatus *)status {
    if (!_snapshot || !status) {
        return;
    }
    BOOL (^matches)(LCSourceStatus *) = ^BOOL(LCSourceStatus *item) {
        if (item.isGitHub || status.isGitHub) {
            return item.isGitHub == status.isGitHub &&
                [item.gitHubFullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame;
        }
        return [item.url.absoluteString isEqualToString:status.url.absoluteString];
    };
    NSMutableArray<LCSourceStatus *> *json = [_snapshot.jsonStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *github = [_snapshot.gitHubStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepJSON = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepGitHub = [NSMutableArray array];
    for (LCSourceStatus *item in json) {
        if (!matches(item)) {
            [keepJSON addObject:item];
        }
    }
    for (LCSourceStatus *item in github) {
        if (!matches(item)) {
            [keepGitHub addObject:item];
        }
    }
    LCUpdaterSnapshot *display = [[LCUpdaterSnapshot alloc] init];
    display.installedApps = _snapshot.installedApps;
    display.unmatchedApps = _snapshot.unmatchedApps;
    display.updates = _snapshot.updates;
    display.upToDate = _snapshot.upToDate;
    display.library = _snapshot.library;
    display.jsonStatuses = keepJSON;
    display.gitHubStatuses = keepGitHub;
    display.refreshedAt = _snapshot.refreshedAt;
    display.updateCount = _snapshot.updateCount;
    _snapshot = display;
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [self.tableView reloadData];
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [_refresh endRefreshing];
    [self.tableView reloadData];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    if (section == 1) {
        NSUInteger count = _snapshot.jsonStatuses.count;
        return count > 0 ? (NSInteger)count : 1;
    }
    NSUInteger count = _snapshot.gitHubStatuses.count;
    return count > 0 ? (NSInteger)count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"状态");
    }
    if (section == 1) {
        return LCLocalizedFormat(@"JSON 软件源 · %lu", (unsigned long)_snapshot.jsonStatuses.count);
    }
    return LCLocalizedFormat(@"GitHub 仓库 · %lu", (unsigned long)_snapshot.gitHubStatuses.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        NSString *token = [[LCUpdaterService sharedService] gitHubToken];
        NSString *refresh = _snapshot.refreshedAt ? LCLocalizedFormat(@"上次刷新：%@", LCFormatRefreshText(_snapshot.refreshedAt)) : LCLocalized(@"尚未刷新");
        return LCLocalizedFormat(@"%@\nGitHub Token：%@", refresh, token.length ? LCLocalized(@"已配置") : LCLocalized(@"未配置（每小时限 60 次）"));
    }
    if (section == 1 || section == 2) {
        return LCLocalized(@"绿点正常，橙点使用缓存，红点加载失败。点按来源进入详情，可查看应用、绑定仓库或删除来源。");
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"st"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"st"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        NSUInteger json = _snapshot.jsonStatuses.count;
        NSUInteger gh = _snapshot.gitHubStatuses.count;
        cell.textLabel.text = LCLocalizedFormat(@"%lu 个 JSON 源 · %lu 个 GitHub 仓库", (unsigned long)json, (unsigned long)gh);
        cell.detailTextLabel.text = LCLocalizedFormat(@"软件源 %lu 个应用 · %lu 个可更新",
                                                      (unsigned long)_snapshot.library.count, (unsigned long)_snapshot.updateCount);
        return cell;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        BOOL json = indexPath.section == 1;
        [empty configureSymbol:json ? @"doc.text" : @"chevron.left.forwardslash.chevron.right"
                         title:json ? LCLocalized(@"还没有 JSON 软件源") : LCLocalized(@"还没有 GitHub 仓库")
                        detail:LCLocalized(@"添加后即可浏览应用、检查更新。")
                   actionTitle:LCLocalized(@"添加软件源")];
        __weak typeof(self) weakSelf = self;
        empty.actionHandler = ^{
            [weakSelf addSource];
        };
        return empty;
    }
    LCUpdaterSourceCell *cell = [tableView dequeueReusableCellWithIdentifier:@"src" forIndexPath:indexPath];
    LCSourceStatus *status = items[indexPath.row];
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForStatus(status, _displayMap);
    cell.titleLabel.text = identity.wideDisplayName.length
        ? identity.wideDisplayName : status.name;
    BOOL github = indexPath.section == 2;
    [cell setGitHubBadge:github];
    [cell setHealth:LCUpdaterSourceHealthForStatus(status)];
    NSMutableArray *lines = [NSMutableArray array];
    // 1.5.0: the URL line is dropped — the full URL already shows on the
    // source detail page; rows keep count · cache · refresh · binding.
    NSMutableArray *meta = [NSMutableArray array];
    [meta addObject:LCLocalizedFormat(@"%lu 个应用", (unsigned long)status.appCount)];
    if (status.usedCache) {
        [meta addObject:LCLocalized(@"缓存")];
    }
    if (status.lastRefresh) {
        [meta addObject:LCLocalizedFormat(@"刷新于 %@", LCFormatRefreshText(status.lastRefresh))];
    }
    if (status.boundBundleIdentifier.length) {
        [meta addObject:LCLocalizedFormat(@"已绑定 %@", status.boundBundleIdentifier)];
    }
    if (meta.count) {
        [lines addObject:[meta componentsJoinedByString:@" · "]];
    }
    if (status.errorMessage.length) {
        [lines addObject:status.errorMessage];
    }
    cell.detailLabel.text = [lines componentsJoinedByString:@"\n"];
    cell.detailLabel.textColor = (status.errorMessage.length || status.usedCache) ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
    NSString *spokenDetail = [lines componentsJoinedByString:@", "];
    cell.accessibilityLabel = spokenDetail.length
        ? [NSString stringWithFormat:@"%@, %@", identity.accessibleLabel, spokenDetail]
        : identity.accessibleLabel;
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        return NO;
    }
    NSArray *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    return items.count > 0;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) { return nil; }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) { return nil; }
    LCSourceStatus *status = items[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *retry = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                        title:LCLocalized(@"重试")
                                                                      handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterLightHaptic();
        [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:status completion:^(LCUpdaterSnapshot *snapshot) {
            LCUpdaterNotifyHaptic(YES);
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
            [controller applySnapshot:snapshot];
        }];
        completionHandler(YES);
    }];
    retry.backgroundColor = [UIColor systemBlueColor];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                               title:LCLocalized(@"删除")
                                                                             handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterConfirmSourceDeletion(controller, status, repo, ^{
            [controller removeSourceFromDisplay:status];
            LCUpdaterRefreshAfterSourceChange();
        });
        completionHandler(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[deleteAction, retry]];
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) {
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    __weak typeof(self) weakSelf = self;
    LCUpdaterConfirmSourceDeletion(self, status, repo, ^{
        [weakSelf removeSourceFromDisplay:status];
        LCUpdaterRefreshAfterSourceChange();
    });
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
    [self.navigationController pushViewController:page animated:YES];
}
@end

// Open one specific source's detail page (used by the warning banner, which
// names the failing source). Pushing the detail is deferred a tick so it does
// not race the Source Management push animation.
static void LCUpdaterOpenSourceDetail(UITabBarController *tabs, LCSourceStatus *status) {
    if (!tabs) { return; }
    if (!status) {
        LCUpdaterOpenSourceManagement(tabs);
        return;
    }
    LCUpdaterOpenSourceManagement(tabs);
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)tabs.selectedViewController : nil;
        if (!nav) { return; }
        LCGitHubRepo *repo = status.isGitHub ? LCUpdaterRepoForStatus(status) : nil;
        LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
        [nav pushViewController:page animated:YES];
    });
}

static void LCUpdaterOpenSourceManagement(UITabBarController *tabs) {
    if (!tabs) {
        return;
    }
    tabs.selectedIndex = 4;
    UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
        ? (UINavigationController *)tabs.selectedViewController
        : nil;
    if (!nav) {
        return;
    }
    for (UIViewController *controller in nav.viewControllers) {
        if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
            [nav popToViewController:controller animated:YES];
            return;
        }
    }
    LCUpdaterSourcesViewController *page = [[LCUpdaterSourcesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [nav pushViewController:page animated:YES];
}

#pragma mark - Source detail

@implementation LCUpdaterSourceDetailViewController {
    LCSourceStatus *_status;
    LCGitHubRepo *_repo;
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UIRefreshControl *_refresh;
}
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo *)repo {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _status = status;
        _repo = repo;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"来源详情");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    BOOL bindingChanged = _status.isGitHub && _repo &&
        ![_repo.bundleIdentifier ?: @"" isEqualToString:_status.boundBundleIdentifier ?: @""];
    [self refreshRepo];
    [self.tableView reloadData];
    if (bindingChanged) {
        [self manualRefresh];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (BOOL)statusMatches:(LCSourceStatus *)status {
    if (_status.isGitHub) {
        return [status.gitHubFullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame;
    }
    return [status.url.absoluteString isEqualToString:_status.url.absoluteString];
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    [_refresh endRefreshing];
    NSArray<LCSourceStatus *> *items = _status.isGitHub ? snapshot.gitHubStatuses : snapshot.jsonStatuses;
    for (LCSourceStatus *status in items) {
        if ([self statusMatches:status]) {
            _status = status;
            break;
        }
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForStatus(_status, _displayMap);
    self.title = identity.wideDisplayName.length
        ? identity.wideDisplayName : LCLocalized(@"来源详情");
    [self refreshRepo];
    [self.tableView reloadData];
}
- (void)refreshRepo {
    if (_status.isGitHub) {
        for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
            if ([repo.fullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame) {
                _repo = repo;
                return;
            }
        }
    } else {
        _repo = nil;
    }
}
- (NSArray<LCInstalledApp *> *)installedApps {
    NSArray *apps = _snapshot.installedApps;
    return apps ?: [[LCUpdaterService sharedService] scanInstalledApps];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
// Per-source retry: reloads only this source and merges it into the snapshot,
// instead of re-fetching every source (the old behaviour of this page).
- (void)retrySingleSource {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:_status completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 2;
    }
    if (section == 1) {
        return _status.isGitHub ? 3 : 2; // Bind (GitHub only) + Retry + Delete
    }
    return _status.apps.count > 0 ? (NSInteger)_status.apps.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"来源信息");
    }
    if (section == 1) {
        return LCLocalized(@"管理");
    }
    return LCLocalizedFormat(@"应用 · %lu", (unsigned long)_status.apps.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return _status.errorMessage.length ? _status.errorMessage : nil;
    }
    if (section == 1 && _status.isGitHub) {
        return LCLocalized(@"绑定后，这个仓库会按应用的包名参与更新检查。");
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"info"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.textLabel.font = LCScaledFont(15, UIFontWeightMedium);
        cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.detailTextLabel.numberOfLines = 2;
        if (indexPath.row == 0) {
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForStatus(_status, _displayMap);
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"仓库") : LCLocalized(@"地址");
            cell.detailTextLabel.text = identity.spokenOrigin;
        } else {
            cell.textLabel.text = LCLocalized(@"状态");
            NSString *state = LCLocalized(@"正常");
            if (_status.usedCache) {
                state = LCLocalized(@"已使用缓存");
            } else if (_status.errorMessage.length) {
                state = LCLocalized(@"加载失败");
            }
            cell.detailTextLabel.text = LCLocalizedFormat(@"%@ · %lu 个应用", state, (unsigned long)_status.apps.count);
        }
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"manage"];
            cell.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
            cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
        }
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        BOOL isBindRow = _status.isGitHub && indexPath.row == 0;
        BOOL isRetryRow = _status.isGitHub ? (indexPath.row == 1) : (indexPath.row == 0);
        if (isBindRow) {
            cell.textLabel.text = LCLocalized(@"绑定已安装应用");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"未绑定");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (isRetryRow) {
            cell.textLabel.text = LCLocalized(@"重试此源");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = LCLocalized(@"只重新拉取这个源，不刷新其它源");
        } else {
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"删除仓库") : LCLocalized(@"删除此源");
            cell.textLabel.textColor = [UIColor systemRedColor];
        }
        return cell;
    }
    if (_status.apps.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_status.errorMessage.length) {
            [empty configureSymbol:@"exclamationmark.triangle" title:LCLocalized(@"此源加载失败") detail:_status.errorMessage actionTitle:LCLocalized(@"重试此源")];
            __weak typeof(self) weakSelf = self;
            empty.actionHandler = ^{
                [weakSelf retrySingleSource];
            };
        } else {
            [empty configureSymbol:@"tray" title:LCLocalized(@"此源没有应用") detail:LCLocalized(@"来源中没有可安装的 IPA。") actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCSourceApp *app = _status.apps[indexPath.row];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    LCUpdaterConfigureSourceAppCell(cell, app, _snapshot, _displayMap ?: @{}, self, NO, nil);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        BOOL isRetryRow = _status.isGitHub ? (indexPath.row == 1) : (indexPath.row == 0);
        if (isRetryRow) {
            LCUpdaterLightHaptic();
            [self retrySingleSource];
            return;
        }
        if (_status.isGitHub && indexPath.row == 0) {
            if (_repo) {
                LCUpdaterBindViewController *page = [[LCUpdaterBindViewController alloc] initWithRepo:_repo installed:[self installedApps]];
                [self.navigationController pushViewController:page animated:YES];
            } else {
                UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"仓库源不存在")
                                                                               message:LCLocalized(@"这个 GitHub 仓库已不在源列表中，请返回后刷新。")
                                                                        preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                [self presentViewController:alert animated:YES completion:nil];
            }
            return;
        }
        __weak typeof(self) weakSelf = self;
        LCSourceStatus *status = _status;
        LCUpdaterConfirmSourceDeletion(self, status, _repo, ^{
            for (UIViewController *controller in weakSelf.navigationController.viewControllers) {
                if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
                    [(LCUpdaterSourcesViewController *)controller removeSourceFromDisplay:status];
                    break;
                }
            }
            LCUpdaterRefreshAfterSourceChange();
            [weakSelf.navigationController popViewControllerAnimated:YES];
        });
        return;
    }
    if (indexPath.section == 2 && _status.apps.count > 0) {
        LCSourceApp *app = _status.apps[indexPath.row];
        LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
        LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
        LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                            installed:installed
                                                                                             versions:app.versions
                                                                                                match:match
                                                                                     bundleIdentifier:app.bundleIdentifier
                                                                                              iconURL:app.iconURL];
        page.appDescription = app.appDescription;
        page.appSubtitle = app.subtitle;
        page.selectedSourceApp = app;
        page.sourceDisplayMap = _displayMap;
        [self.navigationController pushViewController:page animated:YES];
    }
}
@end

#pragma mark - Overlay + pill

@interface LCUpdaterUI ()
@property (nonatomic, strong) UIView *pill;
@property (nonatomic, strong) UILabel *badge;
@property (nonatomic, strong) NSTimer *visibilityTimer;
@property (nonatomic, assign) BOOL overlayVisible;
@property (nonatomic, assign) NSUInteger badgeCount;
@property (nonatomic, weak, nullable) UITabBarItem *tweaksTabItem;
@property (nonatomic, assign) BOOL badgeRefreshPending;
@property (nonatomic, weak, nullable) UIView *overlayHostView;
@property (nonatomic, assign) CGSize overlayHostBoundsSize;
@end

@implementation LCUpdaterUI

+ (instancetype)sharedUI {
    static LCUpdaterUI *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterUI alloc] init];
        // 1.5.1: refresh the floating-button badge when a plugin update
        // check finishes (the singleton never deallocates, so no
        // removal is needed).
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(selfUpdateDidChange)
                                                     name:LCUpdaterSelfUpdateDidChangeNotification
                                                   object:nil];
        // 1.5.21 (Issue #26): recount the badge when tweak update
        // results change (background check, manual check, install).
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(selfUpdateDidChange)
                                                     name:LCUpdaterTweakUpdatesDidChangeNotification
                                                   object:nil];
        // After an install handoff the user returns from
        // LiveContainer's install flow: force a badge refresh then,
        // bypassing the 120s/60min background throttles.
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(applicationDidBecomeActive)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];
    });
    return instance;
}

- (void)selfUpdateDidChange {
    [self updateBadgeLabel];
}

- (void)noteInstallHandoff {
    _badgeRefreshPending = YES;
}

- (void)applicationDidBecomeActive {
    if (_badgeRefreshPending) {
        _badgeRefreshPending = NO;
        [self refreshBadgeAfterInstall];
    }
}

- (void)refreshBadgeAfterInstall {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshBadgeAfterInstall];
        });
        return;
    }
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
    [[LCUpdaterTweakManager sharedManager] checkAllTweakUpdatesInBackgroundForced];
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:nil];
    [self updateBadgeLabel];
}

- (void)installOverlay {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installOverlay];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    // 1.5.4 (LCGridLayout): the pill is mounted inside the host UI, so it
    // leaves the screen with the host when a guest app opens. 1.5.5 mounts
    // it on the host tab bar controller's view, above page-level overlays
    // such as LCGridLayout. 1.5.18 lets it appear on the Apps page, Sources
    // page, or both; the visibility tick below reuses this single pill and
    // hides it on other pages or while a modal is presented.
    [self startVisibilityTimer];
    LCUpdaterAttachFallbackGestures();
}

- (void)buildPillInView:(UIView *)view {
    LCUpdaterFloatingButton *pill = [LCUpdaterFloatingButton buttonWithType:UIButtonTypeSystem];
    pill.frame = CGRectMake(0, 0, kFloatingButtonSize, kFloatingButtonSize);
    pill.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.94];
    pill.layer.cornerRadius = kFloatingButtonSize / 2.0;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    pill.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
    pill.layer.shadowColor = [UIColor blackColor].CGColor;
    pill.layer.shadowOpacity = 0.18;
    pill.layer.shadowRadius = 7;
    pill.layer.shadowOffset = CGSizeMake(0, 3);
    pill.userInteractionEnabled = YES;
    pill.accessibilityTraits = UIAccessibilityTraitButton;

    UIImageSymbolConfiguration *symbolConfig = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.down.circle.fill" withConfiguration:symbolConfig]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:icon];

    UILabel *badge = [[UILabel alloc] init];
    badge.font = [UIFont monospacedDigitSystemFontOfSize:9 weight:UIFontWeightBold];
    badge.textColor = UIColor.whiteColor;
    badge.backgroundColor = [UIColor systemRedColor];
    badge.textAlignment = NSTextAlignmentCenter;
    badge.layer.cornerRadius = 9;
    badge.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    badge.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.72].CGColor;
    badge.clipsToBounds = YES;
    badge.hidden = YES;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:badge];

    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:pill.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:19],
        [icon.heightAnchor constraintEqualToConstant:19],
        [badge.topAnchor constraintEqualToAnchor:pill.topAnchor constant:-3],
        [badge.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:3],
        [badge.widthAnchor constraintGreaterThanOrEqualToConstant:18],
        [badge.heightAnchor constraintEqualToConstant:18],
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(presentManager)];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    // 1.3.0: no long-press-to-hide on the pill itself — the pill cannot be
    // hidden, so there is nothing to hide it into. Drag (snap) and tap stay.
    [pill addGestureRecognizer:tap];
    [pill addGestureRecognizer:pan];
    [view addSubview:pill];
    _pill = pill;
    _badge = badge;
    [self updateBadgeLabel];
    [self layoutPillInBounds:view.bounds animated:NO];
}

- (void)layoutPillInBounds:(CGRect)bounds animated:(BOOL)animated {
    if (!_pill) {
        return;
    }
    UIEdgeInsets insets = UIEdgeInsetsZero;
    if (@available(iOS 11.0, *)) {
        insets = _pill.superview ? _pill.superview.safeAreaInsets : UIEdgeInsetsZero;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL snapRight = YES;
    if ([defaults objectForKey:kPillSideKey]) {
        snapRight = [defaults boolForKey:kPillSideKey];
    }
    CGFloat width = kFloatingButtonSize;
    CGFloat height = kFloatingButtonSize;
    CGFloat minY = insets.top + kFloatingButtonMargin;
    CGFloat bottomClearance = snapRight ? kFloatingButtonBottomClearance : kFloatingButtonMargin;
    CGFloat maxY = CGRectGetHeight(bounds) - insets.bottom - height - bottomClearance;
    if (maxY < minY) {
        maxY = minY;
    }
    CGFloat y = [defaults objectForKey:kPillYKey] ? [defaults floatForKey:kPillYKey] : (minY + (maxY - minY) * 0.28);
    y = MIN(MAX(y, minY), maxY);
    CGFloat x = snapRight ? (CGRectGetWidth(bounds) - insets.right - width - kFloatingButtonMargin) : (insets.left + kFloatingButtonMargin);
    CGRect frame = CGRectMake(x, y, width, height);
    void (^apply)(void) = ^{
        self.pill.frame = frame;
    };
    if (animated) {
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.4 options:UIViewAnimationOptionCurveEaseInOut animations:apply completion:nil];
    } else {
        apply();
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *view = _pill.superview;
    if (!view || !_pill) {
        return;
    }
    CGPoint translation = [pan translationInView:view];
    if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint center = _pill.center;
        center.x += translation.x;
        center.y += translation.y;
        _pill.center = center;
        [pan setTranslation:CGPointZero inView:view];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGRect bounds = view.bounds;
        BOOL snapRight = _pill.center.x > CGRectGetMidX(bounds);
        [[NSUserDefaults standardUserDefaults] setBool:snapRight forKey:kPillSideKey];
        [[NSUserDefaults standardUserDefaults] setFloat:(float)_pill.frame.origin.y forKey:kPillYKey];
        [[NSUserDefaults standardUserDefaults] synchronize];
        LCUpdaterLightHaptic();
        [self layoutPillInBounds:bounds animated:YES];
    }
}

- (void)removeOverlay {
    [self stopVisibilityTimer];
    [_pill removeFromSuperview];
    _pill = nil;
    _badge = nil;
    _overlayVisible = NO;
    _overlayHostView = nil;
    _overlayHostBoundsSize = CGSizeZero;
}

- (void)startVisibilityTimer {
    [self stopVisibilityTimer];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(__unused NSTimer *timer) {
        [weakSelf updateOverlayVisibility];
    }];
    timer.tolerance = 0.04;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    _visibilityTimer = timer;
    [self updateOverlayVisibility];
}

- (void)stopVisibilityTimer {
    [_visibilityTimer invalidate];
    _visibilityTimer = nil;
}

- (void)updateOverlayVisibility {
    // Keep one pill mounted on the host tab bar controller's view, one level
    // above page overlays such as LCGridLayout. Switching between Apps and
    // Sources does not recreate it: it only changes visibility and layout.
    UIViewController *hosting = nil;
    UITabBarController *tabs = nil;
    LCUpdaterHostPageKind page = LCUpdaterCurrentHostPage(&hosting, &tabs);
    if (page == LCUpdaterHostPageKindOther || !hosting) {
        if (_pill) {
            _pill.hidden = YES;
        }
        _overlayVisible = NO;
        _overlayHostView = nil;
        return;
    }

    UIView *attachView = tabs.view ?: hosting.tabBarController.view ?: hosting.view;
    if (!attachView) {
        if (_pill) {
            _pill.hidden = YES;
        }
        _overlayVisible = NO;
        _overlayHostView = nil;
        return;
    }

    BOOL sourcesAvailable = page == LCUpdaterHostPageKindSources ||
        LCUpdaterHostHasSourcesTab(tabs);
    BOOL allowed = LCUpdaterFloatingPageAllows(page, sourcesAvailable);
    BOOL attachChanged = NO;
    if (!_pill) {
        if (allowed) {
            [self buildPillInView:attachView];
            attachChanged = YES;
        }
    } else if (_pill.superview != attachView) {
        [attachView addSubview:_pill];
        attachChanged = YES;
    }
    if (!_pill) {
        _overlayVisible = NO;
        _overlayHostView = nil;
        return;
    }

    if (allowed && _pill.superview == attachView && attachView.subviews.lastObject != _pill) {
        [attachView bringSubviewToFront:_pill];
    }
    BOOL visible = allowed && _pill.superview == attachView;
    BOOL visibilityChanged = visible != _overlayVisible;
    if (visibilityChanged) {
        // A tab bar that appeared later gets its long-press recognizer.
        // Attach itself is throttled, and the recognizer is idempotent.
        LCUpdaterAttachFallbackGestures();
    }
    if (visible) {
        CGSize boundsSize = attachView.bounds.size;
        BOOL hostChanged = _overlayHostView != attachView;
        BOOL boundsChanged = !CGSizeEqualToSize(_overlayHostBoundsSize, boundsSize);
        if (visibilityChanged || attachChanged || hostChanged || boundsChanged) {
            [self layoutPillInBounds:attachView.bounds animated:NO];
            _overlayHostView = attachView;
            _overlayHostBoundsSize = boundsSize;
        }
    } else {
        _overlayHostView = nil;
    }
    _pill.hidden = !visible;
    _overlayVisible = visible;
}

- (void)reloadOverlayPreference {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reloadOverlayPreference];
        });
        return;
    }
    if (!_visibilityTimer) {
        [self installOverlay];
        return;
    }
    [self updateOverlayVisibility];
}

- (void)updateBadgeWithSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeWithSnapshot:snapshot];
        });
        return;
    }
    _badgeCount = snapshot.updateCount;
    [self updateBadgeLabel];
    // Badge text changed; position did not — visibility/layout is owned by
    // updateOverlayVisibility, which only lays out when visibility flips.
    [self updateOverlayVisibility];
}

- (void)updateBadgeLabel {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeLabel];
        });
        return;
    }
    NSUInteger tweakCount = [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount;
    // 1.5.21: keep an already-presented Tweaks tab badge in sync too.
    if (_tweaksTabItem) {
        _tweaksTabItem.badgeValue = tweakCount > 0
            ? [NSString stringWithFormat:@"%lu", (unsigned long)tweakCount] : nil;
    }
    if (!_badge) {
        return;
    }
    // 1.5.21 (Issue #26): the badge counts guest-app updates, managed
    // tweak updates, and a plugin self-update (+1). The old 10pt corner
    // dot for the plugin itself was too easy to miss, so it is gone;
    // the accessibility label below says which kinds are pending.
    BOOL pluginUpdate = [LCUpdaterSelfUpdate sharedUpdater].latestInfo.isNewer;
    NSUInteger total = _badgeCount + tweakCount + (pluginUpdate ? 1 : 0);
    if (total == 0) {
        _badge.hidden = YES;
        _badge.text = nil;
    } else {
        _badge.hidden = NO;
        _badge.text = total > 99 ? @"99+" : [NSString stringWithFormat:@"%lu", (unsigned long)total];
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (_badgeCount > 0) {
        [parts addObject:LCLocalizedFormat(@"有 %lu 个应用更新", (unsigned long)_badgeCount)];
    }
    if (tweakCount > 0) {
        [parts addObject:LCLocalizedFormat(@"有 %lu 个插件更新", (unsigned long)tweakCount)];
    }
    if (pluginUpdate) {
        [parts addObject:LCLocalized(@"插件有新版本")];
    }
    _pill.accessibilityLabel = parts.count
        ? [parts componentsJoinedByString:LCLocalized(@"，")]
        : LCLocalized(@"更新");
    _pill.accessibilityHint = LCLocalized(@"轻触打开更新界面，拖动调整位置");
}

- (void)presentManager {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self presentManager];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    UIViewController *host = LCUpdaterHostTopViewController();
    if (!host) {
        return;
    }
    if ([host.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [host.tabBarController.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return;
    }
    // 1.5.4: the pill is a subview of the host page now, not its own
    // window — hide the button itself while the manager is up. The
    // tick re-shows it when the manager is dismissed.
    _pill.hidden = YES;
    _overlayVisible = NO;
    UITabBarController *tabs = [self makeTabBar];
    // 1.5.2: the sheet's grabber sits on the same row as the navigation
    // bar's buttons and overlaps the nav-bar buttons (reported on
    // device 2026-12-01): the nav bar is laid out flush with the sheet's
    // top edge, with no room reserved for the grabber. Push the whole
    // tab bar controller's content down so the nav bar clears the
    // grabber; the grabber itself stays visible. 16pt clears the ~5pt
    // grabber plus its top margin with a small gap. Applied to the tab
    // bar controller so all five tabs move together.
    tabs.additionalSafeAreaInsets = UIEdgeInsetsMake(16.0, 0, 0, 0);
    tabs.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        if (tabs.sheetPresentationController) {
            tabs.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
            tabs.sheetPresentationController.prefersGrabberVisible = YES;
        }
    }
    [host presentViewController:tabs animated:YES completion:nil];
    if (![LCUpdaterService sharedService].latestSnapshot) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        }];
    }
    // 1.5.1: auto-check for a plugin update on first presentation per
    // launch (not on every tap / tab switch). checkForUpdateForced:NO
    // already throttles to one network check per 30 minutes and posts
    // LCUpdaterSelfUpdateDidChangeNotification, which drives the
    // floating-button badge; no alert is shown here.
    static BOOL autoCheckedPluginUpdate = NO;
    if (!autoCheckedPluginUpdate) {
        autoCheckedPluginUpdate = YES;
        [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
    }
}

- (UITabBarController *)makeTabBar {
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    LCUpdaterUpdatesViewController *updates = [[LCUpdaterUpdatesViewController alloc] init];
    LCUpdaterInstalledViewController *installed = [[LCUpdaterInstalledViewController alloc] init];
    LCUpdaterBrowseViewController *browse = [[LCUpdaterBrowseViewController alloc] init];
    LCUpdaterTweaksViewController *tweaks = [[LCUpdaterTweaksViewController alloc] initWithFolder:nil];
    LCUpdaterTokenViewController *settings = [[LCUpdaterTokenViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UIImage *img0 = [UIImage systemImageNamed:@"arrow.down.circle"];
    UIImage *img1 = [UIImage systemImageNamed:@"apps.iphone"];
    UIImage *img2 = [UIImage systemImageNamed:@"tray.full"];
    UIImage *img3 = [UIImage systemImageNamed:@"puzzlepiece"];
    UIImage *img4 = [UIImage systemImageNamed:@"gearshape"];
    updates.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"更新") image:img0 tag:0];
    installed.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"已安装") image:img1 tag:1];
    browse.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"软件源") image:img2 tag:2];
    tweaks.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"插件") image:img3 tag:3];
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"设置") image:img4 tag:4];
    UINavigationController *n1 = [[UINavigationController alloc] initWithRootViewController:updates];
    UINavigationController *n2 = [[UINavigationController alloc] initWithRootViewController:installed];
    UINavigationController *n3 = [[UINavigationController alloc] initWithRootViewController:browse];
    UINavigationController *n4 = [[UINavigationController alloc] initWithRootViewController:tweaks];
    UINavigationController *n5 = [[UINavigationController alloc] initWithRootViewController:settings];
    n1.navigationBar.prefersLargeTitles = YES;
    n2.navigationBar.prefersLargeTitles = YES;
    n3.navigationBar.prefersLargeTitles = YES;
    n4.navigationBar.prefersLargeTitles = YES;
    n5.navigationBar.prefersLargeTitles = YES;
    tabs.viewControllers = @[n1, n2, n3, n4, n5];
    // 1.5.1: the shared UI singleton owns the tab bar for as long as it
    // exists, so it is the delegate (see didSelectViewController: below).
    tabs.delegate = self;
    if (_badgeCount > 0) {
        updates.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount];
    }
    _tweaksTabItem = tweaks.tabBarItem;
    NSUInteger tweakBadge = [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount;
    if (tweakBadge > 0) {
        tweaks.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)tweakBadge];
    }
    return tabs;
}

/// 1.5.1: every tab is an entry point. Selecting a tab — switching from
/// another tab or re-tapping the current one — returns it to its root
/// page (Updates / Installed / Sources / Tweaks / Settings main page).
/// Animated NO: this is a tab switch, not a navigation. The pop runs
/// synchronously at selection time, so programmatic flows that select a
/// tab and then push (LCUpdaterOpenSourceManagement / Detail) are
/// unaffected: their pushes happen after the selection.
- (void)tabBarController:(UITabBarController *)tabBarController
 didSelectViewController:(UIViewController *)viewController {
    if ([viewController isKindOfClass:[UINavigationController class]]) {
        [(UINavigationController *)viewController popToRootViewControllerAnimated:NO];
    }
}

@end

#pragma mark - Tweaks

@interface LCUpdaterTweakCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) void (^switchHandler)(BOOL enabled);
@end

@implementation LCUpdaterTweakCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleDefault;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 2;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _actionButton.accessibilityHint = LCLocalized(@"点按后会先确认，再更新这个插件");
        _enableSwitch = [[UISwitch alloc] init];
        [_enableSwitch addTarget:self action:@selector(handleSwitch) forControlEvents:UIControlEventValueChanged];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 5.0;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[_actionButton, _enableSwitch]];
        right.axis = UILayoutConstraintAxisHorizontal;
        right.spacing = 10.0;
        right.alignment = UIStackViewAlignmentCenter;
        right.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:text];
        [self.contentView addSubview:right];
        [NSLayoutConstraint activateConstraints:@[
            [text.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY],
            [text.trailingAnchor constraintEqualToAnchor:right.leadingAnchor constant:-kTextButtonGap],
            [right.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [right.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleSwitch {
    if (self.switchHandler) {
        self.switchHandler(self.enableSwitch.isOn);
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.switchHandler = nil;
    self.actionButton.hidden = NO;
    self.enableSwitch.hidden = NO;
}
@end

@implementation LCUpdaterTweaksViewController {
    NSString *_folder; // nil = Tweaks root
    NSArray<LCUpdaterTweakItem *> *_tweaks;
    NSArray<LCUpdaterTweakItem *> *_folders;
    NSDictionary<NSString *, NSNumber *> *_folderCounts;
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *_updateResults;
    BOOL _checkingAll;
    BOOL _didShowRestartPrompt; // 1.5.15/1.5.16: one restart prompt per page session, even for multi-file picks
    BOOL _didShowNextLaunchNote; // 1.5.16: folder-tweak note, tracked separately from the restart prompt
    UIBarButtonItem *_checkAllItem;
    UIRefreshControl *_refresh;
}
- (instancetype)initWithFolder:(NSString *)relativeFolderPath {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _folder = [relativeFolderPath copy];
        // All Tweaks controllers (root + folder drill-downs) share one
        // results cache, so a bulk check from the root is visible inside
        // a folder and vice versa.
        _updateResults = [LCUpdaterTweakManager sharedManager].sharedUpdateResults;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _folder.length ? [_folder lastPathComponent] : LCLocalized(@"插件");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    if (!_folder.length) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    }
    // 1.5.1: text button -> arrow.clockwise icon (same action, same
    // enabled/disabled toggling); accessibility label keeps the name.
    _checkAllItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(checkAllTapped)];
    _checkAllItem.accessibilityLabel = LCLocalized(@"检查更新");
    __weak typeof(self) weakSelf = self;
    // 1.5.1: "新建文件夹" is root-only — LC has top-level per-app
    // folders only, and nested folders are not a thing there either.
    UIAction *createFolderAction = nil;
    if (!_folder.length) {
        createFolderAction = [UIAction actionWithTitle:LCLocalized(@"新建文件夹")
                                                 image:[UIImage systemImageNamed:@"folder"]
                                            identifier:nil
                                               handler:^(__kindof UIAction *action) { [weakSelf createFolderTapped]; }];
    }
    NSMutableArray<UIMenuElement *> *menuChildren = [NSMutableArray arrayWithArray:@[
        [UIAction actionWithTitle:LCLocalized(@"从文件导入")
                            image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromFileTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"从链接导入")
                            image:[UIImage systemImageNamed:@"link"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromURLTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"从 GitHub 仓库导入")
                            image:[UIImage systemImageNamed:@"arrow.down.app"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromGitHubTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"为当前文件夹签名")
                            image:[UIImage systemImageNamed:@"signature"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf signAllTapped]; }]
    ]];
    if (createFolderAction) {
        [menuChildren insertObject:createFolderAction atIndex:0];
    }
    UIMenu *menu = [UIMenu menuWithTitle:@"" children:menuChildren];
    UIBarButtonItem *menuItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] menu:menu];
    self.navigationItem.rightBarButtonItems = @[_checkAllItem, menuItem];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    // Long-press a folder row for its management page (tap still drills down).
    UILongPressGestureRecognizer *folderLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleFolderLongPress:)];
    [self.tableView addGestureRecognizer:folderLongPress];
    [self.tableView registerClass:[LCUpdaterTweakCell class] forCellReuseIdentifier:@"tweak"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    [self reload];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // The results cache is shared with the other Tweaks controllers; a
    // bulk check that finished elsewhere shows up on appear.
    [self reload];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)reload {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    if (_folder.length) {
        _tweaks = [manager scanFolderItems:_folder];
        _folders = @[];
        _folderCounts = @{};
    } else {
        NSArray<LCUpdaterTweakItem *> *all = [manager scanRootItems];
        NSMutableArray<LCUpdaterTweakItem *> *tweaks = [NSMutableArray array];
        NSMutableArray<LCUpdaterTweakItem *> *folders = [NSMutableArray array];
        for (LCUpdaterTweakItem *item in all) {
            if (item.isFolder) {
                [folders addObject:item];
            } else {
                [tweaks addObject:item];
            }
        }
        _tweaks = tweaks;
        _folders = folders;
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
        for (LCUpdaterTweakItem *folder in folders) {
            counts[folder.relativePath] = @([[manager scanFolderItems:folder.relativePath] count]);
        }
        _folderCounts = counts;
    }
    [_refresh endRefreshing];
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (_folder.length) {
        return 1;
    }
    return _folders.count > 0 ? 2 : 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return (NSInteger)_folders.count;
    }
    if (_tweaks.count == 0) {
        return 1; // Empty state.
    }
    return (NSInteger)_tweaks.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return LCLocalized(@"按 App 分组");
    }
    if (_folder.length || _tweaks.count > 0) {
        return _folder.length ? nil : LCLocalized(@"全局 Tweaks");
    }
    return nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return LCLocalized(@"每个文件夹对应一个 App 的插件组，在 App 设置里选择使用哪个文件夹。点击进入文件夹，长按打开管理页。");
    }
    if (_folder.length) {
        return LCLocalized(@"这个文件夹里的插件只会在使用它的 App 启动时加载。");
    }
    return LCLocalized(@"全局插件会加载到所有 App。停用只是改名（加 .disabled 后缀），不会删除文件。");
}
- (NSString *)detailTextForItem:(LCUpdaterTweakItem *)item source:(LCUpdaterTweakSource *)source {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (!item.isEnabled) {
        [parts addObject:LCLocalized(@"已停用")];
    }
    if (item.isFramework) {
        [parts addObject:LCLocalized(@"Framework")];
    }
    if (item.size) {
        [parts addObject:LCFormatSize(item.size)];
    }
    if (item.modificationDate) {
        [parts addObject:LCFormatDate(item.modificationDate)];
    }
    if (item.isTweakLoader) {
        [parts addObject:LCLocalized(@"LiveContainer 自带")];
    } else if (!item.isFramework) {
        NSString *version = source.installedVersion.length ? source.installedVersion : LCLocalized(@"未知版本");
        [parts addObject:LCLocalizedFormat(@"版本：%@", version)];
    }
    LCUpdaterTweakUpdateInfo *info = _updateResults[item.relativePath];
    if (info && info.available) {
        if (info.version.length) {
            [parts addObject:LCLocalizedFormat(@"可更新到 %@", info.version)];
        } else {
            [parts addObject:LCLocalized(@"有更新")];
        }
    } else if (!item.isFramework && !item.isTweakLoader && !source) {
        [parts addObject:LCLocalized(@"未设置更新源")];
    }
    return [parts componentsJoinedByString:@" · "];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!_folder.length && indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"folder"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"folder"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        LCUpdaterTweakItem *folder = _folders[indexPath.row];
        cell.textLabel.text = folder.displayName;
        cell.detailTextLabel.text = LCLocalizedFormat(@"%lu 个插件", (unsigned long)[_folderCounts[folder.relativePath] unsignedIntegerValue]);
        cell.imageView.image = [UIImage systemImageNamed:@"folder.fill"];
        cell.imageView.tintColor = [UIColor systemBlueColor];
        return cell;
    }
    if (_tweaks.count == 0) {
        LCUpdaterEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        cell.iconView.image = [UIImage systemImageNamed:@"puzzlepiece"];
        cell.titleLabel.text = LCLocalized(@"还没有插件");
        cell.detailLabel.text = LCLocalized(@"点右上角 + 号，从文件或链接导入 .dylib、.deb 或 .framework。");
        cell.actionButton.hidden = YES;
        return cell;
    }
    LCUpdaterTweakCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak" forIndexPath:indexPath];
    LCUpdaterTweakItem *item = _tweaks[indexPath.row];
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    cell.titleLabel.text = item.displayName;
    cell.detailLabel.text = [self detailTextForItem:item source:source];
    cell.enableSwitch.hidden = item.isTweakLoader;
    cell.enableSwitch.on = item.isEnabled;
    LCUpdaterTweakUpdateInfo *info = _updateResults[item.relativePath];
    cell.actionButton.hidden = !(info && info.available);
    __weak typeof(self) weakSelf = self;
    cell.actionHandler = ^{
        [weakSelf confirmUpdateForItem:item info:info];
    };
    cell.switchHandler = ^(BOOL enabled) {
        [weakSelf toggleItem:item enabled:enabled];
    };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!_folder.length && indexPath.section == 1) {
        LCUpdaterTweakItem *folder = _folders[indexPath.row];
        LCUpdaterTweaksViewController *page = [[LCUpdaterTweaksViewController alloc] initWithFolder:folder.relativePath];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (_tweaks.count == 0) {
        return;
    }
    LCUpdaterTweakItem *item = _tweaks[indexPath.row];
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:item onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)handleFolderLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || _folder.length) {
        return;
    }
    NSIndexPath *indexPath = [self.tableView indexPathForRowAtPoint:[gesture locationInView:self.tableView]];
    if (!indexPath || indexPath.section != 1 || indexPath.row >= _folders.count) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:_folders[indexPath.row] onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)showErrorMessage:(NSString *)message completion:(nullable void (^)(void))completion {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"操作失败")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        if (!completion) {
            return;
        }
        // The handler runs while the alert is still on screen; present the
        // follow-up on the next runloop turn so UIKit has finished
        // dismissing it.
        dispatch_async(dispatch_get_main_queue(), ^{
            completion();
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)showErrorMessage:(NSString *)message {
    [self showErrorMessage:message completion:nil];
}
- (void)showError:(NSError *)error completion:(nullable void (^)(void))completion {
    [self showErrorMessage:error.localizedDescription ?: LCLocalized(@"未知错误") completion:completion];
}
- (void)showError:(NSError *)error {
    [self showError:error completion:nil];
}
- (void)toggleItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled {
    NSError *error = nil;
    if (![[LCUpdaterTweakManager sharedManager] setItem:item enabled:enabled error:&error]) {
        [self showError:error];
        [self reload];
        return;
    }
    LCUpdaterNotifyHaptic(YES);
    [self reload];
    // 1.5.15: enabling/disabling only takes effect after a restart
    // (global) or the app's next launch (folder) — same prompt as imports,
    // and the same once-per-session flag, so toggling several tweaks in a
    // row does not nag.
    NSString *title = enabled ? LCLocalized(@"已启用") : LCLocalized(@"已停用");
    NSString *line = enabled
        ? LCLocalizedFormat(@"已启用 %@。", item.displayName)
        : LCLocalizedFormat(@"已停用 %@。", item.displayName);
    [self showRestartPromptForItems:@[item] title:title line:line];
}
/// 1.5.1: create a top-level folder (root only). The manager validates the
/// name and reports the error.
- (void)createFolderTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"新建文件夹")
                                                                   message:LCLocalized(@"文件夹名称不能包含 /，也不能以 . 开头。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"文件夹名称");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"创建") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *name = alert.textFields.firstObject.text;
        NSError *error = nil;
        LCUpdaterTweakItem *created = [[LCUpdaterTweakManager sharedManager] createFolderWithName:name error:&error];
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!created) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller reload];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
/// Drops a cached check result, deleting the temp dir of a .deb
/// extraction it owns. Safe to call when the dir was already removed
/// (e.g. by a completed install). Callers must use this instead of
/// removing the entry directly, or extraction dirs leak. Delegates to
/// the manager so pinned results (#7) and folder prefixes (#6) are
/// handled in one place.
- (void)discardUpdateResultForRelativePath:(NSString *)relativePath {
    [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:relativePath];
}
- (void)discardUpdateResultForItem:(LCUpdaterTweakItem *)item {
    [self discardUpdateResultForRelativePath:item.relativePath];
}
/// Reloads this controller and, if the user has drilled into a folder
/// since a check started, the folder controller that is actually visible
/// (#9). The shared cache already has the new results; both controllers
/// read from it.
- (void)reloadVisibleTweaksController {
    [self reload];
    UIViewController *visible = self.navigationController.topViewController;
    if ([visible isKindOfClass:[LCUpdaterTweaksViewController class]] && visible != self) {
        [(LCUpdaterTweaksViewController *)visible reload];
    } else if ([visible isKindOfClass:[LCUpdaterTweakManageViewController class]]) {
        [(LCUpdaterTweakManageViewController *)visible refreshFromDisk];
    }
}
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        // #8: store the result even if this controller is gone (the user
        // may have popped back from the folder mid-check); the controller
        // is only needed for the UI updates below.
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (error || !info) {
            [controller showError:error];
            [controller reloadVisibleTweaksController];
            return;
        }
        LCUpdaterNotifyHaptic(info.available);
        [controller reloadVisibleTweaksController];
    }];
}
- (void)checkAllTapped {
    if (_checkingAll) {
        return;
    }
    _checkingAll = YES;
    _checkAllItem.enabled = NO;
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    [all addObjectsFromArray:_tweaks];
    if (!_folder.length) {
        for (LCUpdaterTweakItem *folder in _folders) {
            [all addObjectsFromArray:[[LCUpdaterTweakManager sharedManager] scanFolderItems:folder.relativePath]];
        }
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkAllUpdatesForItems:all completion:^(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results) {
        // #8: store results even if this controller is gone; #9: the
        // visible folder controller (if any) needs the reload, not just
        // the controller that started the check.
        for (NSString *key in results) {
            LCUpdaterTweakUpdateInfo *info = results[key];
            if (info) {
                [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:key];
            }
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_checkingAll = NO;
        controller->_checkAllItem.enabled = YES;
        NSUInteger available = 0;
        for (LCUpdaterTweakUpdateInfo *info in results.allValues) {
            if (info.available) {
                available++;
            }
        }
        LCUpdaterNotifyHaptic(available > 0);
        [controller reloadVisibleTweaksController];
    }];
}
- (void)confirmUpdateForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    // Refuse a cached result from a source that has since changed: the
    // bytes it carries belong to the old source.
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [self discardUpdateResultForItem:item];
        [self showErrorMessage:LCLocalized(@"这个插件的更新源已更改，请重新检查更新。")];
        [self checkUpdateForItem:item];
        return;
    }
    // #7: pin the result while downloading/confirming. A bulk recheck
    // finishing in the meantime may replace the cache entry, but it must
    // not delete this result's .deb extraction dir before the user decides.
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    void (^presentSheet)(void) = ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            return;
        }
        NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"未知版本");
        NSString *newLabel = info.version.length ? info.version : LCLocalized(@"新版本");
        if (info.sha256.length && !info.version.length) {
            newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
        }
        LCUpdaterConfirmInstallViewController *sheet =
            [[LCUpdaterConfirmInstallViewController alloc] init];
        sheet.appName = item.displayName;
        sheet.subtitle = LCUpdaterTweakSourceDescription(source);
        sheet.fromVersion = oldLabel;
        sheet.toVersion = newLabel;
        sheet.metaLine = info.size
            ? LCLocalizedFormat(@"大小：%@", LCFormatSize(info.size)) : nil;
        sheet.notesText = LCUpdaterConfirmNotesText(info.notes);
        sheet.footnote = info.unknownInstalled
            ? LCLocalized(@"当前版本未知，将直接安装最新版。") : nil;
        sheet.confirmTitle = LCLocalized(@"更新");
        sheet.iconImage = LCUpdaterTweakSymbol(item);
        sheet.placeholderSymbol = @"puzzlepiece";
        sheet.onCancel = ^{
            // Cancel keeps the downloaded payload on the pinned result
            // for the next attempt; only the pin is released.
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        };
        sheet.onConfirm = ^{
            [weakSelf startInstallForItem:item info:info];
        };
        LCUpdaterPresentConfirmSheet(controller, sheet);
    };
    // Hui 2026-12-17: download first, confirm after, then replace.
    // Direct/.deb payloads already arrived with the update check;
    // GitHub downloads now (verified) before the sheet appears.
    if ([source.kind isEqualToString:@"github"] && !info.downloadedData.length) {
        UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在下载插件")
                                                                      message:LCLocalized(@"正在下载并校验…")
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [self presentViewController:wait animated:YES completion:^{
            [[LCUpdaterTweakManager sharedManager] prepareUpdateForItem:item updateInfo:info
                                                             completion:^(BOOL prepared, NSString *message) {
                [wait dismissViewControllerAnimated:YES completion:^{
                    if (!prepared) {
                        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
                        [weakSelf showErrorMessage:message ?: LCLocalized(@"下载失败")];
                        return;
                    }
                    presentSheet();
                }];
            }];
        }];
        return;
    }
    presentSheet();
}
- (void)startInstallForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在更新插件")
                                                                  message:LCLocalized(@"正在下载、校验并重新签名…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            // Release the pin regardless of controller lifetime (#7): the
            // install is done, so the extraction dir may be reclaimed now.
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            [[LCUpdaterUI sharedUI] refreshBadgeAfterInstall];
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCUpdaterLog(@"Restart prompt not shown (host busy) after tweak update: %@", message);
                    }
                    return;
                }
                UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? LCLocalized(@"更新完成") : LCLocalized(@"更新失败")
                                                                                message:message
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                [controller presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}
- (void)importFromFileTapped {
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    for (NSString *extension in @[@"dylib", @"deb", @"framework"]) {
        UTType *type = [UTType typeWithFilenameExtension:extension];
        if (type) {
            [types addObject:type];
        }
    }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) {
        [self importLocalFile:url];
    }
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
}
// 1.5.15: imports used to finish silently — a freshly imported global
// tweak just sat there until the user happened to restart, with nothing
// saying so. Mirror the update-install result: global tweaks get the
// restart prompt (with a real 立即重启), folder tweaks get a plain note.
- (void)showImportFinishedForItems:(NSArray<LCUpdaterTweakItem *> *)items {
    NSString *line = nil;
    if (items.count == 1) {
        line = LCLocalizedFormat(@"已导入 %@ 并完成签名。", items.firstObject.displayName);
    } else {
        line = LCLocalizedFormat(@"已导入 %lu 个插件并完成签名。", (unsigned long)items.count);
    }
    [self showRestartPromptForItems:items title:LCLocalized(@"已导入") line:line];
}
// 1.5.15: shared by imports and toggles — one prompt per page session.
// A restart pending from the first change covers later ones, and a
// second prompt would stack on the first.
// 1.5.16: "restart needed" and "takes effect next launch" are tracked
// separately. A folder-tweak import used to consume the single restart
// flag even though it needs no restart, so the next global import got no
// prompt at all. Each flag is also only set once its alert was really
// presented. The folder note is NOT suppressed by an earlier restart
// prompt — it is also the "import succeeded" confirmation.
- (void)showRestartPromptForItems:(NSArray<LCUpdaterTweakItem *> *)items title:(NSString *)title line:(NSString *)line {
    if (items.count == 0) {
        return;
    }
    BOOL needsRestart = NO;
    for (LCUpdaterTweakItem *item in items) {
        if (item.isGlobal) {
            needsRestart = YES;
            break;
        }
    }
    if (needsRestart) {
        if (_didShowRestartPrompt) {
            return;
        }
        if (LCUpdaterShowRestartPrompt(self, LCUpdaterJoinSentences(line, LCLocalized(@"请重启 LiveContainer 后生效。")))) {
            _didShowRestartPrompt = YES;
        }
        return;
    }
    if (_didShowNextLaunchNote || self.presentedViewController) {
        return;
    }
    UIAlertController *result = [UIAlertController alertControllerWithTitle:title
                                                                    message:LCUpdaterJoinSentences(line, LCLocalized(@"下次启动对应 App 时生效。"))
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:result animated:YES completion:nil];
    // 1.5.16 review: only record the note once it was really presented,
    // like the restart branch above — not before the present call.
    _didShowNextLaunchNote = YES;
}
- (void)importLocalFile:(NSURL *)url {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] importLocalFileAtURL:url intoFolder:_folder completion:^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [controller reload];
        if (items.count == 0) {
            [controller showError:error];
            return;
        }
        if (error) {
            // Imported, but signing failed: surface the warning.
            [controller showError:error];
        } else {
            LCUpdaterNotifyHaptic(YES);
            [controller showImportFinishedForItems:items];
        }
    }];
}
- (void)importFromURLTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"从链接导入")
                                                                   message:LCLocalized(@"粘贴 .dylib 或 .deb 的下载链接。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"https://…/Tweak.dylib";
        textField.keyboardType = UIKeyboardTypeURL;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"导入") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        // 1.5.14: a GitHub repo link is not a file link — a direct
        // .dylib/.deb URL still imports as before; anything else that
        // parses as owner/repo goes to the repo import instead of
        // failing with "只支持 .dylib 和 .deb 链接。".
        if (url && ([url.path.lowercaseString hasSuffix:@".dylib"] || [url.path.lowercaseString hasSuffix:@".deb"])) {
            [weakSelf importFromURL:url];
            return;
        }
        NSString *owner = nil, *repo = nil;
        if ([LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
            return;
        }
        if (!url) {
            [weakSelf showErrorMessage:LCLocalized(@"不是有效的 URL。")];
            return;
        }
        [weakSelf importFromURL:url];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromGitHubTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"从 GitHub 仓库导入")
                                                                   message:LCLocalized(@"输入仓库名（owner/repo）或 GitHub 仓库链接。")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"owner/repo";
        textField.keyboardType = UIKeyboardTypeDefault;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"下一步") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *owner = nil, *repo = nil;
        if (![LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf showErrorMessage:LCLocalized(@"仓库名无效，请填 owner/repo 或 GitHub 仓库链接。")];
            return;
        }
        [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromGitHubRepo:(NSString *)repo {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在导入")
                                                                  message:LCLocalized(@"正在获取 Release…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchDylibAssetNamesForRepo:repo completion:^(NSArray<NSString *> *names, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [wait dismissViewControllerAnimated:YES completion:^{
                if (error || !names) {
                    [controller showError:error];
                    return;
                }
                if (names.count == 0) {
                    [controller showErrorMessage:LCLocalized(@"这个仓库的 Release 历史里没有 .dylib 产物。")];
                    return;
                }
                if (names.count == 1) {
                    [controller importGitHubAsset:names.firstObject repo:repo];
                    return;
                }
                [controller pickGitHubAsset:names repo:repo];
            }];
        }];
    }];
}
- (void)pickGitHubAsset:(NSArray<NSString *> *)names repo:(NSString *)repo {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:LCLocalized(@"选择资源")
                                                                   message:LCLocalized(@"这个仓库的 Release 历史里有多个插件，请选择要导入的 .dylib。")
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    for (NSString *name in names) {
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [weakSelf importGitHubAsset:name repo:repo];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tableView;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.tableView.bounds), CGRectGetMidY(self.tableView.bounds), 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)importGitHubAsset:(NSString *)assetName repo:(NSString *)repo {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在导入")
                                                                  message:LCLocalized(@"正在下载…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    // Same as importFromURL: capture the folder before the block; do not
    // read _folder through weakSelf inside it.
    NSString *folder = _folder;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchLatestReleaseForRepo:repo
                                                             assetName:assetName
                                                    preferredAssetName:nil
                                                      installedVersion:nil
                                                            completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            if (error || !info) {
                [wait dismissViewControllerAnimated:YES completion:^{
                    [controller showError:error];
                }];
                return;
            }
            NSURL *assetURL = info.apiAssetURL ?: info.browserDownloadURL;
            if (!assetURL) {
                [wait dismissViewControllerAnimated:YES completion:^{
                    [controller showErrorMessage:LCLocalized(@"没有找到可用的 .dylib Release。")];
                }];
                return;
            }
            // Same URL/Accept choice as the tweak-update install
            // (Tweaks.m): the api.github.com asset URL needs
            // application/octet-stream, the browser download URL does not.
            NSString *accept = info.apiAssetURL ? @"application/octet-stream" : @"*/*";
            [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:assetURL accept:accept completion:^(NSData *data, NSInteger status, NSError *downloadError) {
                // downloadDataFromURL calls back on a background queue.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterTweaksViewController *controller = weakSelf;
                    if (!controller) {
                        return;
                    }
                    if (downloadError) {
                        [wait dismissViewControllerAnimated:YES completion:^{
                            [controller showError:downloadError];
                        }];
                        return;
                    }
                    if (status >= 400 || !data.length) {
                        [wait dismissViewControllerAnimated:YES completion:^{
                            [controller showErrorMessage:LCLocalizedFormat(@"下载失败（HTTP %ld）。", (long)status)];
                        }];
                        return;
                    }
                    [[LCUpdaterTweakManager sharedManager] importDylibData:data fileName:assetName intoFolder:folder completion:^(LCUpdaterTweakItem *item, NSError *importError) {
                        [wait dismissViewControllerAnimated:YES completion:^{
                            LCUpdaterTweaksViewController *controller = weakSelf;
                            if (!controller) {
                                return;
                            }
                            [controller reload];
                            if (!item) {
                                [controller showError:importError];
                                return;
                            }
                            // 1.5.15: the restart prompt runs after the
                            // save-source flow, so binding the source is
                            // never lost to an immediate restart.
                            // 1.5.16: a signing failure still offers the
                            // source, but only after the error alert is
                            // dismissed — presenting both in the same
                            // runloop used to drop the offer silently,
                            // since UIKit allows one presented VC at a
                            // time.
                            if (importError) {
                                __weak LCUpdaterTweaksViewController *weakController = controller;
                                [controller showError:importError completion:^{
                                    [weakController offerSaveGitHubSourceForItem:item repo:repo version:info.version completion:nil];
                                }];
                                return;
                            }
                            LCUpdaterNotifyHaptic(YES);
                            __weak LCUpdaterTweaksViewController *weakController = controller;
                            [controller offerSaveGitHubSourceForItem:item repo:repo version:info.version completion:^{
                                [weakController showImportFinishedForItems:@[item]];
                            }];
                        }];
                    }];
                });
            }];
        }];
    }];
}
- (void)offerSaveGitHubSourceForItem:(LCUpdaterTweakItem *)item repo:(NSString *)repo version:(NSString *)version completion:(nullable void (^)(void))completion {
    if ([[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath]) {
        if (completion) {
            completion();
        }
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"保存更新源？")
                                                                   message:LCLocalizedFormat(@"是否为 %@ 保存更新源？以后可以直接检查更新。", item.displayName)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"不用") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"保存") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf openSourceEditorForItem:item presetKind:@"github" presetURL:nil presetRepo:repo presetVersion:version afterEditorDismissed:completion];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromURL:(NSURL *)url {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在导入")
                                                                  message:LCLocalized(@"正在下载…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    // Capture the folder now: _folder must not be read through weakSelf
    // inside the completion block (the compiler forbids dereferencing a
    // __weak pointer's ivar).
    NSString *folder = _folder;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] importFromURL:url intoFolder:folder completion:^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (items.count == 0) {
                    [controller showError:error];
                    return;
                }
                // 1.5.15: same as the GitHub import — the restart prompt
                // runs after the save-source flow.
                // 1.5.16: on a signing failure, show the error first and
                // offer the source from its dismissal; two presentations
                // in one runloop lose the second one.
                __weak LCUpdaterTweaksViewController *weakController = controller;
                if (error) {
                    [controller showError:error completion:^{
                        if (items.count == 1 && kind.length) {
                            [weakController offerSaveSourceForItem:items.firstObject kind:kind urlString:url.absoluteString completion:nil];
                        }
                    }];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                void (^afterOffer)(void) = ^{
                    [weakController showImportFinishedForItems:items];
                };
                if (items.count == 1 && kind.length) {
                    [controller offerSaveSourceForItem:items.firstObject kind:kind urlString:url.absoluteString completion:afterOffer];
                } else {
                    afterOffer();
                }
            }];
        }];
    }];
}
- (void)offerSaveSourceForItem:(LCUpdaterTweakItem *)item kind:(NSString *)kind urlString:(NSString *)urlString completion:(nullable void (^)(void))completion {
    if ([[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath]) {
        if (completion) {
            completion();
        }
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"保存更新源？")
                                                                   message:LCLocalizedFormat(@"是否为 %@ 保存更新源？以后可以直接检查更新。", item.displayName)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"不用") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"保存") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf openSourceEditorForItem:item presetKind:kind presetURL:urlString presetRepo:nil presetVersion:nil afterEditorDismissed:completion];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)openSourceEditorForItem:(LCUpdaterTweakItem *)item presetKind:(NSString *)kind presetURL:(NSString *)url presetRepo:(NSString *)repo presetVersion:(NSString *)version afterEditorDismissed:(nullable void (^)(void))afterDismissed {
    LCUpdaterTweakSourceViewController *page = [[LCUpdaterTweakSourceViewController alloc] initWithItem:item presetKind:kind presetURL:url presetRepo:repo];
    page.presetInstalledVersion = version;
    page.onDismissed = afterDismissed;
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        // The cached result belongs to the old source; drop it now (the
        // re-check below replaces it) so the action sheet can never
        // offer the old source's bytes.
        [controller discardUpdateResultForItem:item];
        [controller reload];
        [controller checkUpdateForItem:item];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)signAllTapped {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在签名")
                                                                  message:LCLocalized(@"正在为当前文件夹的插件签名…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    // Same as importFromURL: capture the folder before the block; do not
    // read _folder through weakSelf inside it.
    NSString *folder = _folder;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] signAllInFolder:folder completion:^(BOOL success, NSString *message) {
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? LCLocalized(@"签名完成") : LCLocalized(@"签名失败")
                                                                                message:message
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
                [controller presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}
@end

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSectionKind) {
    LCUpdaterTweakManageSectionUpdates = 0,
    LCUpdaterTweakManageSectionSource,
    LCUpdaterTweakManageSectionInfo,
    LCUpdaterTweakManageSectionActions,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageUpdateRow) {
    LCUpdaterTweakManageUpdateStatus = 0,
    LCUpdaterTweakManageUpdateAction,
    LCUpdaterTweakManageUpdateCheck,
    LCUpdaterTweakManageUpdateRollback,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSourceRow) {
    LCUpdaterTweakManageSourceStatus = 0,
    LCUpdaterTweakManageSourceAction,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageInfoRow) {
    LCUpdaterTweakManageInfoVersion = 0,
    LCUpdaterTweakManageInfoFileName,
    LCUpdaterTweakManageInfoPath,
    LCUpdaterTweakManageInfoSize,
    LCUpdaterTweakManageInfoModified,
    LCUpdaterTweakManageInfoState,
    LCUpdaterTweakManageInfoType,
    LCUpdaterTweakManageInfoFolderCount,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageActionRow) {
    LCUpdaterTweakManageActionRename = 0,
    LCUpdaterTweakManageActionDelete,
};

static NSString *LCUpdaterTweakSourceKindName(LCUpdaterTweakSource *source) {
    if (!source) {
        return nil;
    }
    if ([source.kind isEqualToString:@"github"]) {
        return @"GitHub";
    }
    if ([source.kind isEqualToString:@"direct"]) {
        return LCLocalized(@"直链");
    }
    if ([source.kind isEqualToString:@"deb"]) {
        return @".deb";
    }
    return LCLocalized(@"未知的更新源类型。");
}

static NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source) {
    if (!source) {
        return LCLocalized(@"未设置更新源");
    }
    NSString *kind = LCUpdaterTweakSourceKindName(source);
    if ([source.kind isEqualToString:@"github"]) {
        NSString *repo = source.repo.length ? source.repo : LCLocalized(@"未知");
        return source.assetName.length
            ? [NSString stringWithFormat:@"%@ · %@ · %@", kind, repo, source.assetName]
            : [NSString stringWithFormat:@"%@ · %@", kind, repo];
    }
    NSString *url = source.urlString.length ? source.urlString : LCLocalized(@"未知");
    return [NSString stringWithFormat:@"%@ · %@", kind, url];
}

static UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item) {
    NSString *name = @"puzzlepiece";
    if (item.isFolder) {
        name = @"folder.fill";
    } else if (item.isTweakLoader) {
        name = @"gearshape.2.fill";
    } else if (item.isFramework) {
        name = @"shippingbox.fill";
    }
    UIImage *image = [UIImage systemImageNamed:name];
    return image ?: [UIImage systemImageNamed:@"puzzlepiece"];
}

static UIView *LCMakeTweakSummaryHeader(CGFloat width,
                                        LCUpdaterTweakItem *item,
                                        LCUpdaterTweakSource *source,
                                        LCUpdaterTweakUpdateInfo *updateInfo,
                                        NSUInteger folderCount) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;

    UIImageView *icon = [[UIImageView alloc] initWithImage:LCUpdaterTweakSymbol(item)];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.tintColor = [UIColor systemBlueColor];
    icon.backgroundColor = [UIColor tertiarySystemFillColor];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;

    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = item.displayName;

    UILabel *path = [[UILabel alloc] init];
    path.translatesAutoresizingMaskIntoConstraints = NO;
    path.font = LCScaledMono(12, UIFontWeightRegular);
    path.textColor = [UIColor secondaryLabelColor];
    path.numberOfLines = 2;
    path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    path.adjustsFontForContentSizeCategory = YES;
    path.text = item.relativePath;

    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(13, UIFontWeightSemibold);
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 2;
    if (item.isFolder) {
        status.text = LCLocalizedFormat(@"%lu 个插件", (unsigned long)folderCount);
        status.textColor = [UIColor secondaryLabelColor];
    } else if (item.isTweakLoader) {
        status.text = LCLocalized(@"LiveContainer 自带");
        status.textColor = [UIColor secondaryLabelColor];
    } else if (!item.isEnabled) {
        status.text = LCLocalized(@"已停用");
        status.textColor = [UIColor systemOrangeColor];
    } else if (updateInfo.available) {
        NSString *version = updateInfo.version.length ? updateInfo.version : LCLocalized(@"新版本");
        status.text = LCLocalizedFormat(@"可更新到 %@", version);
        status.textColor = [UIColor systemBlueColor];
    } else if (updateInfo) {
        status.text = LCLocalized(@"已是最新版本");
        status.textColor = [UIColor systemGreenColor];
    } else if (source) {
        status.text = LCLocalized(@"已启用");
        status.textColor = [UIColor secondaryLabelColor];
    } else if (item.isFramework) {
        status.text = LCLocalized(@"Framework");
        status.textColor = [UIColor secondaryLabelColor];
    } else {
        status.text = LCLocalized(@"未设置更新源");
        status.textColor = [UIColor systemOrangeColor];
    }

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, path, status]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:42],
        [icon.heightAnchor constraintEqualToConstant:42],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

@implementation LCUpdaterTweakManageViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_source;
    LCUpdaterTweakUpdateInfo *_updateInfo;
    NSDate *_latestBackupDate; // 1.5.16: newest update backup, nil when none exists
    NSUInteger _folderCount;
    BOOL _checking;
    BOOL _recheckAfterCurrentCheck;
    void (^_onChange)(void);
}

- (instancetype)initWithItem:(LCUpdaterTweakItem *)item onChange:(void (^)(void))onChange {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _item = item;
        _onChange = [onChange copy];
        _source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _updateInfo = [LCUpdaterTweakManager sharedManager].sharedUpdateResults[item.relativePath];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"管理");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 58;
    [self refreshFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshFromDisk];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeader];
    }
}

- (void)refreshFromDisk {
    if (!_item) {
        return;
    }
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSArray<LCUpdaterTweakItem *> *items = nil;
    if (_item.isFolder) {
        items = [manager scanRootItems];
    } else {
        NSString *parent = [_item.relativePath stringByDeletingLastPathComponent];
        items = parent.length ? [manager scanFolderItems:parent] : [manager scanRootItems];
    }
    LCUpdaterTweakItem *current = nil;
    for (LCUpdaterTweakItem *candidate in items) {
        if ([candidate.relativePath isEqualToString:_item.relativePath]) {
            current = candidate;
            break;
        }
    }
    if (!current) {
        if (self.navigationController.topViewController == self) {
            [self.navigationController popViewControllerAnimated:YES];
        }
        return;
    }
    _item = current;
    _source = [manager sourceForRelativePath:_item.relativePath];
    _updateInfo = manager.sharedUpdateResults[_item.relativePath];
    _latestBackupDate = [manager latestBackupDateForRelativePath:_item.relativePath];
    _folderCount = _item.isFolder
        ? [[manager scanFolderItems:_item.relativePath] count]
        : 0;
    [self refreshHeader];
    [self.tableView reloadData];
}

- (void)refreshHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = LCMakeTweakSummaryHeader(width, _item, _source, _updateInfo, _folderCount);
    LCSizeTableHeader(self.tableView, header);
}

- (BOOL)supportsUpdate {
    return _item && !_item.isFolder && !_item.isFramework && !_item.isTweakLoader;
}

- (NSArray<NSNumber *> *)sections {
    NSMutableArray<NSNumber *> *sections = [NSMutableArray array];
    if ([self supportsUpdate]) {
        [sections addObject:@(LCUpdaterTweakManageSectionUpdates)];
        [sections addObject:@(LCUpdaterTweakManageSectionSource)];
    }
    [sections addObject:@(LCUpdaterTweakManageSectionInfo)];
    if (_item && !_item.isTweakLoader) {
        [sections addObject:@(LCUpdaterTweakManageSectionActions)];
    }
    return sections;
}

- (LCUpdaterTweakManageSectionKind)sectionKind:(NSInteger)section {
    NSArray<NSNumber *> *sections = [self sections];
    if (section < 0 || section >= (NSInteger)sections.count) {
        return LCUpdaterTweakManageSectionInfo;
    }
    return (LCUpdaterTweakManageSectionKind)sections[section].integerValue;
}

- (NSArray<NSNumber *> *)updateRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(LCUpdaterTweakManageUpdateStatus)];
    if (_updateInfo.available) {
        [rows addObject:@(LCUpdaterTweakManageUpdateAction)];
    }
    if (_source) {
        [rows addObject:@(LCUpdaterTweakManageUpdateCheck)];
    }
    // 1.5.16: every update keeps a backup (last 3); offer the newest one
    // here. The row disappears when there is no backup yet.
    if (_latestBackupDate) {
        [rows addObject:@(LCUpdaterTweakManageUpdateRollback)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)infoRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if (_item.isFolder) {
        [rows addObject:@(LCUpdaterTweakManageInfoPath)];
        [rows addObject:@(LCUpdaterTweakManageInfoFolderCount)];
        [rows addObject:@(LCUpdaterTweakManageInfoType)];
        return rows;
    }
    if (!_item.isTweakLoader && !_item.isFramework) {
        [rows addObject:@(LCUpdaterTweakManageInfoVersion)];
    }
    [rows addObject:@(LCUpdaterTweakManageInfoFileName)];
    [rows addObject:@(LCUpdaterTweakManageInfoPath)];
    if (_item.size) {
        [rows addObject:@(LCUpdaterTweakManageInfoSize)];
    }
    if (_item.modificationDate) {
        [rows addObject:@(LCUpdaterTweakManageInfoModified)];
    }
    if (!_item.isTweakLoader) {
        [rows addObject:@(LCUpdaterTweakManageInfoState)];
    }
    [rows addObject:@(LCUpdaterTweakManageInfoType)];
    return rows;
}

- (NSString *)updateStatusText {
    if (!_source) {
        return LCLocalized(@"未设置更新源");
    }
    if (!_updateInfo) {
        return LCLocalized(@"尚未检查");
    }
    if (_updateInfo.available) {
        NSString *version = _updateInfo.version.length ? _updateInfo.version : LCLocalized(@"新版本");
        return LCLocalizedFormat(@"可更新到 %@", version);
    }
    return LCLocalized(@"已是最新版本");
}

- (NSString *)typeText {
    if (_item.isFolder) {
        return LCLocalized(@"文件夹");
    }
    if (_item.isTweakLoader) {
        return @"TweakLoader";
    }
    if (_item.isFramework) {
        return LCLocalized(@"Framework");
    }
    return _item.isGlobal ? LCLocalized(@"全局插件") : LCLocalized(@"文件夹插件");
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)[self sections].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return (NSInteger)[self updateRows].count;
        case LCUpdaterTweakManageSectionSource:
            return 2;
        case LCUpdaterTweakManageSectionInfo:
            return (NSInteger)[self infoRows].count;
        case LCUpdaterTweakManageSectionActions:
            return 2;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return LCLocalized(@"更新");
        case LCUpdaterTweakManageSectionSource:
            return LCLocalized(@"更新源");
        case LCUpdaterTweakManageSectionInfo:
            return _item.isFolder ? LCLocalized(@"文件夹信息") : LCLocalized(@"插件信息");
        case LCUpdaterTweakManageSectionActions:
            return LCLocalized(@"危险操作");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return LCLocalized(@"检查会使用当前更新源比较版本和文件哈希。");
        case LCUpdaterTweakManageSectionSource:
            return LCLocalized(@"设置更新源后可以检查并安装新版本。");
        case LCUpdaterTweakManageSectionInfo:
            if (_item.isTweakLoader) {
                return LCLocalized(@"TweakLoader.dylib 是 LiveContainer 自带的加载器，不能停用、删除或更新。");
            }
            if (_item.isFolder) {
                return LCLocalized(@"这个文件夹里的插件只会在使用它的 App 启动时加载。");
            }
            if (_item.isGlobal) {
                return LCLocalized(@"全局插件会加载到所有 App。停用只是改名（加 .disabled 后缀），不会删除文件。");
            }
            return LCLocalized(@"文件夹插件只会在使用这个文件夹的 App 启动时加载。");
        case LCUpdaterTweakManageSectionActions:
            return nil;
    }
    return nil;
}

- (UITableViewCell *)updateCellForRow:(LCUpdaterTweakManageUpdateRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-update"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-update"];
    }
    if (row == LCUpdaterTweakManageUpdateStatus) {
        LCUpdaterStyleManageCell(cell, @"arrow.triangle.2.circlepath", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"更新状态");
        cell.detailTextLabel.text = [self updateStatusText];
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateCheck) {
        LCUpdaterStyleManageCell(cell, @"magnifyingglass", [UIColor systemBlueColor], [UIColor systemBlueColor]);
        cell.textLabel.text = LCLocalized(@"检查更新");
        if (_checking) {
            UIActivityIndicatorView *spinner =
                [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
            cell.detailTextLabel.text = LCLocalized(@"正在检查更新");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.accessoryView = nil;
            cell.detailTextLabel.text = LCLocalized(@"使用当前更新源检查新版本");
        }
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateRollback) {
        // 1.5.16: roll back to the newest pre-update backup.
        LCUpdaterStyleManageCell(cell, @"arrow.uturn.backward", [UIColor systemBlueColor], [UIColor systemBlueColor]);
        cell.accessoryView = nil;
        cell.textLabel.text = LCLocalized(@"回退到上一版本");
        cell.detailTextLabel.text = LCLocalizedFormat(@"备份于 %@", LCFormatDateTime(_latestBackupDate));
        return cell;
    }
    LCUpdaterStyleManageCell(cell, @"arrow.down.circle", [UIColor systemBlueColor], [UIColor systemBlueColor]);
    cell.accessoryView = nil;
    NSString *version = _updateInfo.version.length ? _updateInfo.version : LCLocalized(@"新版本");
    cell.textLabel.text = LCLocalizedFormat(@"更新到 %@", version);
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(_updateInfo.size);
    if (size.length) {
        [meta addObject:size];
    }
    if (_updateInfo.unknownInstalled) {
        [meta addObject:LCLocalized(@"当前版本未知")];
    }
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    return cell;
}

- (UITableViewCell *)sourceCellForRow:(LCUpdaterTweakManageSourceRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-source"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-source"];
    }
    if (row == LCUpdaterTweakManageSourceStatus) {
        LCUpdaterStyleManageCell(cell, @"link", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"当前更新源");
        cell.detailTextLabel.text = LCUpdaterTweakSourceDescription(_source);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    LCUpdaterStyleManageCell(cell, _source ? @"pencil" : @"plus.circle",
                             [UIColor systemBlueColor], [UIColor systemBlueColor]);
    cell.textLabel.text = _source ? LCLocalized(@"编辑更新源") : LCLocalized(@"设置更新源");
    cell.detailTextLabel.text = LCUpdaterTweakSourceKindName(_source) ?: LCLocalized(@"GitHub / 直链 / .deb");
    return cell;
}

- (UITableViewCell *)infoCellForRow:(LCUpdaterTweakManageInfoRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-info"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-info"];
    }
    NSString *symbol = @"info.circle";
    NSString *title = nil;
    NSString *detail = nil;
    switch (row) {
        case LCUpdaterTweakManageInfoVersion:
            symbol = @"tag";
            title = LCLocalized(@"当前版本");
            detail = _source.installedVersion.length ? _source.installedVersion : LCLocalized(@"未知版本");
            break;
        case LCUpdaterTweakManageInfoFileName:
            symbol = @"doc";
            title = LCLocalized(@"文件名称");
            detail = _item.fileName;
            break;
        case LCUpdaterTweakManageInfoPath:
            symbol = @"folder";
            title = _item.isFolder ? LCLocalized(@"路径") : LCLocalized(@"文件路径");
            detail = _item.relativePath;
            break;
        case LCUpdaterTweakManageInfoSize:
            symbol = @"internaldrive";
            title = LCLocalized(@"文件大小");
            detail = LCFormatSize(_item.size) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoModified:
            symbol = @"clock";
            title = LCLocalized(@"修改时间");
            detail = LCFormatDate(_item.modificationDate) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoState:
            symbol = @"power";
            title = LCLocalized(@"启用状态");
            detail = _item.isEnabled ? LCLocalized(@"已启用") : LCLocalized(@"已停用");
            break;
        case LCUpdaterTweakManageInfoType:
            symbol = @"square.stack.3d.up";
            title = LCLocalized(@"类型");
            detail = [self typeText];
            break;
        case LCUpdaterTweakManageInfoFolderCount:
            symbol = @"square.grid.2x2";
            title = LCLocalized(@"包含插件");
            detail = LCLocalizedFormat(@"%lu 个插件", (unsigned long)_folderCount);
            break;
    }
    LCUpdaterStyleManageCell(cell, symbol, [UIColor secondaryLabelColor], [UIColor labelColor]);
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell *)actionCellForRow:(LCUpdaterTweakManageActionRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-action"];
    }
    BOOL deleteRow = row == LCUpdaterTweakManageActionDelete;
    LCUpdaterStyleManageCell(cell,
                             deleteRow ? @"trash" : @"pencil",
                             deleteRow ? [UIColor systemRedColor] : [UIColor systemBlueColor],
                             deleteRow ? [UIColor systemRedColor] : [UIColor systemBlueColor]);
    cell.textLabel.text = deleteRow ? LCLocalized(@"删除") : LCLocalized(@"重命名");
    if (deleteRow) {
        cell.detailTextLabel.text = _item.isFolder
            ? LCLocalized(@"会删除整个文件夹及里面的插件。")
            : LCLocalized(@"会从 Tweaks 文件夹删除这个插件。");
    } else {
        cell.detailTextLabel.text = _item.isFolder
            ? LCLocalized(@"重命名文件夹后，使用它的 App 需要重新选择文件夹。")
            : nil;
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            return [self updateCellForRow:(LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue
                               tableView:tableView];
        }
        case LCUpdaterTweakManageSectionSource:
            return [self sourceCellForRow:(LCUpdaterTweakManageSourceRow)indexPath.row tableView:tableView];
        case LCUpdaterTweakManageSectionInfo: {
            NSArray<NSNumber *> *rows = [self infoRows];
            return [self infoCellForRow:(LCUpdaterTweakManageInfoRow)rows[indexPath.row].integerValue
                             tableView:tableView];
        }
        case LCUpdaterTweakManageSectionActions:
            return [self actionCellForRow:(LCUpdaterTweakManageActionRow)indexPath.row tableView:tableView];
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            LCUpdaterTweakManageUpdateRow row =
                (LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterTweakManageUpdateAction) {
                [self confirmUpdate];
            } else if (row == LCUpdaterTweakManageUpdateCheck) {
                [self checkForUpdates];
            } else if (row == LCUpdaterTweakManageUpdateRollback) {
                [self confirmRollback];
            }
            return;
        }
        case LCUpdaterTweakManageSectionSource:
            if (indexPath.row == LCUpdaterTweakManageSourceAction) {
                [self openSourceEditor];
            }
            return;
        case LCUpdaterTweakManageSectionInfo:
            return;
        case LCUpdaterTweakManageSectionActions:
            if (indexPath.row == LCUpdaterTweakManageActionRename) {
                [self renameCurrentItem];
            } else {
                [self deleteCurrentItem];
            }
            return;
    }
}

- (void)notifyChange {
    if (_onChange) {
        _onChange();
    }
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好")
                                             style:UIAlertActionStyleDefault
                                           handler:nil]];
    UIViewController *host = self.presentedViewController ?: self;
    [host presentViewController:alert animated:YES completion:nil];
}

- (void)showError:(NSError *)error {
    [self showAlertWithTitle:LCLocalized(@"操作失败")
                     message:error.localizedDescription ?: LCLocalized(@"未知错误")];
}

- (void)checkForUpdates {
    if (!_source) {
        [self showAlertWithTitle:LCLocalized(@"未设置更新源")
                         message:LCLocalized(@"请先设置更新源。")];
        return;
    }
    if (_checking) {
        _recheckAfterCurrentCheck = YES;
        return;
    }
    _checking = YES;
    [self.tableView reloadData];
    LCUpdaterTweakItem *item = _item;
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            if (onChange) {
                onChange();
            }
            return;
        }
        controller->_checking = NO;
        [controller refreshFromDisk];
        BOOL recheck = controller->_recheckAfterCurrentCheck;
        controller->_recheckAfterCurrentCheck = NO;
        if (recheck) {
            [controller checkForUpdates];
            return;
        }
        if (error || !info) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(info.available);
        [controller notifyChange];
    }];
}

- (void)confirmUpdate {
    LCUpdaterTweakUpdateInfo *info = _updateInfo;
    if (!info || !info.available) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    LCUpdaterTweakSource *source = _source;
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
        UIAlertController *changed = [UIAlertController alertControllerWithTitle:LCLocalized(@"操作失败")
                                                                        message:LCLocalized(@"这个插件的更新源已更改，请重新检查更新。")
                                                                 preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [changed addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好")
                                                   style:UIAlertActionStyleDefault
                                                 handler:^(__unused UIAlertAction *action) {
            [weakSelf checkForUpdates];
        }]];
        [self presentViewController:changed animated:YES completion:nil];
        return;
    }
    NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"未知版本");
    NSString *newLabel = info.version.length ? info.version : LCLocalized(@"新版本");
    if (info.sha256.length && !info.version.length) {
        newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:LCLocalizedFormat(@"%@：%@ → %@", item.displayName, oldLabel, newLabel)];
    if (info.size) {
        [lines addObject:LCLocalizedFormat(@"大小：%@", LCFormatSize(info.size))];
    }
    if (info.unknownInstalled) {
        [lines addObject:LCLocalized(@"当前版本未知，将直接安装最新版。")];
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"更新插件")
                                                                   message:[lines componentsJoinedByString:@"\n"]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消")
                                             style:UIAlertActionStyleCancel
                                           handler:^(__unused UIAlertAction *action) {
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"更新")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        [weakSelf startInstallForItem:item info:info];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)startInstallForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在更新插件")
                                                                  message:LCLocalized(@"正在下载、校验并重新签名…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweakManageViewController *controller = weakSelf;
                if (!controller) {
                    if (onChange) {
                        onChange();
                    }
                    return;
                }
                [controller notifyChange];
                [controller refreshFromDisk];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCUpdaterLog(@"Restart prompt not shown (host busy) after tweak update: %@", message);
                    }
                    return;
                }
                [controller showAlertWithTitle:success ? LCLocalized(@"更新完成") : LCLocalized(@"更新失败")
                                      message:message];
            }];
        }];
    }];
}

/// 1.5.16: roll back to the newest pre-update backup. The current file is
/// backed up first by the install itself, so a rollback can itself be
/// rolled back.
- (void)confirmRollback {
    if (!_latestBackupDate) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    NSString *dateLabel = LCFormatDateTime(_latestBackupDate);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"回退插件")
                                                                   message:LCLocalizedFormat(@"将恢复到 %@ 的备份，当前版本会先备份起来，之后还可以再回退回来。", dateLabel)
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消")
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"回退")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        [weakSelf startRollbackForItem:item];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)startRollbackForItem:(LCUpdaterTweakItem *)item {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:LCLocalized(@"正在回退插件")
                                                                  message:LCLocalized(@"正在恢复备份并重新签名…")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] rollbackItem:item completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweakManageViewController *controller = weakSelf;
                if (!controller) {
                    if (onChange) {
                        onChange();
                    }
                    return;
                }
                [controller notifyChange];
                [controller refreshFromDisk];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCUpdaterLog(@"Restart prompt not shown (host busy) after rollback: %@", message);
                    }
                    return;
                }
                [controller showAlertWithTitle:success ? LCLocalized(@"回退完成") : LCLocalized(@"回退失败")
                                      message:message];
            }];
        }];
    }];
}

- (void)openSourceEditor {
    LCUpdaterTweakSourceViewController *page =
        [[LCUpdaterTweakSourceViewController alloc] initWithItem:_item
                                                     presetKind:nil
                                                      presetURL:nil
                                                     presetRepo:nil];
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:controller->_item.relativePath];
        [controller notifyChange];
        [controller refreshFromDisk];
        [controller checkForUpdates];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)renameCurrentItem {
    LCUpdaterTweakItem *item = _item;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"重命名")
                                                                   message:item.isFolder ? LCLocalized(@"重命名文件夹后，使用它的 App 需要重新选择文件夹。") : nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = item.displayName;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"重命名") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSError *error = nil;
        LCUpdaterTweakItem *renamed = [[LCUpdaterTweakManager sharedManager] renameItem:item
                                                                               toName:alert.textFields.firstObject.text
                                                                                error:&error];
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!renamed) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller notifyChange];
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)deleteCurrentItem {
    LCUpdaterTweakItem *item = _item;
    NSString *message = item.isFolder
        ? LCLocalized(@"会删除整个文件夹及里面的插件。")
        : LCLocalized(@"会从 Tweaks 文件夹删除这个插件。");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalizedFormat(@"删除 %@？", item.displayName)
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"删除") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        NSError *error = nil;
        if (![[LCUpdaterTweakManager sharedManager] deleteItem:item error:&error]) {
            [weakSelf showError:error];
            return;
        }
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller notifyChange];
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

@implementation LCUpdaterTweakSourceViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_existing;
    NSString *_presetURL;
    NSString *_presetRepo;
    NSInteger _kindIndex; // 0 github, 1 direct, 2 deb
    UITextField *_repoField;
    UITextField *_urlField;
    UITextField *_assetField;
    UILabel *_previewLabel;
    BOOL _previewing;
    BOOL _matchingSHA; // 1.5.11: direct/.deb save is matching the SHA
    // 1.5.16: the editor can go away while an async save step is running —
    // via Cancel or by swiping the sheet down. Both set _cancelled, and
    // every completion checks it before saving/presenting, so a dismissed
    // editor can never write a source or re-present an alert.
    BOOL _cancelled;
    // onDismissed must run exactly once per editor (the import flow chains
    // its restart prompt behind it).
    BOOL _didNotifyDismissed;
}
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item
                  presetKind:(NSString *)kind
                   presetURL:(NSString *)url
                  presetRepo:(NSString *)repo {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _item = item;
        _existing = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _kindIndex = 0;
        if ([kind isEqualToString:@"direct"]) {
            _kindIndex = 1;
        } else if ([kind isEqualToString:@"deb"]) {
            _kindIndex = 2;
        } else if (_existing) {
            _kindIndex = [_existing.kind isEqualToString:@"direct"] ? 1 : ([_existing.kind isEqualToString:@"deb"] ? 2 : 0);
        }
        _presetURL = url;
        _presetRepo = repo;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _item.displayName;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"取消")
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"保存")
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(saveTapped)];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 1.5.16: catch the interactive (swipe-down) dismissal. A pageSheet
    // dismissed by the user never calls any of our code, which used to
    // lose the 1.5.15 restart prompt for an import done right before.
    // The delegate is weak, so the page can point it at itself.
    self.navigationController.presentationController.delegate = self;
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    _cancelled = YES;
    [self notifyDismissedOnce];
}
/// Runs the editor's onDismissed at most once, whatever closed the page.
- (void)notifyDismissedOnce {
    if (_didNotifyDismissed) {
        return;
    }
    _didNotifyDismissed = YES;
    if (self.onDismissed) {
        self.onDismissed();
    }
}
/// Dismisses the whole editor from its presenter. Dismissing from inside
/// the navigation controller would dismiss an alert the page happens to be
/// showing instead of the editor (UIKit dismisses the receiver's presented
/// controller), which used to leave the sheet on screen.
- (void)dismissEditorWithCompletion:(nullable void (^)(void))completion {
    UIViewController *presenter = self.presentingViewController;
    if (!presenter) {
        // Safety net: never leave the editor on screen when UIKit cannot
        // tell us who presented it.
        UIViewController *fallback = self.navigationController ?: self;
        [fallback dismissViewControllerAnimated:YES completion:completion];
        return;
    }
    [presenter dismissViewControllerAnimated:YES completion:completion];
}
- (void)cancel {
    _cancelled = YES;
    // Deliberately retain self in the completion: the callback must still
    // run if UIKit has already released the presented controller by the
    // time the dismissal animation finishes.
    [self dismissEditorWithCompletion:^{
        [self notifyDismissedOnce];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    if (section == 1) {
        return _kindIndex == 0 ? 2 : 1;
    }
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"来源类型");
    }
    if (section == 1) {
        return _kindIndex == 0 ? LCLocalized(@"GitHub 仓库") : LCLocalized(@"下载链接");
    }
    return LCLocalized(@"预览");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1 && _kindIndex == 0) {
        return LCLocalized(@"仓库名填 owner/repo 或完整链接。资源名可留空，会按插件文件名在 Release 历史中匹配。");
    }
    if (section == 1 && _kindIndex == 2) {
        return LCLocalized(@"只支持 data.tar.gz 或 data.tar 的 .deb；tar.xz / tar.zst 不支持。");
    }
    if (section == 2) {
        return LCLocalized(@"保存后会立即检查一次更新。");
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"kind"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[LCLocalized(@"GitHub"), LCLocalized(@"直链"), @".deb"]];
        control.selectedSegmentIndex = _kindIndex;
        [control addTarget:self action:@selector(kindChanged:) forControlEvents:UIControlEventValueChanged];
        control.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:control];
        [NSLayoutConstraint activateConstraints:@[
            [control.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [control.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [control.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [control.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
        ]];
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"field"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UITextField *field = [[UITextField alloc] init];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:field];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [field.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [field.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [field.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
        ]];
        if (_kindIndex == 0) {
            if (indexPath.row == 0) {
                field.placeholder = @"owner/repo";
                field.keyboardType = UIKeyboardTypeDefault;
                field.text = _repoField ? _repoField.text : (_existing.repo.length ? _existing.repo : _presetRepo);
                _repoField = field;
            } else {
                field.placeholder = LCLocalized(@"资源名（可选，默认 .dylib）");
                field.text = _assetField ? _assetField.text : _existing.assetName;
                _assetField = field;
            }
        } else {
            field.placeholder = @"https://…";
            field.keyboardType = UIKeyboardTypeURL;
            field.text = _urlField ? _urlField.text : (_existing.urlString.length ? _existing.urlString : _presetURL);
            _urlField = field;
        }
        return cell;
    }
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"preview"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UILabel *label = [[UILabel alloc] init];
    label.font = LCScaledFont(14, UIFontWeightRegular);
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;
    label.adjustsFontForContentSizeCategory = YES;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    if (_matchingSHA) {
        label.text = LCLocalized(@"正在匹配 SHA…");
    } else if (_kindIndex == 0) {
        label.text = _previewing ? LCLocalized(@"正在读取 Release 历史…") : LCLocalized(@"点「保存」后会在 Release 历史中匹配资源。");
    } else if (_kindIndex == 1) {
        label.text = LCLocalized(@"保存后会下载链接并对比文件哈希来判断是否有更新。");
    } else {
        label.text = LCLocalized(@"保存后会下载 .deb 并对比其中 .dylib 的哈希来判断是否有更新。");
    }
    [cell.contentView addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
    ]];
    _previewLabel = label;
    return cell;
}
- (void)kindChanged:(UISegmentedControl *)control {
    _kindIndex = control.selectedSegmentIndex;
    [self.tableView reloadData];
}
- (void)showErrorMessage:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"保存失败")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)saveTapped {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakSource alloc] init];
    source.installedVersion = @"";
    source.installedSHA256 = @"";
    if (_kindIndex == 0) {
        NSString *owner = nil;
        NSString *repo = nil;
        NSString *input = [_repoField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![LCGitHubRepo parseInput:input owner:&owner repo:&repo]) {
            [self showErrorMessage:LCLocalized(@"仓库名无效，请填 owner/repo 或 GitHub 仓库链接。")];
            return;
        }
        source.kind = @"github";
        source.repo = [NSString stringWithFormat:@"%@/%@", owner, repo];
        NSString *asset = [_assetField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        source.assetName = asset.length ? asset : nil;
    } else {
        NSString *text = [_urlField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        if (!url) {
            [self showErrorMessage:LCLocalized(@"不是有效的 URL。")];
            return;
        }
        NSString *suffix = _kindIndex == 1 ? @"dylib" : @"deb";
        if (![[url.path.pathExtension lowercaseString] isEqualToString:suffix]) {
            [self showErrorMessage:LCLocalizedFormat(@"链接必须以 .%@ 结尾。", suffix)];
            return;
        }
        source.kind = _kindIndex == 1 ? @"direct" : @"deb";
        source.urlString = url.absoluteString;
    }
    if (_kindIndex == 0 && !source.assetName.length) {
        // 1.5.11: no asset name — fetch the Release's .dylib list so the
        // user picks the right one instead of silently taking the first
        // (one repo can hold several tweaks).
        [self resolveGitHubAssetAndSave:source];
        return;
    }
    if (_kindIndex != 0) {
        // 1.5.11: direct/.deb — match the SHA before dismissing, so the
        // list's re-check (onSaved) does not report a phantom update.
        // 1.5.19: only do this for a new or changed target. Re-saving the
        // same source keeps its existing baseline (and must not overwrite
        // the reset state left by a rollback).
        BOOL needsSHAMatch = !_existing || ![_existing hasSameIdentityAsSource:source];
        [self saveConfiguredSource:source presetVersion:nil];
        LCUpdaterNotifyHaptic(YES);
        if (needsSHAMatch) {
            [self matchSHAAndFinishSaving:source];
        } else {
            [self dismissAndNotifySaved];
        }
        return;
    }
    [self finishSavingSource:source];
}
- (void)saveConfiguredSource:(LCUpdaterTweakSource *)source presetVersion:(nullable NSString *)presetVersion {
    // 1.5.19: source identity may only be final after async asset
    // resolution, so reconcile here. Re-saving the same target keeps its
    // installed version/SHA and HEAD baseline; changing the target clears
    // them and must not backfill the SHA from the old target's cached state.
    BOOL allowBackfill = LCUpdaterPrepareTweakSourceForSave(source, _existing);
    if (presetVersion.length && !source.installedVersion.length) {
        source.installedVersion = presetVersion;
    }
    [[LCUpdaterTweakManager sharedManager] saveSource:source
                                      forRelativePath:_item.relativePath
                                       fillMissingSHA:allowBackfill];
}
- (void)finishSavingSource:(LCUpdaterTweakSource *)source {
    // 1.5.14: a GitHub import knows the Release version it came from.
    // Record it, otherwise the first check treats an unknown installed
    // version as newer and offers the same version as an update
    // (infoFromSelection) unless the release happens to carry a digest.
    [self saveConfiguredSource:source presetVersion:self.presetInstalledVersion];
    LCUpdaterNotifyHaptic(YES);
    [self dismissAndNotifySaved];
}
- (void)dismissAndNotifySaved {
    // Same reasoning as -cancel: keep the callbacks alive across the
    // dismissal, they are the only signal that the save finished.
    [self dismissEditorWithCompletion:^{
        if (self.onSaved) {
            self.onSaved();
        }
        [self notifyDismissedOnce];
    }];
}
- (void)resolveGitHubAssetAndSave:(LCUpdaterTweakSource *)source {
    _previewing = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [self.tableView reloadData];
    NSString *preferredName = _item.displayName;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] fetchDylibAssetNamesForRepo:source.repo completion:^(NSArray<NSString *> *names, NSError *error) {
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: the user may have cancelled (or swiped the sheet away)
        // while the Release history was loading. Do not save a source the
        // user no longer wants, and never present an alert on a page that
        // is already gone.
        if (strongSelf->_cancelled) {
            return;
        }
        strongSelf->_previewing = NO;
        strongSelf.navigationItem.rightBarButtonItem.enabled = YES;
        [strongSelf.tableView reloadData];
        if (error || !names) {
            // Listing failed — save as-is. The check resolves by tweak
            // file name, a single asset, or reports ambiguity; the save
            // itself must not be blocked by the listing.
            [strongSelf finishSavingSource:source];
            return;
        }
        NSString *matchingName = nil;
        for (NSString *name in names) {
            if ([name caseInsensitiveCompare:preferredName] == NSOrderedSame) {
                matchingName = name;
                break;
            }
        }
        if (matchingName.length) {
            source.assetName = matchingName;
            strongSelf->_assetField.text = matchingName;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 1) {
            source.assetName = names.firstObject;
            strongSelf->_assetField.text = names.firstObject;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 0) {
            [strongSelf showErrorMessage:LCLocalized(@"这个仓库的 Release 历史里没有 .dylib 产物。")];
            return;
        }
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:LCLocalized(@"选择资源")
                                                                       message:LCLocalized(@"这个仓库的 Release 历史里有多个插件，请选择这一个要用的 .dylib。")
                                                                preferredStyle:UIAlertControllerStyleActionSheet];
        for (NSString *name in names) {
            [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (strongSelf->_cancelled) {
                    return;
                }
                source.assetName = name;
                strongSelf->_assetField.text = name;
                [strongSelf finishSavingSource:source];
            }]];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:LCLocalized(@"取消") style:UIAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView = strongSelf.tableView;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(strongSelf.tableView.bounds), CGRectGetMidY(strongSelf.tableView.bounds), 1, 1);
        [strongSelf presentViewController:sheet animated:YES completion:nil];
    }];
}
- (void)matchSHAAndFinishSaving:(LCUpdaterTweakSource *)source {
    (void)source;
    _matchingSHA = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] autoMatchSHAForItem:_item completion:^(BOOL success, NSString *message) {
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: cancelled/dismissed while the SHA was being matched. The
        // source is already saved at this point, so there is nothing to
        // undo — just do not dismiss again or show an alert over the
        // caller's page.
        if (strongSelf->_cancelled) {
            return;
        }
        strongSelf->_matchingSHA = NO;
        strongSelf.navigationItem.rightBarButtonItem.enabled = YES;
        [strongSelf.tableView reloadData];
        if (!success) {
            // The source is saved; only the SHA match failed. Tell the
            // user, then dismiss — the re-check may still report an
            // update until the file is reinstalled once.
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"匹配 SHA 失败")
                                                                           message:message
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"好") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                [weakSelf dismissAndNotifySaved];
            }]];
            [strongSelf presentViewController:alert animated:YES completion:nil];
            return;
        }
        [strongSelf dismissAndNotifySaved];
    }];
}
@end
