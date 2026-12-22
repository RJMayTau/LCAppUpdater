// LCAppUpdater — Native tab entry UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Native tab entry

/// One host tab filtered out by the Replace Sources
/// transform (Sources replaced by Update, Tweaks removed),
/// retained so switching back to Native Tab — or teardown /
/// fallback — restores it at its original index. Exactly
/// one of uiTab / controller is set, matching the host
/// representation it was taken from.
typedef NS_ENUM(NSInteger, LCUpdaterReplacedHostTabKind) {
    LCUpdaterReplacedHostTabKindSources = 0,
    LCUpdaterReplacedHostTabKindTweaks,
};

@interface LCUpdaterReplacedHostTab : NSObject
@property (nonatomic, assign) LCUpdaterReplacedHostTabKind kind;
@property (nonatomic, strong, nullable) id uiTab;
@property (nonatomic, strong, nullable) UIViewController *controller;
@property (nonatomic, assign) NSInteger index;
@end

@implementation LCUpdaterReplacedHostTab
@end

/// Placeholder for the optional LiveContainer native tab. The
/// plugin's own tab bar controller is built lazily on first
/// selection, so enabling the tab does not load the Installed /
/// Sources lists at LiveContainer launch. The child is pinned to
/// this controller's bounds (not its safe area): the host tab bar
/// controller already insets this view / propagates the bottom
/// safe area, and the plugin tab bar then sits above the native
/// one instead of overlapping it.
/// Plain page container for native mode. Only the selected
/// page is a child with its view in the hierarchy; switching
/// removes the old page entirely. A nested UITabBarController
/// with a hidden bar (beta.10-12) kept stale page layers that
/// ghosted on foreground return and segment switch.
@implementation LCUpdaterPageContainerViewController {
    NSArray<UIViewController *> *_pages;
    NSUInteger _selectedIndex;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.view.opaque = YES;
    [self installSelectedPage];
}
- (NSArray<UIViewController *> *)viewControllers { return _pages; }
- (void)setViewControllers:(NSArray<UIViewController *> *)pages {
    UIViewController *old = self.selectedViewController;
    if (old) {
        // Replacing pages must not leave the keyboard up over
        // the incoming page (search field first responder in
        // the outgoing page's view tree). Presented sheets
        // live outside old.view and are untouched.
        [old.view endEditing:YES];
        [old willMoveToParentViewController:nil];
        [old.view removeFromSuperview];
        [old removeFromParentViewController];
    }
    _pages = [pages copy];
    if (_selectedIndex >= _pages.count && _selectedIndex != 0) {
        [self willChangeValueForKey:@"selectedIndex"];
        _selectedIndex = 0;
        [self didChangeValueForKey:@"selectedIndex"];
    }
    if (self.isViewLoaded) { [self installSelectedPage]; }
}
- (NSUInteger)selectedIndex { return _selectedIndex; }
- (UIViewController *)selectedViewController {
    return _selectedIndex < _pages.count ? _pages[_selectedIndex] : nil;
}
- (void)setSelectedIndex:(NSUInteger)index {
    if (index >= _pages.count || index == _selectedIndex) {
        if (index == _selectedIndex && self.isViewLoaded &&
            self.selectedViewController.view.superview != self.view) {
            [self installSelectedPage];
        }
        return;
    }
    UIViewController *old = self.selectedViewController;
    [self willChangeValueForKey:@"selectedIndex"];
    _selectedIndex = index;
    [self didChangeValueForKey:@"selectedIndex"];
    if (!self.isViewLoaded) { return; }
    if (old) {
        // Segment switch dismisses the keyboard: the outgoing
        // page (Installed/Sources/Tweaks search) must not keep
        // first responder over the incoming page. Presented
        // sheets live outside old.view and are untouched.
        [old.view endEditing:YES];
        [old willMoveToParentViewController:nil];
        [old.view removeFromSuperview];
        [old removeFromParentViewController];
    }
    [self installSelectedPage];
}
- (void)installSelectedPage {
    UIViewController *page = self.selectedViewController;
    if (!page || page.parentViewController == self) { return; }
    [self addChildViewController:page];
    page.view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:page.view];
    [NSLayoutConstraint activateConstraints:@[
        [page.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [page.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [page.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [page.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    [page didMoveToParentViewController:self];
}
@end

@interface LCUpdaterNativeTabViewController : UIViewController
@property (nonatomic, strong, nullable) LCUpdaterPageContainerViewController *pluginTabs;
@property (nonatomic, strong, nullable) UISegmentedControl *pageSwitcher;
@property (nonatomic, assign) NSUInteger initialInternalIndex;
@property (nonatomic, copy, nullable) void (^onFirstAppear)(LCUpdaterNativeTabViewController *controller);
@property (nonatomic, assign) BOOL observingPluginTabs;
- (void)syncPageSwitcher;
- (void)observePluginTabs;
@end

@implementation LCUpdaterNativeTabViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.view.opaque = YES;
    // Returning from background can leave stale layers from
    // the previous page ghosting over transparent regions.
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(forceRedraw)
               name:UIApplicationWillEnterForegroundNotification
             object:nil];
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(forceRedraw)
               name:UIApplicationDidBecomeActiveNotification
             object:nil];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_observingPluginTabs) {
        [_pluginTabs removeObserver:self
                         forKeyPath:@"selectedIndex"
                            context:LCUpdaterPluginTabsKVOContext];
    }
}
- (void)forceRedraw {
    LCUpdaterForceRedrawView(self.view);
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!_pluginTabs) { return; }
    // Floating host tab bar overlays content; safe area alone
    // does not always cover it (Settings rows slid under the
    // bar in beta.11 videos). Measure the bar and feed the
    // uncovered overlap as bottom additional safe area.
    CGFloat overlap = 0;
    UIWindow *window = self.view.window;
    if (window) {
        // Depth-capped: tab bars live near the window root;
        // walking a 512-cell grid every layout is waste.
        NSMutableArray<NSArray *> *queue =
            [NSMutableArray arrayWithObject:@[window, @0]];
        while (queue.count) {
            NSArray *entry = queue.firstObject;
            [queue removeObjectAtIndex:0];
            UIView *view = entry[0];
            NSUInteger depth = [entry[1] unsignedIntegerValue];
            if ([view isKindOfClass:[UITabBar class]] &&
                !view.hidden && view.alpha > 0.01 &&
                ![view isDescendantOfView:_pluginTabs.view]) {
                CGRect bar = [view convertRect:view.bounds
                                        toView:self.view];
                CGFloat candidate =
                    CGRectGetHeight(self.view.bounds) -
                    CGRectGetMinY(bar);
                candidate = MIN(MAX(candidate, 0),
                                CGRectGetHeight(bar) + 40);
                // First BFS hit may be a stale/other bar;
                // the intruding bar is the max overlap.
                overlap = MAX(overlap, candidate);
            }
            if (depth < 8) {
                for (UIView *sub in view.subviews) {
                    [queue addObject:@[sub, @(depth + 1)]];
                }
            }
        }
    }
    // +12 so the last row rests clear of the floating bar,
    // not flush under its top edge (overlay screenshot).
    CGFloat extra = overlap > 0
        ? MAX(0, overlap + 12 - self.view.safeAreaInsets.bottom)
        : 0;
    if (fabs(_pluginTabs.additionalSafeAreaInsets.bottom - extra) > 0.5) {
        UIEdgeInsets insets = _pluginTabs.additionalSafeAreaInsets;
        insets.bottom = extra;
        _pluginTabs.additionalSafeAreaInsets = insets;
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (!_pluginTabs && _onFirstAppear) {
        void (^block)(LCUpdaterNativeTabViewController *) = _onFirstAppear;
        _onFirstAppear = nil;
        block(self);
    }
    [self syncPageSwitcher];
}
- (void)syncPageSwitcher {
    if (!_pageSwitcher || !_pluginTabs) {
        return;
    }
    NSUInteger index = _pluginTabs.selectedIndex;
    if (index < (NSUInteger)_pageSwitcher.numberOfSegments &&
        _pageSwitcher.selectedSegmentIndex != (NSInteger)index) {
        _pageSwitcher.selectedSegmentIndex = (NSInteger)index;
    }
    // Segment titles stay plain: a count in the title
    // ("Installed (1)") reads oddly and truncates at narrow
    // widths. The total already badges the host tab (native
    // Update tab / Sources tab in overlay); per-page counts
    // stay on the tabBarItems for the modal manager.
    NSArray<UIViewController *> *pages = _pluginTabs.viewControllers;
    for (NSUInteger i = 0; i < pages.count &&
         i < (NSUInteger)_pageSwitcher.numberOfSegments; i++) {
        UIViewController *page = pages[i];
        if ([page isKindOfClass:[UINavigationController class]]) {
            page = [(UINavigationController *)page viewControllers].firstObject ?: page;
        }
        NSString *title = page.tabBarItem.title ?: @"";
        if (![[_pageSwitcher titleForSegmentAtIndex:(NSInteger)i]
                isEqualToString:title]) {
            [_pageSwitcher setTitle:title forSegmentAtIndex:(NSInteger)i];
        }
    }
}
- (void)pageSwitcherChanged:(UISegmentedControl *)sender {
    if (!_pluginTabs ||
        sender.selectedSegmentIndex < 0 ||
        (NSUInteger)sender.selectedSegmentIndex >=
            _pluginTabs.viewControllers.count) {
        return;
    }
    // Preserve each page's navigation stack across switches.
    // The page container removes the old page's view outright,
    // so nothing stale can ghost over the incoming page.
    _pluginTabs.selectedIndex = (NSUInteger)sender.selectedSegmentIndex;
    [self syncPageSwitcher];
}
static void *LCUpdaterPluginTabsKVOContext =
    &LCUpdaterPluginTabsKVOContext;
- (void)observePluginTabs {
    if (_observingPluginTabs || !_pluginTabs) {
        return;
    }
    [_pluginTabs addObserver:self forKeyPath:@"selectedIndex"
                     options:NSKeyValueObservingOptionNew
                     context:LCUpdaterPluginTabsKVOContext];
    _observingPluginTabs = YES;
}
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context {
    if (context == LCUpdaterPluginTabsKVOContext) {
        [self syncPageSwitcher];
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object
                               change:change context:context];
    }
}
@end

@interface LCUpdaterUI () <UIGestureRecognizerDelegate>
- (void)armNativeForegroundGuard;
- (void)syncNativeTab;
@property (nonatomic, strong) NSTimer *visibilityTimer;
@property (nonatomic, assign) NSTimeInterval lastOverlayFullSync;
@property (nonatomic, assign) NSUInteger badgeCount;
@property (nonatomic, weak, nullable) UITabBarItem *tweaksTabItem;
@property (nonatomic, weak, nullable) UITabBarItem *installedTabItem;
@property (nonatomic, assign) BOOL badgeRefreshPending;
@property (nonatomic, strong, nullable) NSTimer *badgePollTimer;
@property (nonatomic, assign) NSUInteger preHandoffBadgeCount;
@property (nonatomic, assign) NSTimeInterval badgePollDeadline;
@property (nonatomic, assign) BOOL badgePollInFlight;
@property (nonatomic, assign) NSUInteger badgePollGeneration;
@property (nonatomic, copy, nullable) NSString *badgePollTargetBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *badgePollTargetVersion;
@property (nonatomic, copy, nullable) NSString *badgePollTargetBuildVersion;
@property (nonatomic, assign) NSUInteger badgePollPresentForcedGeneration;
@property (nonatomic, assign) BOOL aliasSnapshotRefreshInFlight;
@property (nonatomic, assign) BOOL aliasSnapshotRefreshPending;
@property (nonatomic, strong, nullable) LCUpdaterNativeTabViewController *nativeTabContainer;
@property (nonatomic, weak, nullable) UITabBarController *hostTabBarController;
@property (nonatomic, weak, nullable) UITabBarController *modalTabController;
@property (nonatomic, assign) NSInteger lastHostTabIndex;
@property (nonatomic, assign) BOOL nativeSelectionDesired;
@property (nonatomic, assign) BOOL nativeWasSelectedAtBackground;
@property (nonatomic, assign) BOOL nativeForegroundGuardArmed;
@property (nonatomic, assign) NSTimeInterval nativeForegroundGuardUntil;
@property (nonatomic, assign) NSTimeInterval nativeTabTapTime;
@property (nonatomic, assign) BOOL nativeSyncInProgress;
@property (nonatomic, assign) BOOL nativePreparedForSelection;
@property (nonatomic, strong, nullable) NSMutableArray<NSNumber *> *nativeStripTimes;
@property (nonatomic, strong, nullable) NSMutableArray<NSNumber *> *nativeRebuildTimes;
@property (nonatomic, assign) BOOL nativeTabGivenUp;
@property (nonatomic, assign) BOOL nativeTabWasPresent;
@property (nonatomic, assign) BOOL nativeTabWasSelected;
@property (nonatomic, assign) NSUInteger nativeTabSuppressReaddDepth;
@property (nonatomic, assign) NSTimeInterval nativeTabGivenUpUntil;
@property (nonatomic, assign) NSTimeInterval lastNativeTabDiagLog;
@property (nonatomic, copy, nullable) NSString *lastNativeTabDiagSignature;
@property (nonatomic, assign) NSTimeInterval lastNativeTabSetterDiagLog;
@property (nonatomic, assign) NSTimeInterval lastNativeTabEarlyExitLog;
@property (nonatomic, assign) NSTimeInterval lastNativeTabViewScanTime;
@property (nonatomic, assign) NSTimeInterval lastNativeTabRerankTime;
@property (nonatomic, strong, nullable) NSHashTable<UITabBarController *> *nativeViewScanCandidates;
@property (nonatomic, assign) NSUInteger nativeTabGiveUpCount;
@property (nonatomic, assign) NSTimeInterval nativeTabLastStripTime;
@property (nonatomic, assign) NSTimeInterval nativeTabPresentSince;
@property (nonatomic, assign) NSTimeInterval lastNativeTabDisabledCheck;
@property (nonatomic, weak, nullable) UIViewController *lastHostTabController;
// Docked tab-accessory fallback (beta.9): SwiftUI's
// UIKitTabBarController has viewControllers == [] and does not
// render an externally added tab, so when Native Tab is on and
// no real tab is visibly rendered, a docked Update button above
// the host tab bar toggles the plugin embedded over the host
// page. Single-container invariant: the container lives in
// exactly one of {host bar, embedded overlay, nowhere}.
@property (nonatomic, strong, nullable) LCUpdaterDockButton *dockButton;
@property (nonatomic, strong, nullable) UILabel *dockLabel;
@property (nonatomic, strong, nullable) UILabel *dockBadge;
@property (nonatomic, assign) BOOL embeddedOpen;
@property (nonatomic, weak, nullable) UIViewController *embeddedRootViewController;
@property (nonatomic, weak, nullable) UITabBarController *embeddedHostTabBarController;
@property (nonatomic, weak, nullable) UITabBarItem *embeddedHostSelectedItem;
@property (nonatomic, copy, nullable) NSString *embeddedHostSelectedTitle;
@property (nonatomic, weak, nullable) UIViewController *embeddedHostSelectedController;
@property (nonatomic, assign) NSTimeInterval lastDockDiagLog;
@property (nonatomic, copy, nullable) NSString *lastDockDiagReason;
@property (nonatomic, assign) NSTimeInterval lastVc0DiagLog;
@property (nonatomic, assign) NSTimeInterval lastNativeDropLog;
// iOS 18+ UITab injection (beta.9 primary path): SwiftUI's
// UIKitTabBarController keeps viewControllers empty and owns
// [UITab]; our tab is a real UITab whose provider returns the
// container. Typed id + dynamic selectors so the dylib builds
// and loads on older SDKs/systems.
@property (nonatomic, strong, nullable) id nativeUITab;
// Replace Sources Tab (experimental): the filtered-out
// host Sources + Tweaks tabs/controllers are retained so
// switching to Native Tab (or teardown / fallback)
// restores both at their old indices.
@property (nonatomic, strong, nullable)
    NSMutableArray<LCUpdaterReplacedHostTab *> *replacedHostTabs;
@property (nonatomic, assign) BOOL replaceSourcesApplied;
@property (nonatomic, assign) BOOL replaceSourcesIneffective;
@property (nonatomic, assign) NSTimeInterval lastReplaceSourcesAttempt;
@property (nonatomic, weak, nullable) id lastHostUITab;
@property (nonatomic, assign) NSInteger lastHostUITabIndex;
// Sources Overlay (beta.20, experimental): no tab injection.
// The plugin container is a child of the host's own Sources
// page controller, covering it; the host keeps owning tab
// selection, so there is no selection guard to fight. The
// dock fallback only shows when no Sources page can be
// found (secondary LiveContainer) or discovery fails while
// the Sources tab itself is selected.
@property (nonatomic, assign) BOOL sourcesOverlayAttached;
@property (nonatomic, weak, nullable)
    UIViewController *sourcesOverlayHostController;
@property (nonatomic, assign) BOOL sourcesOverlayFallbackActive;
@property (nonatomic, assign) NSTimeInterval sourcesOverlayMissingSince;
@property (nonatomic, assign) NSTimeInterval lastSourcesOverlayDiagLog;
@property (nonatomic, copy, nullable) NSString *lastSourcesOverlayDiagSignature;
@property (nonatomic, assign) BOOL entryModeSyncKnown;
@property (nonatomic, assign) BOOL wasSourcesOverlayMode;
@property (nonatomic, assign) NSTimeInterval sourcesOverlaySelectUntil;
@property (nonatomic, assign) NSUInteger lastBadgeTotal;
// Saved host Sources chrome, restored verbatim on detach.
@property (nonatomic, weak, nullable)
    UIViewController *sourcesOverlayNavItemOwner;
@property (nonatomic, strong, nullable)
    NSArray<UIBarButtonItem *> *savedSourcesLeftItems;
@property (nonatomic, strong, nullable)
    NSArray<UIBarButtonItem *> *savedSourcesRightItems;
@property (nonatomic, strong, nullable)
    UISearchController *savedSourcesSearchController;
@property (nonatomic, assign) BOOL savedSourcesHidesBackButton;
@property (nonatomic, weak, nullable)
    UINavigationController *sourcesOverlayNavController;
@property (nonatomic, assign) BOOL savedSourcesNavBarHidden;
@property (nonatomic, assign) BOOL sourcesOverlayNavBarHiddenByUs;
// Saved badge state of the native Sources tab item / UITab.
@property (nonatomic, weak, nullable) UITabBarItem *sourcesBadgeItem;
@property (nonatomic, copy, nullable) NSString *savedSourcesBadgeValue;
@property (nonatomic, weak, nullable) id sourcesBadgeTab;
@property (nonatomic, copy, nullable) NSString *savedSourcesTabBadgeValue;
@property (nonatomic, assign) BOOL sourcesBadgeApplied;
- (LCUpdaterNativeTabViewController *)makeNativeTabContainer;
- (void)syncNativeTab;
- (void)syncNativeDock;
- (BOOL)sourcesOverlayMode;
- (void)syncSourcesOverlay;
- (void)detachSourcesOverlay;
- (void)clearSourcesOverlayBadge;
- (void)applySourcesOverlayBadge;
- (NSUInteger)sourcesOverlayIndexForHost:(UITabBarController * _Nullable)host;
- (NSInteger)sourcesOverlaySelectedIndexForHost:(UITabBarController * _Nullable)host;
- (void)selectHostTabAwayFromSources;
- (void)embedPluginTabsInNativeContainer:
    (LCUpdaterNativeTabViewController *)container;
- (void)prepareManagerForDisplay:(UIViewController *)tabs;
- (UITabBarController * _Nullable)findNativeHostTabBarController;
- (BOOL)isSourcesHostController:(UIViewController *)controller;
- (void)removeNativeTabFromHost:(UITabBarController *)tabs;
- (void)detachNativeTabTapObserver:(UITabBarController *)tabs;
- (UITabBarController * _Nullable)actualNativeTabHost;
- (NSString *)nativeTabDiagTitle:(NSString * _Nullable)title;
- (void)restoreSourcesOverlayChrome;
- (void)restoreSourcesOverlayNavBar;
- (void)closeEmbeddedNativeTab;
- (void)openEmbeddedNativeTabInRoot:(UIViewController *)root;
- (BOOL)nativeRealTabVisible;
- (BOOL)isStructurallyValidNativeHost:(UITabBarController *)tabs;
- (BOOL)isOwnNativeTabCandidate:(UITabBarController *)tabs;
- (void)addNativeHostCandidate:(UITabBarController *)tabs
                          into:(NSMutableArray<UITabBarController *> *)out;
- (void)collectNativeHostCandidatesInView:(UIView *)view
                                     into:(NSMutableArray<UITabBarController *> *)out
                                    depth:(NSUInteger)depth
                                   budget:(NSUInteger *)budget;
- (NSUInteger)nativeTabCandidateDepth:(UITabBarController *)tabs;
- (NSString *)nativeTabDiagTitle:(NSString *)title;
- (NSArray<UIViewController *> * _Nullable)augmentedNativeTabControllers:
    (NSArray<UIViewController *> * _Nullable)incoming
    forHost:(UITabBarController *)tabs;
- (NSArray * _Nullable)augmentedNativeTabs:(NSArray * _Nullable)incoming
                                   forHost:(UITabBarController *)tabs;
// Dynamic UITab (iOS 18+) helpers; nil/NO when unavailable.
- (NSArray * _Nullable)nativeTabsOfHost:(UITabBarController *)host;
- (id _Nullable)ourNativeUITabInTabs:(NSArray * _Nullable)tabs;
- (BOOL)nativeUITabPresentInHost:(UITabBarController * _Nullable)host;
- (id _Nullable)makeNativeUITab;
- (BOOL)applyNativeTabs:(NSArray *)tabs
                forHost:(UITabBarController *)host
               animated:(BOOL)animated;
- (id _Nullable)selectedNativeTabOfHost:(UITabBarController *)host;
- (void)setSelectedNativeTab:(id _Nullable)tab
                     forHost:(UITabBarController *)host;
- (NSString * _Nullable)nativeTabTitleOfTab:(id _Nullable)tab;
- (NSString * _Nullable)canonicalNativeHostTitle:(NSString * _Nullable)title;
- (BOOL)replaceSourcesWanted;
- (NSUInteger)sourcesIndexInNativeTabs:(NSArray * _Nullable)tabs;
- (NSUInteger)tweaksIndexInNativeTabs:(NSArray * _Nullable)tabs;
- (NSUInteger)sourcesIndexInControllers:(NSArray<UIViewController *> * _Nullable)controllers;
- (NSUInteger)tweaksIndexInControllers:(NSArray<UIViewController *> * _Nullable)controllers;
- (LCUpdaterReplacedHostTab * _Nullable)replacedHostTabOfKind:(LCUpdaterReplacedHostTabKind)kind;
- (void)cacheReplacedHostTabOfKind:(LCUpdaterReplacedHostTabKind)kind uiTab:(id _Nullable)uiTab controller:(UIViewController * _Nullable)controller index:(NSUInteger)index;
- (BOOL)replacedHostTabsOwedInNativeTabs:(NSArray * _Nullable)tabs;
- (BOOL)replacedHostTabsOwedInControllers:(NSArray<UIViewController *> * _Nullable)controllers;
- (NSMutableArray *)nativeTabsByRestoringReplaced:(NSArray * _Nullable)tabs;
- (NSMutableArray<UIViewController *> *)controllersByRestoringReplaced:(NSArray<UIViewController *> * _Nullable)controllers;
- (void)pruneReplacedHostTabsPresentInNativeTabs:(NSArray * _Nullable)tabs;
- (void)pruneReplacedHostTabsPresentInControllers:(NSArray<UIViewController *> * _Nullable)controllers;
- (NSArray *)nativeTabsByInstallingOurTab:(id)ourTab intoTabs:(NSArray *)incoming forHost:(UITabBarController * _Nullable)host;
- (NSArray<UIViewController *> *)controllersByInstallingContainer:(LCUpdaterNativeTabViewController *)container intoControllers:(NSArray<UIViewController *> *)incoming forHost:(UITabBarController * _Nullable)host;
@end

@interface LCUpdaterUI (NativeTabSwizzle)
- (NSArray<UIViewController *> * _Nullable)augmentedNativeTabControllers:
    (NSArray<UIViewController *> * _Nullable)incoming
    forHost:(UITabBarController *)tabs;
- (NSArray * _Nullable)augmentedNativeTabs:(NSArray * _Nullable)incoming
                                   forHost:(UITabBarController *)tabs;
/// Foreground selection guard (beta.13): SwiftUI resets host
/// selection to Apps on foreground return, flashing it before
/// sync restores Update. While the guard window is open and
/// our tab was selected at background, host selection setters
/// are redirected to our tab synchronously — no flash frame.
- (id _Nullable)guardedSelectedTab:(id _Nullable)tab
                           forHost:(UITabBarController *)host;
- (NSUInteger)guardedSelectedIndex:(NSUInteger)index
                           forHost:(UITabBarController *)host;
- (UIViewController * _Nullable)guardedSelectedViewController:
    (UIViewController * _Nullable)controller
    forHost:(UITabBarController *)host;
- (void)selectOurNativeTabAfterSetTabsForHost:(UITabBarController *)host;
@end

typedef void (*LCUpdaterSetViewControllersImp)(id, SEL, NSArray *);
typedef void (*LCUpdaterSetViewControllersAnimatedImp)(id, SEL, NSArray *, BOOL);
static LCUpdaterSetViewControllersImp LCUpdaterOrigSetViewControllers;
static LCUpdaterSetViewControllersAnimatedImp LCUpdaterOrigSetViewControllersAnimated;
static LCUpdaterSetViewControllersImp LCUpdaterOrigSetTabs;
static LCUpdaterSetViewControllersAnimatedImp LCUpdaterOrigSetTabsAnimated;
// Cheap hot-path gate: while Native Tab is off the swizzled
// setters must not read defaults or walk incoming controllers
// for every tab bar in the process. syncNativeTab (0.15s tick)
// keeps this in step with the preference.
// Atomic: the swizzled setters can be entered from any thread
// (they bail to the original off-main), while syncNativeTab
// writes this on the main thread.
static _Atomic BOOL LCUpdaterNativeTabSwizzleActive;
// Sources Overlay mode: the swizzled setters/guard must pass
// through untouched (no injection, no selection redirect).
// syncNativeTab keeps this in step; hot paths read the flag
// instead of defaults.
static _Atomic BOOL LCUpdaterSourcesOverlayActiveFlag;

static void LCUpdaterSwizzledSetViewControllers(id self, SEL _cmd,
                                                NSArray *controllers) {
    NSArray *augmented = nil;
    if (atomic_load_explicit(&LCUpdaterNativeTabSwizzleActive,
                                 memory_order_relaxed) &&
        [NSThread isMainThread]) {
        @try {
            augmented = [[LCUpdaterUI sharedUI]
                augmentedNativeTabControllers:controllers
                                      forHost:(UITabBarController *)self];
        } @catch (__unused NSException *exception) {
            augmented = nil;
        }
    }
    LCUpdaterOrigSetViewControllers(self, _cmd, augmented ?: controllers);
}

static void LCUpdaterSwizzledSetViewControllersAnimated(id self, SEL _cmd,
                                                        NSArray *controllers,
                                                        BOOL animated) {
    NSArray *augmented = nil;
    if (atomic_load_explicit(&LCUpdaterNativeTabSwizzleActive,
                                 memory_order_relaxed) &&
        [NSThread isMainThread]) {
        @try {
            augmented = [[LCUpdaterUI sharedUI]
                augmentedNativeTabControllers:controllers
                                      forHost:(UITabBarController *)self];
        } @catch (__unused NSException *exception) {
            augmented = nil;
        }
    }
    LCUpdaterOrigSetViewControllersAnimated(self, _cmd,
                                           augmented ?: controllers, animated);
}

// iOS 18+ tabs API: SwiftUI's UIKitTabBarController installs
// [UITab] through setTabs:animated: (viewControllers stays
// empty), so augment there exactly like the viewControllers
// setter. Selectors resolved dynamically: pre-iOS18 systems
// simply have no such methods to swizzle. A host subclass
// overriding setTabs: without calling super bypasses the
// base swizzle (host rebuild lands ours=0), so subclass
// overrides are hooked too and originals resolved per class
// through the same registry as the selection setters.
static IMP LCUpdaterResolveSelectionOrigImp(id object, SEL sel, IMP fallback);
static void LCUpdaterCallSelectionOrig(id object, SEL sel, IMP imp,
                                       void (^call)(IMP));
static NSArray *LCUpdaterAugmentedTabsForSetTabs(id self, NSArray *tabs) {
    if (!atomic_load_explicit(&LCUpdaterNativeTabSwizzleActive,
                              memory_order_relaxed) ||
        ![NSThread isMainThread]) {
        return nil;
    }
    @try {
        return [[LCUpdaterUI sharedUI]
            augmentedNativeTabs:tabs
                        forHost:(UITabBarController *)self];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}
static void LCUpdaterSelectAfterSetTabs(id self, NSArray *augmented) {
    // Even when augmented is nil: our tab may already be in
    // the incoming list while selection was reset to Apps in
    // the same setTabs: — select checks desire/guard itself.
    (void)augmented;
    @try {
        [[LCUpdaterUI sharedUI]
            selectOurNativeTabAfterSetTabsForHost:
                (UITabBarController *)self];
    } @catch (__unused NSException *exception) {}
}
static void LCUpdaterSwizzledSetTabs(id self, SEL _cmd,
                                     NSArray *tabs) {
    NSArray *augmented = LCUpdaterAugmentedTabsForSetTabs(self, tabs);
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetTabs);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetViewControllersImp)imp)(self, _cmd,
                                              augmented ?: tabs);
    });
    // Host rebuilt its tabs without us (ours=0) and we just
    // injected synchronously; if selection was desired, select
    // ours in the same runloop turn — no Apps flash frame
    // waiting for the 0.15s sync tick.
    LCUpdaterSelectAfterSetTabs(self, augmented);
}

static void LCUpdaterSwizzledSetTabsAnimated(id self, SEL _cmd,
                                             NSArray *tabs, BOOL animated) {
    NSArray *augmented = LCUpdaterAugmentedTabsForSetTabs(self, tabs);
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetTabsAnimated);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetViewControllersAnimatedImp)imp)(
            self, _cmd, augmented ?: tabs, animated);
    });
    LCUpdaterSelectAfterSetTabs(self, augmented);
}

typedef void (*LCUpdaterSetSelectedTabImp)(id, SEL, id);
typedef void (*LCUpdaterSetSelectedIndexImp)(id, SEL, NSUInteger);
static LCUpdaterSetSelectedTabImp LCUpdaterOrigSetSelectedTab;
static LCUpdaterSetSelectedIndexImp LCUpdaterOrigSetSelectedIndex;
static LCUpdaterSetSelectedTabImp LCUpdaterOrigSetSelectedViewController;
// Original IMPs per class (base + any host subclass that
// overrides a selection setter without calling super, e.g.
// SwiftUI.UIKitTabBarController): a base-only swizzle is
// bypassed entirely by such an override, so the foreground
// guard never sees the reset. Keyed by class pointer ->
// selector name -> IMP. In-progress entries let a subclass
// original that calls super fall through to the next
// registered IMP instead of recursing into itself.
static NSMutableDictionary<NSValue *, NSMutableDictionary<NSString *, NSValue *> *> *
    LCUpdaterSelectionOrigImps;
static NSMutableArray<NSArray *> *LCUpdaterSelectionImpsInProgress;
static void LCUpdaterRegisterSelectionOrigImp(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) { return; }
    @synchronized ([UITabBarController class]) {
        if (!LCUpdaterSelectionOrigImps) {
            LCUpdaterSelectionOrigImps = [NSMutableDictionary dictionary];
            LCUpdaterSelectionImpsInProgress = [NSMutableArray array];
        }
        NSValue *key = [NSValue valueWithPointer:(void *)cls];
        NSMutableDictionary<NSString *, NSValue *> *bySelector =
            LCUpdaterSelectionOrigImps[key];
        if (!bySelector) {
            bySelector = [NSMutableDictionary dictionary];
            LCUpdaterSelectionOrigImps[key] = bySelector;
        }
        bySelector[NSStringFromSelector(sel)] =
            [NSValue valueWithPointer:(void *)imp];
    }
}
static IMP LCUpdaterResolveSelectionOrigImp(id object, SEL sel, IMP fallback) {
    @synchronized ([UITabBarController class]) {
        for (Class cls = [object class]; cls;
             cls = class_getSuperclass(cls)) {
            NSValue *value = LCUpdaterSelectionOrigImps[
                [NSValue valueWithPointer:(void *)cls]][
                NSStringFromSelector(sel)];
            if (!value) { continue; }
            IMP imp = (IMP)[value pointerValue];
            BOOL inProgress = NO;
            for (NSArray *entry in LCUpdaterSelectionImpsInProgress) {
                if ([entry[0] pointerValue] == (__bridge void *)object &&
                    [entry[1] pointerValue] == (void *)sel &&
                    [entry[2] pointerValue] == (void *)imp) {
                    inProgress = YES;
                    break;
                }
            }
            if (!inProgress) { return imp; }
        }
    }
    return fallback;
}
static void LCUpdaterCallSelectionOrig(id object, SEL sel, IMP imp,
                                       void (^call)(IMP)) {
    if (!imp) { return; }
    NSArray *entry = @[
        [NSValue valueWithPointer:(__bridge void *)object],
        [NSValue valueWithPointer:(void *)sel],
        [NSValue valueWithPointer:(void *)imp]];
    @synchronized ([UITabBarController class]) {
        if (!LCUpdaterSelectionImpsInProgress) {
            LCUpdaterSelectionImpsInProgress = [NSMutableArray array];
        }
        [LCUpdaterSelectionImpsInProgress addObject:entry];
    }
    @try { call(imp); } @finally {
        @synchronized ([UITabBarController class]) {
            [LCUpdaterSelectionImpsInProgress removeObject:entry];
        }
    }
}
static BOOL LCUpdaterSelectionGuardActive(void) {
    return atomic_load_explicit(&LCUpdaterNativeTabSwizzleActive,
                                memory_order_relaxed) &&
        [NSThread isMainThread];
}
static void LCUpdaterSwizzledSetSelectedTab(id self, SEL _cmd, id tab) {
    id guarded = tab;
    if (LCUpdaterSelectionGuardActive()) {
        @try {
            guarded = [[LCUpdaterUI sharedUI] guardedSelectedTab:tab
                forHost:(UITabBarController *)self];
        } @catch (__unused NSException *exception) { guarded = tab; }
    }
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetSelectedTab);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetSelectedTabImp)imp)(self, _cmd, guarded);
    });
}
static void LCUpdaterSwizzledSetSelectedIndex(id self, SEL _cmd,
                                              NSUInteger index) {
    NSUInteger guarded = index;
    if (LCUpdaterSelectionGuardActive()) {
        @try {
            guarded = [[LCUpdaterUI sharedUI] guardedSelectedIndex:index
                forHost:(UITabBarController *)self];
        } @catch (__unused NSException *exception) { guarded = index; }
    }
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetSelectedIndex);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetSelectedIndexImp)imp)(self, _cmd, guarded);
    });
}
static void LCUpdaterSwizzledSetSelectedViewController(id self, SEL _cmd,
                                                       id controller) {
    id guarded = controller;
    if (LCUpdaterSelectionGuardActive()) {
        @try {
            guarded = [[LCUpdaterUI sharedUI]
                guardedSelectedViewController:controller
                forHost:(UITabBarController *)self];
        } @catch (__unused NSException *exception) { guarded = controller; }
    }
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetSelectedViewController);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetSelectedTabImp)imp)(self, _cmd, guarded);
    });
}
/// Hook selection setters on the actual host class chain when
/// a subclass overrides them (base swizzle bypassed). Logs the
/// host class + overridden selectors once per class so device
/// diagnostics show whether SwiftUI's controller overrides.
static void LCUpdaterInstallSelectionGuardForHostClass(Class hostClass) {
    if (!hostClass ||
        ![hostClass isSubclassOfClass:[UITabBarController class]]) {
        return;
    }
    static NSMutableSet<NSValue *> *loggedClasses;
    @synchronized ([UITabBarController class]) {
        if (!loggedClasses) { loggedClasses = [NSMutableSet set]; }
        NSValue *hostKey = [NSValue valueWithPointer:(void *)hostClass];
        if ([loggedClasses containsObject:hostKey]) {
            return; // already logged + hooked (sync ticks at 0.15s)
        }
        {
            [loggedClasses addObject:hostKey];
            NSMutableArray<NSString *> *overrides = [NSMutableArray array];
            NSMutableArray<NSString *> *setTabsOverrides =
                [NSMutableArray array];
            for (Class cls = hostClass;
                 cls && cls != [UITabBarController class];
                 cls = class_getSuperclass(cls)) {
                unsigned int count = 0;
                Method *methods = class_copyMethodList(cls, &count);
                for (unsigned int i = 0; i < count; i++) {
                    NSString *name = NSStringFromSelector(
                        method_getName(methods[i]));
                    if ([name isEqualToString:@"setSelectedTab:"] ||
                        [name isEqualToString:@"setSelectedIndex:"] ||
                        [name isEqualToString:@"setSelectedViewController:"] ||
                        [name isEqualToString:@"setTabs:"] ||
                        [name isEqualToString:@"setTabs:animated:"]) {
                        NSString *entry = [NSString stringWithFormat:
                            @"%@.%@", NSStringFromClass(cls), name];
                        [overrides addObject:entry];
                        if ([name hasPrefix:@"setTabs:"]) {
                            [setTabsOverrides addObject:entry];
                        }
                    }
                }
                free(methods);
            }
            // IMP-owning class per selector: diagnostics show
            // whether setTabs:/selection setters live on the
            // SwiftUI subclass (base swizzle bypassed) or base.
            LCUpdaterLog(@"Native tab host class %@ selection overrides: %@",
                NSStringFromClass(hostClass),
                overrides.count ? [overrides componentsJoinedByString:@", "]
                                : @"none");
            LCUpdaterLog(@"Native tab setTabs IMP class: %@",
                setTabsOverrides.count
                    ? [setTabsOverrides componentsJoinedByString:@", "]
                    : @"UITabBarController (base)");
        }
    }
    struct { SEL sel; IMP swizzled; } hooks[] = {
        { NSSelectorFromString(@"setSelectedTab:"),
          (IMP)LCUpdaterSwizzledSetSelectedTab },
        { @selector(setSelectedIndex:),
          (IMP)LCUpdaterSwizzledSetSelectedIndex },
        { @selector(setSelectedViewController:),
          (IMP)LCUpdaterSwizzledSetSelectedViewController },
        { NSSelectorFromString(@"setTabs:"),
          (IMP)LCUpdaterSwizzledSetTabs },
        { NSSelectorFromString(@"setTabs:animated:"),
          (IMP)LCUpdaterSwizzledSetTabsAnimated },
    };
    for (Class cls = hostClass;
         cls && cls != [UITabBarController class];
         cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            SEL sel = method_getName(methods[i]);
            for (unsigned int h = 0;
                 h < sizeof(hooks) / sizeof(hooks[0]); h++) {
                if (sel != hooks[h].sel) { continue; }
                IMP current = method_getImplementation(methods[i]);
                if (current == hooks[h].swizzled) { continue; }
                LCUpdaterRegisterSelectionOrigImp(cls, sel, current);
                method_setImplementation(methods[i], hooks[h].swizzled);
            }
        }
        free(methods);
    }
}

static void LCUpdaterInstallNativeTabSwizzle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method plain = class_getInstanceMethod(
            [UITabBarController class], @selector(setViewControllers:));
        Method animated = class_getInstanceMethod(
            [UITabBarController class],
            @selector(setViewControllers:animated:));
        if (plain) {
            LCUpdaterOrigSetViewControllers =
                (LCUpdaterSetViewControllersImp)method_getImplementation(plain);
            method_setImplementation(
                plain, (IMP)LCUpdaterSwizzledSetViewControllers);
        }
        if (animated) {
            LCUpdaterOrigSetViewControllersAnimated =
                (LCUpdaterSetViewControllersAnimatedImp)
                    method_getImplementation(animated);
            method_setImplementation(
                animated, (IMP)LCUpdaterSwizzledSetViewControllersAnimated);
        }
        // Base swizzle + per-subclass hooks (installed with
        // the selection guard): a subclass overriding setTabs:
        // without calling super otherwise rebuilds the host
        // tabs with ours=0 and augmentation never runs.
        Method tabsPlain = class_getInstanceMethod(
            [UITabBarController class],
            NSSelectorFromString(@"setTabs:"));
        Method tabsAnimated = class_getInstanceMethod(
            [UITabBarController class],
            NSSelectorFromString(@"setTabs:animated:"));
        if (tabsPlain) {
            LCUpdaterOrigSetTabs =
                (LCUpdaterSetViewControllersImp)
                    method_getImplementation(tabsPlain);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                NSSelectorFromString(@"setTabs:"),
                (IMP)LCUpdaterOrigSetTabs);
            method_setImplementation(
                tabsPlain, (IMP)LCUpdaterSwizzledSetTabs);
        }
        if (tabsAnimated) {
            LCUpdaterOrigSetTabsAnimated =
                (LCUpdaterSetViewControllersAnimatedImp)
                    method_getImplementation(tabsAnimated);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                NSSelectorFromString(@"setTabs:animated:"),
                (IMP)LCUpdaterOrigSetTabsAnimated);
            method_setImplementation(
                tabsAnimated, (IMP)LCUpdaterSwizzledSetTabsAnimated);
        }
        Method selTab = class_getInstanceMethod(
            [UITabBarController class],
            NSSelectorFromString(@"setSelectedTab:"));
        if (selTab) {
            LCUpdaterOrigSetSelectedTab =
                (LCUpdaterSetSelectedTabImp)
                    method_getImplementation(selTab);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                NSSelectorFromString(@"setSelectedTab:"),
                (IMP)LCUpdaterOrigSetSelectedTab);
            method_setImplementation(
                selTab, (IMP)LCUpdaterSwizzledSetSelectedTab);
        }
        Method selIndex = class_getInstanceMethod(
            [UITabBarController class], @selector(setSelectedIndex:));
        if (selIndex) {
            LCUpdaterOrigSetSelectedIndex =
                (LCUpdaterSetSelectedIndexImp)
                    method_getImplementation(selIndex);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class], @selector(setSelectedIndex:),
                (IMP)LCUpdaterOrigSetSelectedIndex);
            method_setImplementation(
                selIndex, (IMP)LCUpdaterSwizzledSetSelectedIndex);
        }
        Method selVC = class_getInstanceMethod(
            [UITabBarController class],
            @selector(setSelectedViewController:));
        if (selVC) {
            LCUpdaterOrigSetSelectedViewController =
                (LCUpdaterSetSelectedTabImp)
                    method_getImplementation(selVC);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                @selector(setSelectedViewController:),
                (IMP)LCUpdaterOrigSetSelectedViewController);
            method_setImplementation(
                selVC, (IMP)LCUpdaterSwizzledSetSelectedViewController);
        }
    });
}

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
        [[NSNotificationCenter defaultCenter] addObserver:instance
            selector:@selector(applicationDidEnterBackground)
                name:UIApplicationDidEnterBackgroundNotification
              object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:instance
            selector:@selector(applicationWillEnterForeground)
                name:UIApplicationWillEnterForegroundNotification
              object:nil];
        // Scene lifecycle fires before the app-level foreground
        // notification; SwiftUI can reset host selection in
        // sceneWillEnterForeground, before an app-only guard
        // window opens. Arm/record at scene level too.
        [[NSNotificationCenter defaultCenter] addObserver:instance
            selector:@selector(applicationWillEnterForeground)
                name:UISceneWillEnterForegroundNotification
              object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:instance
            selector:@selector(applicationDidEnterBackground)
                name:UISceneDidEnterBackgroundNotification
              object:nil];
        // A recorded release alias (#32) changes snapshot
        // classification: refresh badge + snapshot at once so
        // the detail stops showing "Update available" for the
        // release just installed, instead of waiting for an
        // unrelated refresh.
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(installedReleaseAliasDidChange)
                                                     name:LCUpdaterInstalledReleaseAliasDidChangeNotification
                                                   object:nil];
    });
    return instance;
}

- (void)selfUpdateDidChange {
    [self updateBadgeLabel];
}

/// Alias recorded/cleared on the download-manager queue:
/// reclassify from caches (installed rescan, no network) and
/// broadcast, coalescing bursts into one trailing refresh.
- (void)installedReleaseAliasDidChange {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installedReleaseAliasDidChange];
        });
        return;
    }
    if (_aliasSnapshotRefreshInFlight) {
        _aliasSnapshotRefreshPending = YES;
        return;
    }
    _aliasSnapshotRefreshInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        refreshCacheOnlyWithCompletion:
            ^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUI *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf->_aliasSnapshotRefreshInFlight = NO;
        [strongSelf updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:
                LCUpdaterSnapshotDidRefreshNotification
                          object:snapshot];
        if (strongSelf->_aliasSnapshotRefreshPending) {
            strongSelf->_aliasSnapshotRefreshPending = NO;
            [strongSelf installedReleaseAliasDidChange];
        }
    }];
}

- (void)noteInstallHandoff {
    [self noteInstallHandoffForBundleIdentifier:nil
                                  targetVersion:nil
                             targetBuildVersion:nil];
}

- (void)noteInstallHandoffForBundleIdentifier:(NSString *)bundleIdentifier
                                targetVersion:(NSString *)targetVersion
                           targetBuildVersion:(NSString *)targetBuildVersion {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                         targetVersion:targetVersion
                                    targetBuildVersion:targetBuildVersion];
        });
        return;
    }
    // LiveContainer's install flow owns the host UI now; do not
    // pull the selection back to the native tab during handoff.
    _nativeSelectionDesired = NO;
    _nativeTabTapTime = 0;
    // Embedded overlay likewise closes so the host install UI
    // is what the user sees (dock returns on the next tick).
    [self closeEmbeddedNativeTab];
    if (_sourcesOverlayAttached) {
        // Overlay stays attached under the Sources page, but
        // selection moves off Sources so the host install UI
        // is what the user sees.
        [self selectHostTabAwayFromSources];
    }
    // Archived-IPAs carry the archive version string "8.0.60 (123)";
    // split it back into version + build for the landed check.
    if (!targetBuildVersion.length && [targetVersion hasSuffix:@")"]) {
        NSRange open = [targetVersion rangeOfString:@" (" options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *build = [targetVersion substringWithRange:
                NSMakeRange(open.location + 2,
                            targetVersion.length - open.location - 3)];
            if (build.length) {
                targetBuildVersion = build;
                targetVersion = [targetVersion substringToIndex:open.location];
            }
        }
    }
    // Returning from LiveContainer's in-process install flow does not
    // reliably fire DidBecomeActive (confirmed on device), so poll:
    // cache-only rescans every 4s for up to ~3min until the installed
    // version matches the target, or the update count changes.
    _badgePollGeneration++;
    _badgeRefreshPending = YES;
    _badgePollTargetBundleIdentifier = bundleIdentifier.length ? bundleIdentifier : nil;
    _badgePollTargetVersion = targetVersion.length ? targetVersion : nil;
    _badgePollTargetBuildVersion = targetBuildVersion.length ? targetBuildVersion : nil;
    _preHandoffBadgeCount = _badgeCount;
    _badgePollDeadline = [NSDate timeIntervalSinceReferenceDate] + 180.0;
    [self stopBadgePollTimer];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:4.0 repeats:YES block:^(__unused NSTimer *t) {
        [weakSelf badgePollTick];
    }];
    timer.tolerance = 0.5;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    _badgePollTimer = timer;
}

- (void)stopBadgePollTimer {
    [_badgePollTimer invalidate];
    _badgePollTimer = nil;
    _badgePollInFlight = NO;
}

/// Ends the poll: bumps the generation so any tick completion still in
/// flight is ignored instead of acting on a superseded handoff.
- (void)finishBadgePoll {
    _badgePollGeneration++;
    _badgeRefreshPending = NO;
    _badgePollTargetBundleIdentifier = nil;
    _badgePollTargetVersion = nil;
    _badgePollTargetBuildVersion = nil;
    [self stopBadgePollTimer];
}

- (BOOL)badgePollTargetLandedInSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (!_badgePollTargetBundleIdentifier.length ||
        !_badgePollTargetVersion.length) {
        return NO;
    }
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if ([app.bundleIdentifier caseInsensitiveCompare:
                _badgePollTargetBundleIdentifier] == NSOrderedSame) {
            return LCUpdaterVersionMatchesInstalled(_badgePollTargetVersion,
                                                    _badgePollTargetBuildVersion,
                                                    app.version,
                                                    app.buildVersion);
        }
    }
    return NO;
}

- (void)badgePollTick {
    if (!_badgeRefreshPending) {
        [self stopBadgePollTimer];
        return;
    }
    if ([NSDate timeIntervalSinceReferenceDate] > _badgePollDeadline) {
        // One final (full) refresh before stopping, so an install that
        // landed just past the deadline still clears the badge.
        [self finishBadgePoll];
        [self refreshBadgeAfterInstall];
        return;
    }
    if (_badgePollInFlight) {
        return;
    }
    _badgePollInFlight = YES;
    NSUInteger generation = _badgePollGeneration;
    __weak typeof(self) weakSelf = self;
    // Cache-only refresh: installed apps are rescanned, source data
    // comes from cache/previous snapshot — no network per tick,
    // whatever the TTL (0 included) or previous source errors.
    [[LCUpdaterService sharedService] refreshCacheOnlyWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUI *strongSelf = weakSelf;
        if (!strongSelf || generation != strongSelf->_badgePollGeneration ||
            !strongSelf->_badgeRefreshPending) {
            return; // superseded handoff; do not touch its state
        }
        strongSelf->_badgePollInFlight = NO;
        [strongSelf updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        if ([strongSelf badgePollTargetLandedInSnapshot:snapshot] ||
            snapshot.updateCount != strongSelf->_preHandoffBadgeCount) {
            [strongSelf finishBadgePoll];
            // Full forced pass once the install landed (tweak + plugin).
            [strongSelf refreshBadgeAfterInstall];
        }
    }];
}

static NSString * const kLCUpdaterWasSelectedKey =
    @"LCAppUpdaterNativeTabWasSelectedAtBackground";
static NSString * const kLCUpdaterWasSelectedAtKey =
    @"LCAppUpdaterNativeTabWasSelectedAt";
- (void)persistWasSelectedAtBackground:(BOOL)selected {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:selected forKey:kLCUpdaterWasSelectedKey];
    [defaults setDouble:selected
        ? [NSDate timeIntervalSinceReferenceDate] : 0
                 forKey:kLCUpdaterWasSelectedAtKey];
}
- (BOOL)restorePersistedWasSelected {
    if (_nativeWasSelectedAtBackground) { return YES; }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSTimeInterval at = [defaults doubleForKey:kLCUpdaterWasSelectedAtKey];
    BOOL selected = [defaults boolForKey:kLCUpdaterWasSelectedKey] &&
        at > 0 &&
        [NSDate timeIntervalSinceReferenceDate] - at < 7 * 24 * 3600;
    if (selected) { _nativeWasSelectedAtBackground = YES; }
    return selected;
}
- (id)logAugmentedNil:(NSString *)reason {
    static NSTimeInterval lastLog = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastLog >= 1.0) {
        lastLog = now;
        LCUpdaterLog(@"Native tab augmented nil: %@", reason);
    }
    return nil;
}
- (void)applicationDidBecomeActive {
    if ([self sourcesOverlayMode]) {
        // Overlay: the host owns selection; no guard to arm.
        // Just re-attach promptly if the host rebuilt its
        // Sources page while backgrounded.
        _lastOverlayFullSync = 0;
        [self updateOverlayVisibility];
        if (_badgeRefreshPending) {
            [self badgePollTick];
        }
        return;
    }
    // Last foreground stage: re-arm (extends the window past
    // activation) then clear the background record so a later
    // DidBecomeActive without a backgrounding (notification
    // shade, app-switcher peek) never re-arms the guard.
    if ([self restorePersistedWasSelected]) {
        [self armNativeForegroundGuard];
        _nativeWasSelectedAtBackground = NO;
        [self persistWasSelectedAtBackground:NO];
    }
    if (_badgeRefreshPending) {
        [self badgePollTick];
    }
}
- (void)armNativeForegroundGuard {
    if ([self sourcesOverlayMode]) {
        return; // overlay: no selection guard, ever
    }
    UITabBarController *host = [self actualNativeTabHost];
    if (host) {
        LCUpdaterInstallNativeTabSwizzle();
        LCUpdaterInstallSelectionGuardForHostClass([host class]);
    }
    // Guard window: redirect SwiftUI's selection reset to our
    // tab synchronously in the setter, before any flash frame.
    // Continuous for 1s (multiple writes); a real user tap on
    // another segment cancels (tap observer).
    // Armed is independent of nativeWasSelectedAtBackground:
    // DidBecomeActive clears the background record right after
    // re-arming, and the guard must survive that (beta.16
    // self-defeat: guard required the cleared flag).
    _nativeForegroundGuardArmed = YES;
    _nativeForegroundGuardUntil =
        [NSDate timeIntervalSinceReferenceDate] + 1.0;
    _nativeSelectionDesired = YES;
    _nativeTabTapTime = [NSDate timeIntervalSinceReferenceDate];
    [self syncNativeTab];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self syncNativeTab];
    });
}

/// Sheet presented from inside the native Update tab (download
/// card, confirm, Add Source — all present from the native
/// container since beta.15). The user is inside Update, so
/// selection protection must stay: clearing it let a SwiftUI
/// rebuild drop the background to the host Apps page.
- (BOOL)internalNativeSheetUp {
    if (!_nativeTabContainer) { return NO; }
    // Recursive: a sheet presented from any descendant (nav stack
    // page, embedded child) is internal. The old 2-level scan
    // misjudged deeper presenters as external modals and cleared
    // selection protection under our own sheet.
    NSMutableArray<UIViewController *> *stack =
        [NSMutableArray arrayWithObject:_nativeTabContainer];
    if (_nativeTabContainer.pluginTabs) {
        [stack addObject:_nativeTabContainer.pluginTabs];
    }
    NSMutableSet<NSValue *> *seen = [NSMutableSet set];
    NSUInteger visited = 0;
    while (stack.count && visited < 512) {
        UIViewController *vc = stack.lastObject;
        [stack removeLastObject];
        NSValue *key = [NSValue valueWithPointer:(void *)vc];
        if ([seen containsObject:key]) { continue; }
        [seen addObject:key];
        visited++;
        if (vc.presentedViewController) { return YES; }
        [stack addObjectsFromArray:vc.childViewControllers];
    }
    return NO;
}

/// Modal that owns the host UI from outside the native tab:
/// the floating-entry modal manager, or a sheet the host
/// itself presents (not our internal sheet hoisted to the
/// host). Only this clears selection protection.
- (BOOL)externalModalUpForHost:(UITabBarController *)host {
    if (_modalTabController &&
        _modalTabController.presentingViewController) {
        return YES;
    }
    if (host.presentedViewController &&
        ![self internalNativeSheetUp]) {
        return YES;
    }
    return NO;
}

- (BOOL)nativeForegroundGuardActiveForHost:(UITabBarController *)host {
    return _nativeForegroundGuardArmed && host &&
        !atomic_load_explicit(&LCUpdaterSourcesOverlayActiveFlag,
                              memory_order_relaxed) &&
        [NSDate timeIntervalSinceReferenceDate] <
            _nativeForegroundGuardUntil &&
        host == [self actualNativeTabHost] &&
        ![self externalModalUpForHost:host];
}
- (id)guardedSelectedTab:(id)tab forHost:(UITabBarController *)host {
    if (![self nativeForegroundGuardActiveForHost:host]) { return tab; }
    id ours = [self ourNativeUITabInTabs:[self nativeTabsOfHost:host]];
    if (ours && ours != tab) {
        // Continuous for the whole window: SwiftUI/UIKit can
        // write selection twice (setSelectedIndex: then
        // setSelectedTab:); one-shot let the second write land
        // on Apps. A real user tap clears the guard (tap
        // observer), so taps are never redirected.
        return ours;
    }
    return tab;
}
- (NSUInteger)guardedSelectedIndex:(NSUInteger)index
                           forHost:(UITabBarController *)host {
    if (![self nativeForegroundGuardActiveForHost:host]) { return index; }
    NSArray *hostTabs = [self nativeTabsOfHost:host];
    id ours = [self ourNativeUITabInTabs:hostTabs];
    NSUInteger oursIndex = ours ? [hostTabs indexOfObject:ours]
                                : NSNotFound;
    if (oursIndex != NSNotFound) {
        return oursIndex;
    }
    NSUInteger vcIndex = _nativeTabContainer
        ? [host.viewControllers indexOfObject:_nativeTabContainer]
        : NSNotFound;
    return vcIndex != NSNotFound ? vcIndex : index;
}
- (UIViewController *)guardedSelectedViewController:
    (UIViewController *)controller
    forHost:(UITabBarController *)host {
    if (![self nativeForegroundGuardActiveForHost:host] ||
        !_nativeTabContainer ||
        ![host.viewControllers containsObject:_nativeTabContainer]) {
        return controller;
    }
    return _nativeTabContainer;
}
- (void)applicationDidEnterBackground {
    _nativeForegroundGuardArmed = NO;
    _nativeForegroundGuardUntil = 0;
    if ([self sourcesOverlayMode]) {
        // Overlay selection is the host's own state; never
        // persist a was-selected record the guard could use
        // after a later mode switch.
        _nativeWasSelectedAtBackground = NO;
        [self persistWasSelectedAtBackground:NO];
        return;
    }
    UITabBarController *host = [self actualNativeTabHost];
    id ours = host ? [self ourNativeUITabInTabs:
        [self nativeTabsOfHost:host]] : nil;
    _nativeWasSelectedAtBackground = host &&
        ((ours && [self selectedNativeTabOfHost:host] == ours) ||
         (_nativeTabContainer &&
          host.selectedViewController == _nativeTabContainer));
    // Persist: process may be killed in background; cold
    // relaunch must still restore Update selection.
    [self persistWasSelectedAtBackground:
        _nativeWasSelectedAtBackground];
}
- (void)applicationWillEnterForeground {
    if ([self sourcesOverlayMode]) {
        _lastOverlayFullSync = 0;
        [self updateOverlayVisibility];
        return;
    }
    if (![self restorePersistedWasSelected]) { return; }
    [self armNativeForegroundGuard];
}

- (void)dealloc {
    [_badgePollTimer invalidate];
    [_visibilityTimer invalidate];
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

#pragma mark - Optional native tab

static NSString * const kLCUpdaterNativeTabIdentifier =
    @"com.lcappupdater.nativeTab";

/// [UITab] of a host, or nil when the iOS 18+ tabs API is
/// unavailable on this system / controller. Never forces view
/// loading.
- (NSArray *)nativeTabsOfHost:(UITabBarController *)host {
    if (!host || !NSClassFromString(@"UITab")) {
        return nil;
    }
    SEL sel = NSSelectorFromString(@"tabs");
    if (![host respondsToSelector:sel]) {
        return nil;
    }
    id tabs = ((id (*)(id, SEL))objc_msgSend)(host, sel);
    return [tabs isKindOfClass:[NSArray class]] ? tabs : nil;
}

- (NSString *)nativeTabIdentifierOfTab:(id)tab {
    SEL sel = NSSelectorFromString(@"identifier");
    if (!tab || ![tab respondsToSelector:sel]) {
        return nil;
    }
    id identifier = ((id (*)(id, SEL))objc_msgSend)(tab, sel);
    return [identifier isKindOfClass:[NSString class]]
        ? identifier : nil;
}

- (NSString *)nativeTabTitleOfTab:(id)tab {
    SEL sel = NSSelectorFromString(@"title");
    if (!tab || ![tab respondsToSelector:sel]) {
        return nil;
    }
    id title = ((id (*)(id, SEL))objc_msgSend)(tab, sel);
    return [title isKindOfClass:[NSString class]] ? title : nil;
}

/// Our UITab inside `tabs`, matched by identifier (survives
/// host rebuilds that copy tabs) or object identity.
- (id)ourNativeUITabInTabs:(NSArray *)tabs {
    for (id tab in tabs ?: @[]) {
        if (tab == _nativeUITab ||
            [[self nativeTabIdentifierOfTab:tab]
                isEqualToString:kLCUpdaterNativeTabIdentifier]) {
            return tab;
        }
    }
    return nil;
}

- (BOOL)nativeUITabPresentInHost:(UITabBarController *)host {
    return host &&
        [self ourNativeUITabInTabs:[self nativeTabsOfHost:host]] != nil;
}


/// Replace Sources Tab wanted right now (experiment on, Native
/// Tab on, not latched ineffective after a failed attempt).
- (BOOL)replaceSourcesWanted {
    return LCUpdaterNativeTabEnabled() &&
        LCUpdaterReplaceSourcesTabEnabled() &&
        !_replaceSourcesIneffective;
}

- (BOOL)isSourcesNativeTabTitle:(NSString *)title {
    return LCUpdaterNativeTabTitleIsSources(title) ||
        LCUpdaterNativeTabTitleIsSources(
            [self canonicalNativeHostTitle:title]) ||
        LCUpdaterHostTitleIsSources(title);
}

- (BOOL)isTweaksNativeTabTitle:(NSString *)title {
    return LCUpdaterNativeTabTitleIsTweaks(title) ||
        LCUpdaterNativeTabTitleIsTweaks(
            [self canonicalNativeHostTitle:title]) ||
        LCUpdaterHostTitleIsTweaks(title);
}

/// Canonical title list for index lookup: Sources / Tweaks
/// normalized to their canonical names (any host language),
/// everything else passed through.
- (NSArray<NSString *> *)canonicalTitlesForNativeTabs:(NSArray *)tabs {
    NSMutableArray<NSString *> *canonical = [NSMutableArray array];
    for (id tab in tabs ?: @[]) {
        NSString *title = [self nativeTabTitleOfTab:tab];
        [canonical addObject:
            [self isSourcesNativeTabTitle:title] ? @"Sources"
            : [self isTweaksNativeTabTitle:title] ? @"Tweaks"
            : (title ?: @"")];
    }
    return canonical;
}

- (NSUInteger)sourcesIndexInNativeTabs:(NSArray *)tabs {
    return LCUpdaterReplaceSourcesTabIndex(
        [self canonicalTitlesForNativeTabs:tabs]);
}

- (NSUInteger)tweaksIndexInNativeTabs:(NSArray *)tabs {
    return LCUpdaterReplaceSourcesTweaksTabIndex(
        [self canonicalTitlesForNativeTabs:tabs]);
}

- (BOOL)isHostController:(UIViewController *)controller
         matchingTitle:(BOOL (^)(NSString *))matches {
    if (!controller ||
        [controller isKindOfClass:
            [LCUpdaterNativeTabViewController class]]) {
        return NO;
    }
    for (NSString *title in @[controller.tabBarItem.title ?: @"",
                              controller.navigationItem.title ?: @"",
                              controller.title ?: @""]) {
        if (matches(title)) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)isSourcesHostController:(UIViewController *)controller {
    return [self isHostController:controller matchingTitle:^BOOL(NSString *title) {
        return [self isSourcesNativeTabTitle:title];
    }];
}

- (BOOL)isTweaksHostController:(UIViewController *)controller {
    return [self isHostController:controller matchingTitle:^BOOL(NSString *title) {
        return [self isTweaksNativeTabTitle:title];
    }];
}

- (NSUInteger)sourcesIndexInControllers:
    (NSArray<UIViewController *> *)controllers {
    for (NSUInteger i = 0; i < controllers.count; i++) {
        if ([self isSourcesHostController:controllers[i]]) {
            return i;
        }
    }
    return NSNotFound;
}

- (NSUInteger)tweaksIndexInControllers:
    (NSArray<UIViewController *> *)controllers {
    for (NSUInteger i = 0; i < controllers.count; i++) {
        if ([self isTweaksHostController:controllers[i]]) {
            return i;
        }
    }
    return NSNotFound;
}

#pragma mark - Replaced host tab cache

- (LCUpdaterReplacedHostTab *)replacedHostTabOfKind:
    (LCUpdaterReplacedHostTabKind)kind {
    for (LCUpdaterReplacedHostTab *entry in _replacedHostTabs ?: @[]) {
        if (entry.kind == kind) {
            return entry;
        }
    }
    return nil;
}

/// Retain (or refresh) one filtered-out host tab. A host
/// rebuild supplies fresh tab objects, so an existing entry
/// of the same kind is updated in place, never duplicated.
- (void)cacheReplacedHostTabOfKind:(LCUpdaterReplacedHostTabKind)kind
                             uiTab:(id)uiTab
                        controller:(UIViewController *)controller
                             index:(NSUInteger)index {
    if (!_replacedHostTabs) {
        _replacedHostTabs = [NSMutableArray array];
    }
    LCUpdaterReplacedHostTab *entry =
        [self replacedHostTabOfKind:kind];
    if (!entry) {
        entry = [[LCUpdaterReplacedHostTab alloc] init];
        entry.kind = kind;
        [_replacedHostTabs addObject:entry];
    }
    entry.uiTab = uiTab;
    entry.controller = controller;
    entry.index = (NSInteger)index;
}

/// Whether any cached tab is still missing from `tabs`
/// (restore owed). Kind-based, not identity: a host rebuild
/// may have re-added its own fresh Sources/Tweaks object.
- (BOOL)replacedHostTabsOwedInNativeTabs:(NSArray *)tabs {
    for (LCUpdaterReplacedHostTab *entry in _replacedHostTabs ?: @[]) {
        if (!entry.uiTab) {
            continue;
        }
        NSUInteger found = entry.kind ==
                LCUpdaterReplacedHostTabKindSources
            ? [self sourcesIndexInNativeTabs:tabs]
            : [self tweaksIndexInNativeTabs:tabs];
        if (found == NSNotFound) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)replacedHostTabsOwedInControllers:
    (NSArray<UIViewController *> *)controllers {
    for (LCUpdaterReplacedHostTab *entry in _replacedHostTabs ?: @[]) {
        if (!entry.controller) {
            continue;
        }
        NSUInteger found = entry.kind ==
                LCUpdaterReplacedHostTabKindSources
            ? [self sourcesIndexInControllers:controllers]
            : [self tweaksIndexInControllers:controllers];
        if (found == NSNotFound) {
            return YES;
        }
    }
    return NO;
}

/// `tabs` plus every cached UITab whose kind is absent,
/// reinserted at its original index (ascending, so earlier
/// insertions do not shift later slots). Caller appends our
/// tab afterwards when it should stay (Native Tab mode /
/// fallback) or not (teardown).
- (NSMutableArray *)nativeTabsByRestoringReplaced:(NSArray *)tabs {
    NSMutableArray *restored =
        [tabs mutableCopy] ?: [NSMutableArray array];
    NSArray<LCUpdaterReplacedHostTab *> *entries =
        [_replacedHostTabs sortedArrayUsingComparator:
            ^NSComparisonResult(LCUpdaterReplacedHostTab *a,
                                LCUpdaterReplacedHostTab *b) {
                return a.index < b.index ? NSOrderedAscending
                    : a.index > b.index ? NSOrderedDescending
                    : NSOrderedSame;
            }] ?: @[];
    for (LCUpdaterReplacedHostTab *entry in entries) {
        if (!entry.uiTab) {
            continue;
        }
        NSUInteger found = entry.kind ==
                LCUpdaterReplacedHostTabKindSources
            ? [self sourcesIndexInNativeTabs:restored]
            : [self tweaksIndexInNativeTabs:restored];
        if (found != NSNotFound) {
            continue;
        }
        NSUInteger at = entry.index < 0 ? 0
            : MIN((NSUInteger)entry.index, restored.count);
        [restored insertObject:entry.uiTab atIndex:at];
    }
    return restored;
}

/// View-controller twin of nativeTabsByRestoringReplaced:.
- (NSMutableArray<UIViewController *> *)
    controllersByRestoringReplaced:
        (NSArray<UIViewController *> *)controllers {
    NSMutableArray<UIViewController *> *restored =
        [controllers mutableCopy] ?: [NSMutableArray array];
    NSArray<LCUpdaterReplacedHostTab *> *entries =
        [_replacedHostTabs sortedArrayUsingComparator:
            ^NSComparisonResult(LCUpdaterReplacedHostTab *a,
                                LCUpdaterReplacedHostTab *b) {
                return a.index < b.index ? NSOrderedAscending
                    : a.index > b.index ? NSOrderedDescending
                    : NSOrderedSame;
            }] ?: @[];
    for (LCUpdaterReplacedHostTab *entry in entries) {
        if (!entry.controller) {
            continue;
        }
        NSUInteger found = entry.kind ==
                LCUpdaterReplacedHostTabKindSources
            ? [self sourcesIndexInControllers:restored]
            : [self tweaksIndexInControllers:restored];
        if (found != NSNotFound) {
            continue;
        }
        NSUInteger at = entry.index < 0 ? 0
            : MIN((NSUInteger)entry.index, restored.count);
        [restored insertObject:entry.controller atIndex:at];
    }
    return restored;
}

/// Drop cache entries whose kind is present again in the
/// installed list (restore readback). Entries still absent
/// stay cached so a later tick / teardown retries instead
/// of leaving Sources or Tweaks permanently missing.
- (void)pruneReplacedHostTabsPresentInNativeTabs:(NSArray *)tabs {
    NSMutableArray<LCUpdaterReplacedHostTab *> *kept =
        [NSMutableArray array];
    for (LCUpdaterReplacedHostTab *entry in _replacedHostTabs ?: @[]) {
        if (!entry.uiTab) {
            [kept addObject:entry];
            continue;
        }
        NSUInteger found = entry.kind ==
                LCUpdaterReplacedHostTabKindSources
            ? [self sourcesIndexInNativeTabs:tabs]
            : [self tweaksIndexInNativeTabs:tabs];
        if (found == NSNotFound) {
            [kept addObject:entry];
        }
    }
    _replacedHostTabs = kept.count ? kept : nil;
    if (!_replacedHostTabs) {
        _replaceSourcesApplied = NO;
    }
}

- (void)pruneReplacedHostTabsPresentInControllers:
    (NSArray<UIViewController *> *)controllers {
    NSMutableArray<LCUpdaterReplacedHostTab *> *kept =
        [NSMutableArray array];
    for (LCUpdaterReplacedHostTab *entry in _replacedHostTabs ?: @[]) {
        if (!entry.controller) {
            [kept addObject:entry];
            continue;
        }
        NSUInteger found = entry.kind ==
                LCUpdaterReplacedHostTabKindSources
            ? [self sourcesIndexInControllers:controllers]
            : [self tweaksIndexInControllers:controllers];
        if (found == NSNotFound) {
            [kept addObject:entry];
        }
    }
    _replacedHostTabs = kept.count ? kept : nil;
    if (!_replacedHostTabs) {
        _replaceSourcesApplied = NO;
    }
}

/// Build the [UITab] list to install. Replace Sources mode:
/// our tab takes the Sources slot and the host Tweaks tab
/// is filtered out too (Update / Apps / Settings), both
/// retained in the replaced-tab cache. The transform is
/// atomic — it needs both tabs identifiable, present in
/// `incoming` or already cached from an earlier apply (a
/// partial host rebuild that re-added only one of them is
/// completed from the cache); otherwise our tab is simply
/// appended and any cached entries whose kind is back in
/// the list are pruned. `incoming` may already contain our
/// tab (mode reconcile); it is moved. Selection sitting on
/// a filtered-out Sources/Tweaks tab stamps desire so sync
/// lands the user on Update instead of a vanished tab.
- (NSArray *)nativeTabsByInstallingOurTab:(id)ourTab
                               intoTabs:(NSArray *)incoming
                                forHost:(UITabBarController *)host {
    NSMutableArray *tabs = [incoming mutableCopy] ?: [NSMutableArray array];
    id existing = [self ourNativeUITabInTabs:tabs];
    if (existing) {
        [tabs removeObject:existing];
    }
    NSUInteger sourcesIndex = [self sourcesIndexInNativeTabs:tabs];
    NSUInteger tweaksIndex = [self tweaksIndexInNativeTabs:tabs];
    if (tweaksIndex == sourcesIndex) {
        // One tab matching both titles is not two tabs:
        // never remove the same index twice. Unidentifiable
        // Tweaks -> no transform, plain append + fallback.
        tweaksIndex = NSNotFound;
    }
    LCUpdaterReplacedHostTab *cachedSources =
        [self replacedHostTabOfKind:LCUpdaterReplacedHostTabKindSources];
    LCUpdaterReplacedHostTab *cachedTweaks =
        [self replacedHostTabOfKind:LCUpdaterReplacedHostTabKindTweaks];
    BOOL sourcesKnown = sourcesIndex != NSNotFound ||
        cachedSources.uiTab != nil;
    BOOL tweaksKnown = tweaksIndex != NSNotFound ||
        cachedTweaks.uiTab != nil;
    // Cached slot validation: stale/out-of-range or colliding
    // cached indices must not drive the transform.
    if (sourcesIndex == NSNotFound && cachedSources.uiTab &&
        (cachedSources.index < 0 ||
         cachedSources.index >= (NSInteger)tabs.count + 2)) {
        sourcesKnown = NO;
    }
    if (tweaksIndex == NSNotFound && cachedTweaks.uiTab &&
        (cachedTweaks.index < 0 ||
         cachedTweaks.index >= (NSInteger)tabs.count + 2)) {
        tweaksKnown = NO;
    }
    if (sourcesIndex == NSNotFound && tweaksIndex == NSNotFound &&
        cachedSources.uiTab && cachedTweaks.uiTab &&
        cachedSources.index == cachedTweaks.index) {
        sourcesKnown = NO;
        tweaksKnown = NO;
    }
    // Host size before filtering: present tabs plus cached
    // ones the host has not re-added.
    NSUInteger hostCount = tabs.count +
        (sourcesIndex == NSNotFound && cachedSources.uiTab ? 1 : 0) +
        (tweaksIndex == NSNotFound && cachedTweaks.uiTab ? 1 : 0);
    if (LCUpdaterReplaceSourcesTabShouldApply(
            LCUpdaterNativeTabEnabled(),
            [self replaceSourcesWanted],
            sourcesKnown, tweaksKnown, hostCount)) {
        id selected = host ? [self selectedNativeTabOfHost:host] : nil;
        BOOL selectedFiltered =
            (sourcesIndex != NSNotFound &&
             selected == tabs[sourcesIndex]) ||
            (tweaksIndex != NSNotFound &&
             selected == tabs[tweaksIndex]);
        // Our slot: the Sources position in the filtered
        // list (shifted when Tweaks sat before Sources), or
        // the cached Sources index when only Tweaks was
        // re-added by the host.
        NSInteger slot = sourcesIndex != NSNotFound
            ? (NSInteger)sourcesIndex -
                (tweaksIndex != NSNotFound &&
                 tweaksIndex < sourcesIndex ? 1 : 0)
            : cachedSources.index;
        if (sourcesIndex != NSNotFound) {
            [self cacheReplacedHostTabOfKind:
                      LCUpdaterReplacedHostTabKindSources
                                       uiTab:tabs[sourcesIndex]
                                  controller:nil
                                       index:sourcesIndex];
        }
        if (tweaksIndex != NSNotFound) {
            [self cacheReplacedHostTabOfKind:
                      LCUpdaterReplacedHostTabKindTweaks
                                       uiTab:tabs[tweaksIndex]
                                  controller:nil
                                       index:tweaksIndex];
        }
        // Remove the higher index first so the lower stays valid.
        if (sourcesIndex != NSNotFound &&
            tweaksIndex != NSNotFound) {
            [tabs removeObjectAtIndex:MAX(sourcesIndex, tweaksIndex)];
            [tabs removeObjectAtIndex:MIN(sourcesIndex, tweaksIndex)];
        } else if (sourcesIndex != NSNotFound) {
            [tabs removeObjectAtIndex:sourcesIndex];
        } else if (tweaksIndex != NSNotFound) {
            [tabs removeObjectAtIndex:tweaksIndex];
        }
        NSUInteger at = slot < 0 ? 0
            : MIN((NSUInteger)slot, tabs.count);
        [tabs insertObject:ourTab atIndex:at];
        _replaceSourcesApplied = YES;
        if (selectedFiltered && !_badgeRefreshPending) {
            _nativeSelectionDesired = YES;
            _nativeTabTapTime =
                [NSDate timeIntervalSinceReferenceDate];
        }
        return tabs;
    }
    if (sourcesIndex != NSNotFound || tweaksIndex != NSNotFound) {
        // A filtered kind is in the list we are installing
        // without the transform: replacement is not in
        // effect after this install for that kind. Prune
        // only what is present; a still-absent cached tab
        // remains owed a restore.
        [self pruneReplacedHostTabsPresentInNativeTabs:tabs];
        if (!_replacedHostTabs) {
            _replaceSourcesApplied = NO;
        }
    }
    [tabs addObject:ourTab];
    return tabs;
}

/// View-controller twin of nativeTabsByInstallingOurTab:.
- (NSArray<UIViewController *> *)
    controllersByInstallingContainer:
        (LCUpdaterNativeTabViewController *)container
                       intoControllers:
        (NSArray<UIViewController *> *)incoming
                               forHost:(UITabBarController *)host {
    NSMutableArray<UIViewController *> *controllers =
        [incoming mutableCopy] ?: [NSMutableArray array];
    [controllers removeObject:container];
    NSUInteger sourcesIndex =
        [self sourcesIndexInControllers:controllers];
    NSUInteger tweaksIndex =
        [self tweaksIndexInControllers:controllers];
    if (tweaksIndex == sourcesIndex) {
        tweaksIndex = NSNotFound; // same controller, see UITab twin
    }
    LCUpdaterReplacedHostTab *cachedSources =
        [self replacedHostTabOfKind:LCUpdaterReplacedHostTabKindSources];
    LCUpdaterReplacedHostTab *cachedTweaks =
        [self replacedHostTabOfKind:LCUpdaterReplacedHostTabKindTweaks];
    BOOL sourcesKnown = sourcesIndex != NSNotFound ||
        cachedSources.controller != nil;
    BOOL tweaksKnown = tweaksIndex != NSNotFound ||
        cachedTweaks.controller != nil;
    if (sourcesIndex == NSNotFound && cachedSources.controller &&
        (cachedSources.index < 0 ||
         cachedSources.index >= (NSInteger)controllers.count + 2)) {
        sourcesKnown = NO;
    }
    if (tweaksIndex == NSNotFound && cachedTweaks.controller &&
        (cachedTweaks.index < 0 ||
         cachedTweaks.index >= (NSInteger)controllers.count + 2)) {
        tweaksKnown = NO;
    }
    if (sourcesIndex == NSNotFound && tweaksIndex == NSNotFound &&
        cachedSources.controller && cachedTweaks.controller &&
        cachedSources.index == cachedTweaks.index) {
        sourcesKnown = NO;
        tweaksKnown = NO;
    }
    NSUInteger hostCount = controllers.count +
        (sourcesIndex == NSNotFound && cachedSources.controller ? 1 : 0) +
        (tweaksIndex == NSNotFound && cachedTweaks.controller ? 1 : 0);
    if (LCUpdaterReplaceSourcesTabShouldApply(
            LCUpdaterNativeTabEnabled(),
            [self replaceSourcesWanted],
            sourcesKnown, tweaksKnown, hostCount)) {
        UIViewController *selected = host.selectedViewController;
        BOOL selectedFiltered =
            (sourcesIndex != NSNotFound &&
             selected == controllers[sourcesIndex]) ||
            (tweaksIndex != NSNotFound &&
             selected == controllers[tweaksIndex]);
        NSInteger slot = sourcesIndex != NSNotFound
            ? (NSInteger)sourcesIndex -
                (tweaksIndex != NSNotFound &&
                 tweaksIndex < sourcesIndex ? 1 : 0)
            : cachedSources.index;
        if (sourcesIndex != NSNotFound) {
            [self cacheReplacedHostTabOfKind:
                      LCUpdaterReplacedHostTabKindSources
                                       uiTab:nil
                                  controller:controllers[sourcesIndex]
                                       index:sourcesIndex];
        }
        if (tweaksIndex != NSNotFound) {
            [self cacheReplacedHostTabOfKind:
                      LCUpdaterReplacedHostTabKindTweaks
                                       uiTab:nil
                                  controller:controllers[tweaksIndex]
                                       index:tweaksIndex];
        }
        if (sourcesIndex != NSNotFound &&
            tweaksIndex != NSNotFound) {
            [controllers removeObjectAtIndex:
                MAX(sourcesIndex, tweaksIndex)];
            [controllers removeObjectAtIndex:
                MIN(sourcesIndex, tweaksIndex)];
        } else if (sourcesIndex != NSNotFound) {
            [controllers removeObjectAtIndex:sourcesIndex];
        } else if (tweaksIndex != NSNotFound) {
            [controllers removeObjectAtIndex:tweaksIndex];
        }
        NSUInteger at = slot < 0 ? 0
            : MIN((NSUInteger)slot, controllers.count);
        [controllers insertObject:container atIndex:at];
        _replaceSourcesApplied = YES;
        if (selectedFiltered && !_badgeRefreshPending) {
            _nativeSelectionDesired = YES;
            _nativeTabTapTime =
                [NSDate timeIntervalSinceReferenceDate];
        }
        return controllers;
    }
    if (sourcesIndex != NSNotFound || tweaksIndex != NSNotFound) {
        [self pruneReplacedHostTabsPresentInControllers:controllers];
        if (!_replacedHostTabs) {
            _replaceSourcesApplied = NO;
        }
    }
    [controllers addObject:container];
    return controllers;
}

/// Create (or reuse + relocalize) our UITab. The provider
/// returns the current container dynamically, so a language
/// rebuild that swaps the container needs no new tab object
/// for content — only the title refresh below.
- (id)makeNativeUITab {
    Class tabClass = NSClassFromString(@"UITab");
    SEL initSel = NSSelectorFromString(
        @"initWithTitle:image:identifier:viewControllerProvider:");
    if (!tabClass ||
        ![tabClass instancesRespondToSelector:initSel]) {
        return nil;
    }
    if (_nativeUITab) {
        SEL setTitle = NSSelectorFromString(@"setTitle:");
        if ([_nativeUITab respondsToSelector:setTitle]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                _nativeUITab, setTitle, LCLocalized(@"Update"));
        }
        return _nativeUITab;
    }
    __weak typeof(self) weakSelf = self;
    id (^provider)(id) = ^id(__unused id tab) {
        LCUpdaterUI *strongSelf = weakSelf;
        if (!strongSelf) {
            return [[UIViewController alloc] init];
        }
        if (!strongSelf->_nativeTabContainer) {
            strongSelf->_nativeTabContainer =
                [strongSelf makeNativeTabContainer];
        }
        return strongSelf->_nativeTabContainer;
    };
    id tab = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
        [tabClass alloc], initSel, LCLocalized(@"Update"),
        [UIImage systemImageNamed:@"arrow.down.circle.fill"],
        kLCUpdaterNativeTabIdentifier, provider);
    _nativeUITab = tab;
    if (tab) {
        [self updateBadgeLabel];
    }
    return tab;
}

/// Install `tabs` on the host through the original setter
/// path, suppress-guarded so our own swizzle does not
/// re-augment a removal. Returns whether the host actually
/// kept our tab afterwards (readback): a SwiftUI host may
/// silently drop an external UITab, and recording present
/// anyway would make the next tick misread it as a strip
/// and feed the breaker.
- (BOOL)applyNativeTabs:(NSArray *)tabs
                forHost:(UITabBarController *)host
               animated:(BOOL)animated {
    SEL animatedSel = NSSelectorFromString(@"setTabs:animated:");
    SEL plainSel = NSSelectorFromString(@"setTabs:");
    _nativeTabSuppressReaddDepth++;
    @try {
        if ([host respondsToSelector:animatedSel]) {
            ((void (*)(id, SEL, id, BOOL))objc_msgSend)(
                host, animatedSel, tabs, animated);
        } else if ([host respondsToSelector:plainSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                host, plainSel, tabs);
        }
    } @catch (__unused NSException *exception) {
        LCUpdaterLog(@"Native tab setTabs raised; treating as not kept");
    } @finally {
        _nativeTabSuppressReaddDepth--;
    }
    NSArray *kept = [self nativeTabsOfHost:host];
    id wanted = [self ourNativeUITabInTabs:tabs];
    if (wanted) {
        return [self ourNativeUITabInTabs:kept] != nil;
    }
    return [self ourNativeUITabInTabs:kept] == nil;
}

- (id)selectedNativeTabOfHost:(UITabBarController *)host {
    SEL sel = NSSelectorFromString(@"selectedTab");
    if (!host || ![host respondsToSelector:sel]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(host, sel);
}

- (void)setSelectedNativeTab:(id)tab
                     forHost:(UITabBarController *)host {
    SEL sel = NSSelectorFromString(@"setSelectedTab:");
    if (!host || !tab || ![host respondsToSelector:sel]) {
        return;
    }
    ((void (*)(id, SEL, id))objc_msgSend)(host, sel, tab);
}

- (void)collectNativeHostCandidatesIn:(UIViewController *)controller
                                 into:(NSMutableArray<UITabBarController *> *)out {
    if (!controller ||
        [controller.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [controller isKindOfClass:[LCUpdaterNativeTabViewController class]] ||
        controller == _modalTabController ||
        (_nativeTabContainer &&
         controller == (UIViewController *)_nativeTabContainer.pluginTabs)) {
        return;
    }
    if ([controller isKindOfClass:[UITabBarController class]]) {
        [self addNativeHostCandidate:(UITabBarController *)controller
                                into:out];
    }
    for (UIViewController *child in controller.childViewControllers) {
        [self collectNativeHostCandidatesIn:child into:out];
    }
}

/// Our own tab bars (modal sheet, plugin tabs inside the native
/// container) and anything nested under them / the plugin root
/// must never be mistaken for the LiveContainer host, whichever
/// discovery path surfaced them.
- (BOOL)isOwnNativeTabCandidate:(UITabBarController *)tabs {
    if (!tabs || tabs == _modalTabController ||
        (_nativeTabContainer && tabs == (UITabBarController *)_nativeTabContainer.pluginTabs) ||
        [tabs.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return YES;
    }
    for (UIViewController *ancestor = tabs.parentViewController;
         ancestor; ancestor = ancestor.parentViewController) {
        if (ancestor == _nativeTabContainer ||
            ancestor == _modalTabController ||
            [ancestor.restorationIdentifier
                isEqualToString:@"LCUpdaterRoot"]) {
            return YES;
        }
    }
    return NO;
}

- (void)addNativeHostCandidate:(UITabBarController *)tabs
                          into:(NSMutableArray<UITabBarController *> *)out {
    if (!tabs || [self isOwnNativeTabCandidate:tabs] ||
        [out containsObject:tabs]) {
        return;
    }
    [out addObject:tabs];
}

/// View-hierarchy discovery: SwiftUI's TabView tab bar controller
/// is not guaranteed to appear in the root's childViewControllers
/// recursion, but its UITabBar is in the window's view tree and
/// the responder chain from that tab bar reaches its controller.
/// Bounded (depth + node budget, cells pruned: a host tab bar
/// never lives inside a collection/table cell) because this runs
/// on the 0.15s visibility tick, throttled by the caller.
- (void)collectNativeHostCandidatesInView:(UIView *)view
                                     into:(NSMutableArray<UITabBarController *> *)out
                                    depth:(NSUInteger)depth
                                   budget:(NSUInteger *)budget {
    if (!view || depth > 64 || *budget == 0) {
        return;
    }
    (*budget)--;
    if ([view isKindOfClass:[UITabBar class]]) {
        for (UIResponder *responder = view; responder;
             responder = responder.nextResponder) {
            if ([responder isKindOfClass:[UITabBarController class]]) {
                [self addNativeHostCandidate:
                    (UITabBarController *)responder into:out];
                break;
            }
        }
        return; // tab-bar buttons hold no host candidate
    }
    if ([view isKindOfClass:[UICollectionViewCell class]] ||
        [view isKindOfClass:[UITableViewCell class]] ||
        (_nativeTabContainer.isViewLoaded &&
         view == _nativeTabContainer.view) ||
        (_modalTabController.isViewLoaded &&
         view == _modalTabController.view)) {
        return;
    }
    for (UIView *subview in view.subviews) {
        [self collectNativeHostCandidatesInView:subview
                                           into:out
                                          depth:depth + 1
                                         budget:budget];
        if (*budget == 0) {
            return;
        }
    }
}

/// Depth below the window (view superview chain), for ranking:
/// the host bar sits shallower than any nested secondary bar.
- (NSUInteger)nativeTabCandidateDepth:(UITabBarController *)tabs {
    if (!tabs.isViewLoaded) {
        return 99;
    }
    NSUInteger depth = 0;
    for (UIView *view = tabs.view; view.superview && depth < 99;
         view = view.superview) {
        depth++;
    }
    return depth;
}

/// One tab-bar item title for diagnostics: nil/empty marked,
/// control characters flattened, length capped. Host tab titles
/// are UI labels, not personal data.
- (NSString *)nativeTabDiagTitle:(NSString *)title {
    if (!title) {
        return @"<nil>";
    }
    if (title.length == 0) {
        return @"<empty>";
    }
    NSString *flat = [[title componentsSeparatedByCharactersInSet:
        [NSCharacterSet controlCharacterSet]]
        componentsJoinedByString:@" "];
    return flat.length > 32 ? [flat substringToIndex:32] : flat;
}

- (NSString *)canonicalNativeHostTitle:(NSString *)title {
    // Map a shown title to a canonical known title, or nil. The
    // shipped EN/zh set is checked directly; host-bundle
    // localization covers other host languages.
    if (LCUpdaterNativeTabTitleIsKnown(title)) {
        return title;
    }
    if (LCUpdaterHostTitleIsSources(title)) {
        return @"Sources";
    }
    if (LCUpdaterHostTitleIsAppList(title)) {
        return @"Apps";
    }
    if (LCUpdaterHostTitleMatches(title, @"lc.tabView.tweaks", @"Tweaks")) {
        return @"Tweaks";
    }
    if (LCUpdaterHostTitleMatches(title, @"lc.tabView.settings", @"Settings")) {
        return @"Settings";
    }
    return nil;
}

- (void)collectNativeHostTitlesIn:(UIViewController *)controller
                             into:(NSMutableArray<NSString *> *)out
                            depth:(NSUInteger)depth {
    if (!controller || depth > 3 ||
        [controller.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [controller isKindOfClass:[LCUpdaterNativeTabViewController class]]) {
        return;
    }
    // A nested tab bar's tabs are not host tabs: do not descend
    // into one (the top-level tab itself, depth 0, is the tab
    // being classified and is always read).
    if (depth > 0 &&
        [controller isKindOfClass:[UITabBarController class]]) {
        return;
    }
    for (NSString *title in @[controller.tabBarItem.title ?: @"",
                              controller.navigationItem.title ?: @"",
                              controller.title ?: @""]) {
        NSString *canonical = [self canonicalNativeHostTitle:title];
        if (canonical) {
            [out addObject:canonical];
        }
    }
    for (UIViewController *child in controller.childViewControllers) {
        [self collectNativeHostTitlesIn:child into:out depth:depth + 1];
    }
}

/// Known host tabs among `controllers`, counted per top-level
/// controller (max one each): one tab whose subtree mentions
/// several known titles cannot identify a host on its own.
/// `items`, when given, pairs with controllers by index.
/// Beta.9: tab-bar items are also counted directly, per item —
/// SwiftUI's UIKitTabBarController has viewControllers == []
/// while items carry [Sources, Apps, Tweaks, Settings], so
/// controller-derived counting alone yielded known=0 and the
/// real host scored -1 on device. Canonicalization covers
/// host-bundle languages beyond the shipped EN/zh set.
- (NSUInteger)knownTopLevelHostTabCountForControllers:
    (NSArray<UIViewController *> *)controllers
                                                items:(NSArray<UITabBarItem *> *)items {
    NSMutableArray<NSArray<NSString *> *> *perTopLevel = [NSMutableArray array];
    NSUInteger index = 0;
    for (UIViewController *controller in controllers) {
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        if (![controller isKindOfClass:[LCUpdaterNativeTabViewController class]]) {
            [self collectNativeHostTitlesIn:controller into:titles depth:0];
            if (index < items.count) {
                NSString *canonical =
                    [self canonicalNativeHostTitle:items[index].title];
                if (canonical) {
                    [titles addObject:canonical];
                }
            }
        }
        [perTopLevel addObject:titles];
        index++;
    }
    NSUInteger fromControllers =
        LCUpdaterNativeTabKnownTopLevelTabCount(perTopLevel);
    NSMutableArray<NSString *> *itemTitles = [NSMutableArray array];
    NSUInteger canonicalItems = 0;
    for (UITabBarItem *item in items ?: @[]) {
        [itemTitles addObject:item.title ?: @""];
        if ([self canonicalNativeHostTitle:item.title]) {
            canonicalItems++;
        }
    }
    NSUInteger fromItems = MAX(
        LCUpdaterNativeTabKnownItemTitleCount(itemTitles),
        canonicalItems);
    return MAX(fromControllers, fromItems);
}

/// Titles of a host's [UITab] (iOS 18+), for known counting
/// when items/controllers carry nothing readable.
- (NSArray<NSString *> *)nativeTabTitlesOfHost:
    (UITabBarController *)host {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (id tab in [self nativeTabsOfHost:host] ?: @[]) {
        [titles addObject:[self nativeTabTitleOfTab:tab] ?: @""];
    }
    return titles;
}

/// Known count including [UITab] titles.
- (NSUInteger)knownHostTabCountForHost:(UITabBarController *)host {
    NSUInteger base = [self
        knownTopLevelHostTabCountForControllers:host.viewControllers
                                          items:host.tabBar.items];
    NSArray<NSString *> *tabTitles =
        [self nativeTabTitlesOfHost:host];
    NSUInteger canonical = 0;
    for (NSString *title in tabTitles) {
        if ([self canonicalNativeHostTitle:title]) {
            canonical++;
        }
    }
    NSUInteger fromTabs = MAX(
        LCUpdaterNativeTabKnownItemTitleCount(tabTitles), canonical);
    return MAX(base, fromTabs);
}

/// Throttled log for the early exits below: without it, a
/// failure on either line leaves the exported diagnostics
/// blank, indistinguishable from the toggle being off or an
/// old build running.
- (void)logNativeTabEarlyExit:(NSString *)reason {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - _lastNativeTabEarlyExitLog < 30.0) {
        return;
    }
    _lastNativeTabEarlyExitLog = now;
    LCUpdaterLog(@"Native tab host diag: early-exit %@", reason);
}

- (UITabBarController *)findNativeHostTabBarController {
    if (!LCUpdaterIsHostUI()) {
        [self logNativeTabEarlyExit:@"not-host-ui"];
        return nil;
    }
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        [self logNativeTabEarlyExit:@"no-active-scene"];
        return nil;
    }
    // Steady state: our tab already sits in the recorded host and
    // that host is still structurally the root bar — no rescan.
    // A SwiftUI rebuild that replaces the host takes the old bar
    // out of the window, which fails the structural check and
    // falls through to full discovery.
    BOOL recordedOurs = _hostTabBarController &&
        ((_nativeTabContainer &&
          [_hostTabBarController.viewControllers
              containsObject:_nativeTabContainer]) ||
         [self nativeUITabPresentInHost:_hostTabBarController]);
    // Vc==0 SwiftUI host without our tab yet (injection pending
    // or dock-only): same steady state, so discovery does not
    // rescan the view hierarchy every tick.
    BOOL recordedVc0Host = _hostTabBarController &&
        _hostTabBarController.viewControllers.count == 0 &&
        MAX(_hostTabBarController.tabBar.items.count,
            [self nativeTabsOfHost:_hostTabBarController].count) >= 2;
    if (_hostTabBarController && (recordedOurs || recordedVc0Host) &&
        [self isStructurallyValidNativeHost:_hostTabBarController]) {
        // A title-unknown recorded host may be a secondary bar
        // adopted first by the setter; re-rank at most every 5s
        // so a later-appearing identified host can win.
        NSTimeInterval rerankNow =
            [NSDate timeIntervalSinceReferenceDate];
        if (rerankNow - _lastNativeTabRerankTime < 5.0) {
            return _hostTabBarController;
        }
        NSUInteger recordedKnown =
            [self knownHostTabCountForHost:_hostTabBarController];
        if (recordedKnown >= 2) {
            _lastNativeTabRerankTime = rerankNow;
            return _hostTabBarController;
        }
        _lastNativeTabRerankTime = rerankNow;
    }
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController ||
            window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        if (window.isKeyWindow) {
            [windows insertObject:window atIndex:0];
        } else {
            [windows addObject:window];
        }
    }
    // Discovery, merged and deduped, key window first:
    // 1. controller-tree recursion from each window root;
    // 2. the selected hosting controller's tabBarController (the
    //    fallback the dock fallback already relied on — the
    //    native path lacked it, a beta.7 failure candidate);
    // 3. view-hierarchy scan for UITabBar + responder chain,
    //    throttled to ~1s with weak caching between scans,
    //    because SwiftUI's tab controller may not be a child
    //    controller of the root at all.
    NSMutableArray<UITabBarController *> *candidates =
        [NSMutableArray array];
    for (UIWindow *window in windows) {
        [self collectNativeHostCandidatesIn:window.rootViewController
                                       into:candidates];
        UIViewController *hosting =
            LCUpdaterFindSelectedHostingController(
                window.rootViewController, NULL);
        [self addNativeHostCandidate:hosting.tabBarController
                                into:candidates];
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!_nativeViewScanCandidates ||
        now - _lastNativeTabViewScanTime >= 0.9) {
        _lastNativeTabViewScanTime = now;
        NSMutableArray<UITabBarController *> *scanned =
            [NSMutableArray array];
        for (UIWindow *window in windows) {
            NSUInteger budget = 30000;
            [self collectNativeHostCandidatesInView:window
                                               into:scanned
                                              depth:0
                                             budget:&budget];
        }
        _nativeViewScanCandidates =
            [NSHashTable weakObjectsHashTable];
        for (UITabBarController *tabs in scanned) {
            [_nativeViewScanCandidates addObject:tabs];
        }
    }
    for (UITabBarController *tabs in _nativeViewScanCandidates) {
        [self addNativeHostCandidate:tabs into:candidates];
    }
    // Identification: known titles rank highest; a structurally
    // valid 2-4 tab bar with real tab-bar items is accepted even
    // with zero known titles (SwiftUI Label titles unreadable —
    // the other beta.7 failure candidate), best/shallowest such
    // candidate winning. Guest processes never reach here
    // (IsHostUI gate) and sheets fail the structural check.
    UITabBarController *best = nil;
    NSInteger bestScore = -1;
    NSMutableArray<NSString *> *diag = [NSMutableArray array];
    NSUInteger index = 0;
    for (UITabBarController *tabs in candidates) {
        NSUInteger vcCount = tabs.viewControllers.count;
        // Effective item count: [UITab] count when items are
        // not (yet) materialized, so a vc==0 SwiftUI host
        // scores on its real tab count either way.
        NSUInteger itemCount = MAX(tabs.tabBar.items.count,
            [self nativeTabsOfHost:tabs].count);
        NSUInteger known = [self knownHostTabCountForHost:tabs];
        BOOL structural = [self isStructurallyValidNativeHost:tabs];
        // Excluded outright: presented ancestor (sheet), or a
        // loaded view in a hidden / non-normal / other-scene
        // window (stale cache entry). Merely off-window during a
        // rebuild is not excluded; title identification can
        // still rank it, below any structural candidate.
        BOOL excluded = NO;
        for (UIViewController *ancestor = tabs; ancestor;
             ancestor = ancestor.parentViewController) {
            if (ancestor.presentingViewController) {
                excluded = YES;
                break;
            }
        }
        if (!excluded && tabs.isViewLoaded && tabs.view.window &&
            (tabs.view.window.hidden ||
             tabs.view.window.windowLevel != UIWindowLevelNormal ||
             tabs.view.window.windowScene != scene)) {
            excluded = YES;
        }
        if (!excluded && tabs.isViewLoaded && tabs.view.window &&
            tabs.view.window.rootViewController.isViewLoaded &&
            ![tabs.view isDescendantOfView:
                tabs.view.window.rootViewController.view]) {
            excluded = YES; // sheet-embedded, presenter not in chain
        }
        BOOL containsOurs = (_nativeTabContainer &&
            [tabs.viewControllers containsObject:_nativeTabContainer]) ||
            [self nativeUITabPresentInHost:tabs];
        NSUInteger depth = [self nativeTabCandidateDepth:tabs];
        NSInteger score = LCUpdaterNativeTabHostCandidateScore(
            known, vcCount, itemCount, structural, excluded,
            containsOurs, depth);
        if (score > bestScore) {
            bestScore = score;
            best = tabs;
        }
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (UITabBarItem *item in tabs.tabBar.items) {
            if (titles.count >= 6) {
                break;
            }
            [titles addObject:[self nativeTabDiagTitle:item.title]];
        }
        if (titles.count == 0) {
            for (NSString *title in
                 [self nativeTabTitlesOfHost:tabs]) {
                if (titles.count >= 6) {
                    break;
                }
                [titles addObject:[self nativeTabDiagTitle:title]];
            }
        }
        [diag addObject:[NSString stringWithFormat:
            @"#%lu class=%@ vc=%lu items=%lu known=%lu structural=%d "
            @"excluded=%d ours=%d depth=%lu score=%ld titles=[%@]",
            (unsigned long)index, NSStringFromClass([tabs class]),
            (unsigned long)vcCount,
            (unsigned long)itemCount, (unsigned long)known,
            structural, excluded, containsOurs, (unsigned long)depth,
            (long)score, [titles componentsJoinedByString:@","]]];
        index++;
    }
    if (bestScore < 0) {
        best = nil;
    }
    // Throttled diagnostics: log when the picture changes, at
    // most every 10s, so an exported log shows why no tab (or
    // which bar) was chosen without flooding on the 0.15s tick.
    NSString *signature = [NSString stringWithFormat:
        @"candidates=%lu chosen=%@ strips=%lu givenUp=%d trips=%lu | %@",
        (unsigned long)candidates.count,
        best ? [NSString stringWithFormat:@"#%lu",
                (unsigned long)[candidates indexOfObject:best]]
             : @"none",
        (unsigned long)_nativeStripTimes.count, _nativeTabGivenUp,
        (unsigned long)_nativeTabGiveUpCount,
        [diag componentsJoinedByString:@"; "]];
    if (now - _lastNativeTabDiagLog >= 10.0 &&
        ![signature isEqualToString:_lastNativeTabDiagSignature]) {
        _lastNativeTabDiagLog = now;
        _lastNativeTabDiagSignature = signature;
        LCUpdaterLog(@"Native tab host diag: %@", signature);
    }
    return best;
}

/// Structural host check: the candidate must sit in the active
/// scene's normal-level window under that window's root — by
/// controller ancestry or, when SwiftUI keeps its tab controller
/// out of the child-controller tree, by view ancestry under the
/// root's view — with no presented ancestor (a sheet/secondary
/// presented bar never qualifies; its view is not under the
/// root's view and its controller chain carries a presenter).
/// Never touches `tabs.view` before the view is loaded — forcing
/// loadView inside the host's own setter would run before the
/// original setter stores the controllers.
- (BOOL)isStructurallyValidNativeHost:(UITabBarController *)tabs {
    if (!tabs || !tabs.isViewLoaded ||
        [self isOwnNativeTabCandidate:tabs]) {
        return NO;
    }
    UIViewController *ancestor = tabs;
    while (ancestor) {
        if (ancestor.presentingViewController) {
            return NO; // presented (sheet) subtree
        }
        if (!ancestor.parentViewController) {
            break;
        }
        ancestor = ancestor.parentViewController;
    }
    UIWindow *window = tabs.view.window;
    if (!window || window.hidden ||
        window.windowLevel != UIWindowLevelNormal ||
        window.windowScene != LCUpdaterActiveScene() ||
        !window.rootViewController) {
        return NO;
    }
    if (window.rootViewController == ancestor) {
        return YES;
    }
    UIViewController *root = window.rootViewController;
    if (!root.isViewLoaded) {
        return NO;
    }
    for (UIView *view = tabs.view; view; view = view.superview) {
        if (view == root.view) {
            return YES;
        }
    }
    return NO;
}

/// The tab bar actually containing our container right now: its
/// real parent when that is a tab bar holding it, else the
/// recorded host when it holds it, else nil. Teardown/language
/// cleanup must follow the actual parent, not only the recorded
/// host, or a container moved by the setter path is orphaned.
- (UITabBarController *)actualNativeTabHost {
    UIViewController *parent = _nativeTabContainer.parentViewController;
    if ([parent isKindOfClass:[UITabBarController class]] &&
        ((_nativeTabContainer &&
          [((UITabBarController *)parent).viewControllers
              containsObject:_nativeTabContainer]) ||
         [self nativeUITabPresentInHost:
             (UITabBarController *)parent])) {
        return (UITabBarController *)parent;
    }
    if (_hostTabBarController &&
        ((_nativeTabContainer &&
          [_hostTabBarController.viewControllers
              containsObject:_nativeTabContainer]) ||
         [self nativeUITabPresentInHost:_hostTabBarController])) {
        return _hostTabBarController;
    }
    return nil;
}

- (NSArray<UIViewController *> *)augmentedNativeTabControllers:
    (NSArray<UIViewController *> *)incoming
    forHost:(UITabBarController *)tabs {
    // SwiftUI owns the host TabView and resets viewControllers on
    // body updates, stripping our extra tab; the 0.15s tick then
    // re-added it until the strip breaker gave up for the session
    // (beta.6 device: no tab at all). Append ours inside the
    // setter itself so a SwiftUI reset lands with the tab present.
    if (atomic_load_explicit(&LCUpdaterSourcesOverlayActiveFlag,
                             memory_order_relaxed) ||
        _nativeTabSuppressReaddDepth > 0 || _embeddedOpen || !incoming ||
        incoming.count < 2 || incoming.count > 5 ||
        (incoming.count == 5 &&
         !([self replaceSourcesWanted] &&
           [self sourcesIndexInControllers:incoming] != NSNotFound &&
           [self tweaksIndexInControllers:incoming] != NSNotFound)) ||
        !LCUpdaterNativeTabEnabled() || !LCUpdaterIsHostUI() ||
        [tabs.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        tabs == _modalTabController ||
        (_nativeTabContainer && tabs == (UITabBarController *)_nativeTabContainer.pluginTabs) ||
        (_nativeTabContainer && [incoming containsObject:_nativeTabContainer]) ||
        // UITab path already owns this host: appending the
        // container as a view controller too would put the
        // same controller in two tabs.
        [self nativeUITabPresentInHost:tabs]) {
        return nil;
    }
    for (UIViewController *controller in incoming) {
        if ([controller.restorationIdentifier
                isEqualToString:@"LCUpdaterRoot"] ||
            [controller isKindOfClass:
                [LCUpdaterNativeTabViewController class]]) {
            return nil; // our own bar rebuilding, not the host
        }
    }
    if (_nativeTabGivenUp &&
        [NSDate timeIntervalSinceReferenceDate] < _nativeTabGivenUpUntil) {
        return nil;
    }
    if (![self isStructurallyValidNativeHost:tabs] &&
        tabs != _hostTabBarController) {
        // The recorded host is exempt: a SwiftUI rebuild can call
        // the setter while its view is momentarily off-window,
        // and it is already our chosen bar. Any other bar must
        // prove structure before it can be augmented.
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - _lastNativeTabSetterDiagLog >= 30.0) {
            _lastNativeTabSetterDiagLog = now;
            LCUpdaterLog(@"Native tab setter rejected: incoming=%lu "
                         @"known=%lu structural=0 recorded=%d",
                         (unsigned long)incoming.count,
                         (unsigned long)[self
                             knownTopLevelHostTabCountForControllers:incoming
                                                               items:nil],
                         tabs == _hostTabBarController);
        }
        return nil;
    }
    // First adoption through the setter (sync has not found a
    // host yet) requires a 4-tab bar, title evidence, or a
    // shallow bar (window root / direct child, where a SwiftUI
    // TabView controller sits — including a genuine 2-3 tab
    // host with unreadable titles). A deeper embedded secondary
    // bar must not claim the container in a startup race; sync
    // discovery + 5s rerank still protects a wrong adoption.
    // Re-adding to the recorded host is unrestricted.
    if (tabs != _hostTabBarController) {
        // Off-window bars have no parent chain (depth would read
        // 0 = shallow); structural gate above already rejects
        // unrecorded off-window bars, keep depth honest anyway.
        NSUInteger ancestorDepth =
            tabs.isViewLoaded && tabs.view.window ? 0 : NSUIntegerMax;
        for (UIViewController *ancestor = tabs.parentViewController;
             ancestor && ancestorDepth != NSUIntegerMax;
             ancestor = ancestor.parentViewController) {
            ancestorDepth++;
        }
        if (!LCUpdaterNativeTabFirstAdoptionAllowed(
                incoming.count,
                [self knownTopLevelHostTabCountForControllers:incoming
                                                        items:nil],
                ancestorDepth)) {
            return nil;
        }
    }
    // Single-container: while the recorded host is still a valid
    // host, another tab bar must not steal the container (that
    // ping-pongs with sync's most-known choice and orphans the
    // tab). Adopt a new host only when the old one is gone.
    if (_hostTabBarController && _hostTabBarController != tabs &&
        [self isStructurallyValidNativeHost:_hostTabBarController] &&
        !(_nativeForegroundGuardArmed &&
          [NSDate timeIntervalSinceReferenceDate] <
              _nativeForegroundGuardUntil &&
          [self isStructurallyValidNativeHost:tabs])) {
        return nil;
    }
    // Identification no longer gates the setter beyond structure:
    // beta.7 showed SwiftUI tab titles can be entirely unreadable
    // (known == 0 in EN and zh), so a structurally valid host bar
    // receiving 2-4 controllers inside the IsHostUI-gated process
    // is augmented whether it is the recorded host, title-known,
    // or title-unknown. Sheets/guest bars already failed the
    // structural and host gates above, and the single-container
    // guard above keeps a secondary bar from stealing the tab
    // while the recorded host is still valid.
    // Remove from any previous host (actual parent or recorded)
    // before appending here, so the container never sits in two
    // bars. Removal is suppress-guarded inside removeNativeTab.
    UITabBarController *previousHost = [self actualNativeTabHost];
    if (previousHost && previousHost != tabs) {
        [self removeNativeTabFromHost:previousHost];
        [self detachNativeTabTapObserver:previousHost];
    }
    if (_hostTabBarController && _hostTabBarController != tabs &&
        _hostTabBarController != previousHost) {
        [self removeNativeTabFromHost:_hostTabBarController];
        [self detachNativeTabTapObserver:_hostTabBarController];
    }
    // A setter call we successfully augment is NOT a strip: the
    // tab lands in the same array the host is installing, so the
    // user never sees it vanish. Counting host rebuilds here
    // (Doubao N1) trips the breaker on normal SwiftUI refreshes
    // and removes a working tab. The breaker only counts strips
    // syncNativeTab actually observes (tab missing at tick time).
    if (_nativeTabContainer && tabs == _hostTabBarController) {
        // Host rebuilt its list without us and we re-augment in
        // place: invisible between sync ticks, so it is not a
        // strip (N1) — but timestamp it so a sustained rebuild
        // storm (>=6/s for 10s) still trips the breaker in sync.
        NSTimeInterval rebuildNow =
            [NSDate timeIntervalSinceReferenceDate];
        if (!_nativeRebuildTimes) {
            _nativeRebuildTimes = [NSMutableArray array];
        }
        while (_nativeRebuildTimes.count > 0 &&
               rebuildNow -
                   _nativeRebuildTimes.firstObject.doubleValue > 10.0) {
            [_nativeRebuildTimes removeObjectAtIndex:0];
        }
        if (_nativeRebuildTimes.count < 120) {
            [_nativeRebuildTimes addObject:@(rebuildNow)];
        }
    }
    BOOL freshContainer = !_nativeTabContainer;
    if (freshContainer) {
        _nativeTabContainer = [self makeNativeTabContainer];
        _nativeSelectionDesired = NO;
        _nativeTabTapTime = 0;
    } else if (tabs.selectedViewController == _nativeTabContainer) {
        // Host reset while the user is inside our tab: stamp
        // desire so sync restores selection if SwiftUI's binding
        // pulls it back to a host tab after this setter. Never
        // during an install handoff or under a modal: those own
        // the host UI and cleared desire on purpose.
        BOOL modalUp = [self externalModalUpForHost:tabs];
        if (_badgeRefreshPending || modalUp) {
            _nativeSelectionDesired = NO;
            _nativeTabTapTime = 0;
        } else {
            _nativeSelectionDesired = YES;
            _nativeTabTapTime = [NSDate timeIntervalSinceReferenceDate];
        }
    }
    BOOL hostChanged = _hostTabBarController != tabs;
    _hostTabBarController = tabs;
    _nativeTabWasPresent = YES;
    if (freshContainer) {
        [self updateBadgeLabel];
    }
    if (freshContainer || hostChanged) {
        LCUpdaterLog(@"Native tab augmented in setter (host tabs %lu "
                     @"known %lu)",
                     (unsigned long)incoming.count,
                     (unsigned long)[self
                         knownTopLevelHostTabCountForControllers:incoming
                                                           items:nil]);
    }
    return [self controllersByInstallingContainer:_nativeTabContainer
                                  intoControllers:incoming
                                          forHost:tabs];
}

/// Setter augmentation for the iOS 18+ [UITab] host (SwiftUI
/// UIKitTabBarController, viewControllers empty): append our
/// UITab inside setTabs: so a SwiftUI reset lands with the tab
/// present, mirroring the viewControllers path. Guards mirror
/// that path, plus: only when the host has no real UIKit tab
/// list (vc < 2 — a UIKit host uses the vc path and must not
/// get the container twice) and our container is not already
/// in its viewControllers.
- (NSArray *)augmentedNativeTabs:(NSArray *)incoming
                         forHost:(UITabBarController *)tabs {
    if (atomic_load_explicit(&LCUpdaterSourcesOverlayActiveFlag,
                             memory_order_relaxed)) {
        return nil; // overlay mode: host tabs pass through
    }
    if (_nativeTabSuppressReaddDepth > 0 || _embeddedOpen || !incoming ||
        incoming.count < 2 || incoming.count > 5 ||
        (incoming.count == 5 &&
         !([self replaceSourcesWanted] &&
           [self sourcesIndexInNativeTabs:incoming] != NSNotFound &&
           [self tweaksIndexInNativeTabs:incoming] != NSNotFound)) ||
        !LCUpdaterNativeTabEnabled() || !LCUpdaterIsHostUI() ||
        [tabs.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        tabs == _modalTabController ||
        (_nativeTabContainer && tabs == (UITabBarController *)_nativeTabContainer.pluginTabs) ||
        [self isOwnNativeTabCandidate:tabs] ||
        tabs.viewControllers.count >= 2 ||
        (_nativeTabContainer &&
         [tabs.viewControllers containsObject:_nativeTabContainer]) ||
        [self ourNativeUITabInTabs:incoming]) {
        return [self logAugmentedNil:@"tabs-gate"];
    }
    if (_nativeTabGivenUp &&
        [NSDate timeIntervalSinceReferenceDate] < _nativeTabGivenUpUntil) {
        return [self logAugmentedNil:@"given-up"];
    }
    if (![self isStructurallyValidNativeHost:tabs] &&
        tabs != _hostTabBarController) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - _lastNativeTabSetterDiagLog >= 30.0) {
            _lastNativeTabSetterDiagLog = now;
            LCUpdaterLog(@"Native tab setTabs rejected: incoming=%lu "
                         @"structural=0 recorded=%d",
                         (unsigned long)incoming.count,
                         tabs == _hostTabBarController);
        }
        return nil;
    }
    if (tabs != _hostTabBarController) {
        NSUInteger ancestorDepth =
            tabs.isViewLoaded && tabs.view.window ? 0 : NSUIntegerMax;
        for (UIViewController *ancestor = tabs.parentViewController;
             ancestor && ancestorDepth != NSUIntegerMax;
             ancestor = ancestor.parentViewController) {
            ancestorDepth++;
        }
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        for (id tab in incoming) {
            [titles addObject:[self nativeTabTitleOfTab:tab] ?: @""];
        }
        NSUInteger canonical = 0;
        for (NSString *title in titles) {
            if ([self canonicalNativeHostTitle:title]) {
                canonical++;
            }
        }
        NSUInteger known = MAX(
            LCUpdaterNativeTabKnownItemTitleCount(titles), canonical);
        if (!LCUpdaterNativeTabFirstAdoptionAllowed(
                incoming.count, known, ancestorDepth)) {
            return [self logAugmentedNil:@"first-adoption"];
        }
    }
    if (_hostTabBarController && _hostTabBarController != tabs &&
        [self isStructurallyValidNativeHost:_hostTabBarController] &&
        !(_nativeForegroundGuardArmed &&
          [NSDate timeIntervalSinceReferenceDate] <
              _nativeForegroundGuardUntil &&
          [self isStructurallyValidNativeHost:tabs])) {
        return [self logAugmentedNil:@"single-container"];
    }
    UITabBarController *previousHost = [self actualNativeTabHost];
    if (previousHost && previousHost != tabs) {
        [self removeNativeTabFromHost:previousHost];
        [self detachNativeTabTapObserver:previousHost];
    }
    if (_hostTabBarController && _hostTabBarController != tabs &&
        _hostTabBarController != previousHost) {
        [self removeNativeTabFromHost:_hostTabBarController];
        [self detachNativeTabTapObserver:_hostTabBarController];
    }
    if (tabs == _hostTabBarController && _nativeTabWasPresent) {
        // Host rebuilt its tab list without us and we re-augment
        // in place: not a strip, but timestamp for the rebuild
        // storm breaker (same as the vc path).
        NSTimeInterval rebuildNow =
            [NSDate timeIntervalSinceReferenceDate];
        if (!_nativeRebuildTimes) {
            _nativeRebuildTimes = [NSMutableArray array];
        }
        while (_nativeRebuildTimes.count > 0 &&
               rebuildNow -
                   _nativeRebuildTimes.firstObject.doubleValue > 10.0) {
            [_nativeRebuildTimes removeObjectAtIndex:0];
        }
        if (_nativeRebuildTimes.count < 120) {
            [_nativeRebuildTimes addObject:@(rebuildNow)];
        }
    }
    // Host reset while the user is inside our tab: stamp desire
    // so sync restores selection if SwiftUI pulls it back.
    // Never during install handoff / under a modal.
    id selected = [self selectedNativeTabOfHost:tabs];
    if (selected &&
        [[self nativeTabIdentifierOfTab:selected]
            isEqualToString:kLCUpdaterNativeTabIdentifier]) {
        BOOL modalUp = [self externalModalUpForHost:tabs];
        if (_badgeRefreshPending || modalUp) {
            _nativeSelectionDesired = NO;
            _nativeTabTapTime = 0;
        } else {
            _nativeSelectionDesired = YES;
            _nativeTabTapTime = [NSDate timeIntervalSinceReferenceDate];
        }
    }
    id ourTab = [self makeNativeUITab];
    if (!ourTab) {
        return [self logAugmentedNil:@"make-tab-failed"];
    }
    BOOL hostChanged = _hostTabBarController != tabs;
    _hostTabBarController = tabs;
    _nativeTabWasPresent = YES;
    if (hostChanged) {
        LCUpdaterLog(@"Native tab augmented in setTabs (host tabs %lu)",
                     (unsigned long)incoming.count);
    }
    return [self nativeTabsByInstallingOurTab:ourTab
                                    intoTabs:incoming
                                     forHost:tabs];
}

/// Called synchronously from the setTabs: swizzle right after
/// the original setter lands (augmented or not). If the user
/// was in Update (fresh desire or foreground guard armed),
/// select ours now instead of flashing Apps until sync tick.
/// Never during install handoff or under an external modal.
- (void)selectOurNativeTabAfterSetTabsForHost:(UITabBarController *)host {
    NSString *reason = nil;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL desired = _nativeSelectionDesired &&
        now - _nativeTabTapTime <= 1.5;
    BOOL guardArmed = _nativeForegroundGuardArmed &&
        now < _nativeForegroundGuardUntil;
    id ourTab = nil;
    if (atomic_load_explicit(&LCUpdaterSourcesOverlayActiveFlag,
                             memory_order_relaxed)) {
        return; // overlay mode: selection is the host's
    } else if (!host) {
        reason = @"no-host";
    } else if (host != _hostTabBarController) {
        reason = @"not-recorded-host";
    } else if (_badgeRefreshPending) {
        reason = @"install-handoff";
    } else if ([self externalModalUpForHost:host]) {
        reason = @"external-modal";
    } else if (!desired && !guardArmed) {
        reason = @"no-desire";
    } else if (!(ourTab = [self ourNativeUITabInTabs:
                      [self nativeTabsOfHost:host]])) {
        reason = @"ours-absent";
    } else if ([self selectedNativeTabOfHost:host] == ourTab) {
        reason = @"already-selected";
    }
    if (reason) {
        static NSTimeInterval lastLog = 0;
        if (now - lastLog >= 1.0) {
            lastLog = now;
            LCUpdaterLog(@"Native tab select-after-setTabs skipped: %@ "
                         @"desired=%d guard=%d",
                         reason, desired, guardArmed);
        }
        return;
    }
    [self setSelectedNativeTab:ourTab forHost:host];
    _nativeTabWasSelected = YES;
    LCUpdaterLog(@"Native tab select-after-setTabs: selected "
                 @"desired=%d guard=%d", desired, guardArmed);
}

- (void)attachNativeTabTapObserver:(UITabBarController *)tabs {
    for (UIGestureRecognizer *recognizer in tabs.tabBar.gestureRecognizers) {
        if ([recognizer isKindOfClass:[UITapGestureRecognizer class]] &&
            recognizer.delegate == self) {
            return;
        }
    }
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(handleNativeTabBarTap:)];
    tap.delegate = self;
    tap.cancelsTouchesInView = NO;
    [tabs.tabBar addGestureRecognizer:tap];
}

- (void)detachNativeTabTapObserver:(UITabBarController *)tabs {
    for (UIGestureRecognizer *recognizer in
         [tabs.tabBar.gestureRecognizers copy]) {
        if ([recognizer isKindOfClass:[UITapGestureRecognizer class]] &&
            recognizer.delegate == self) {
            [tabs.tabBar removeGestureRecognizer:recognizer];
        }
    }
}

/// Full native-tab teardown (toggle off, host filled up, strip
/// breaker, overlay removal): tab out of the host bar, container
/// dropped so re-enabling builds fresh title/pages/navigation in
/// the current language, desire and tap observer cleared, host
/// reference released. Nothing stale survives to steal selection
/// or resurrect old pages on re-enable.
/// Previous host UITab to reselect: identity first, clamped
/// index fallback (mirrors nativeTabRestoreControllerIn:).
- (id)nativeTabRestoreUITabIn:(NSArray *)tabs {
    if (_lastHostUITab && [tabs containsObject:_lastHostUITab]) {
        return _lastHostUITab;
    }
    if (tabs.count == 0) {
        return nil;
    }
    return tabs[LCUpdaterNativeTabRestoreIndex(
        _lastHostUITabIndex, tabs.count)];
}

- (void)teardownNativeTab {
    [self detachSourcesOverlay];
    [self closeEmbeddedNativeTab];
    [_dockButton removeFromSuperview];
    _dockButton = nil;
    // Clean the actual parent as well as the recorded host: if
    // the setter path moved the container, clearing only the
    // recorded host would leave a zombie tab behind.
    UITabBarController *actualHost = [self actualNativeTabHost];
    if (_hostTabBarController) {
        [self removeNativeTabFromHost:_hostTabBarController];
        [self detachNativeTabTapObserver:_hostTabBarController];
    }
    if (actualHost && actualHost != _hostTabBarController) {
        [self removeNativeTabFromHost:actualHost];
        [self detachNativeTabTapObserver:actualHost];
    }
    if (_nativeTabContainer.parentViewController) {
        [_nativeTabContainer willMoveToParentViewController:nil];
        [_nativeTabContainer removeFromParentViewController];
    }
    _nativeTabContainer = nil;
    _nativeUITab = nil;
    // removeNativeTabFromHost above already restored any
    // cached Sources/Tweaks into the host; dropping the
    // cache here only forgets entries no live host could
    // take back (host gone), which a rebuild recreates.
    _replacedHostTabs = nil;
    _replaceSourcesApplied = NO;
    _replaceSourcesIneffective = NO;
    _lastHostUITab = nil;
    _hostTabBarController = nil;
    _nativeSelectionDesired = NO;
    _nativeTabTapTime = 0;
    _nativePreparedForSelection = NO;
    _nativeTabWasPresent = NO;
    _nativeTabWasSelected = NO;
}

- (void)resetNativeTabCircuitBreaker {
    // Fresh entry-mode attempt: overlay fallback re-earns
    // its grace period instead of showing the dock at once.
    _sourcesOverlayMissingSince = 0;
    _sourcesOverlayFallbackActive = NO;
    _nativeTabGivenUp = NO;
    _nativeTabGivenUpUntil = 0;
    _nativeTabGiveUpCount = 0;
    _nativeTabLastStripTime = 0;
    _nativeTabPresentSince = 0;
    [_nativeStripTimes removeAllObjects];
    [_nativeRebuildTimes removeAllObjects];
    _replaceSourcesIneffective = NO;
}

/// Previous host tab to reselect: identity first (weak ref,
/// still in the bar), index only as fallback when the recorded
/// controller is gone — index alone selects the wrong tab after
/// the host adds/removes tabs (Doubao N5).
- (UIViewController *)nativeTabRestoreControllerIn:
    (NSArray<UIViewController *> *)controllers {
    if (_lastHostTabController &&
        [controllers containsObject:_lastHostTabController]) {
        return _lastHostTabController;
    }
    if (controllers.count == 0) {
        return nil;
    }
    return controllers[LCUpdaterNativeTabRestoreIndex(
        _lastHostTabIndex, controllers.count)];
}

- (void)switchHostTabAwayFromNativeTabForInstall {
    _nativeSelectionDesired = NO;
    _nativeTabTapTime = 0;
    _nativePreparedForSelection = NO;
    [self closeEmbeddedNativeTab];
    if (_sourcesOverlayAttached) {
        [self selectHostTabAwayFromSources];
        return;
    }
    UITabBarController *host = [self actualNativeTabHost];
    if (!host) {
        return;
    }
    // UITab path: reselect the previous host tab.
    NSArray *hostTabs = [self nativeTabsOfHost:host];
    id ourTab = [self ourNativeUITabInTabs:hostTabs];
    if (ourTab && [self selectedNativeTabOfHost:host] == ourTab) {
        NSMutableArray *remaining = [hostTabs mutableCopy];
        [remaining removeObject:ourTab];
        if (remaining.count > 0) {
            [self setSelectedNativeTab:
                [self nativeTabRestoreUITabIn:remaining]
                               forHost:host];
        }
        return;
    }
    if (!_nativeTabContainer ||
        host.selectedViewController != _nativeTabContainer) {
        return;
    }
    NSMutableArray<UIViewController *> *controllers =
        [host.viewControllers mutableCopy];
    [controllers removeObject:_nativeTabContainer];
    if (controllers.count > 0) {
        host.selectedViewController =
            [self nativeTabRestoreControllerIn:controllers];
    }
}

- (void)invalidateNativeTabContainerForLanguageChangeReplacingSelected:
    (BOOL)replacingSelected {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self invalidateNativeTabContainerForLanguageChangeReplacingSelected:
                replacingSelected];
        });
        return;
    }
    if (!_nativeTabContainer && !_nativeUITab) {
        return;
    }
    if (_sourcesOverlayAttached) {
        // Overlay rebuild in place: swap the container under
        // the Sources page, preserving the internal page.
        // Without replacingSelected, a visible overlay (the
        // user is in it) keeps the relaunch-note behavior.
        UITabBarController *overlayHost = _hostTabBarController;
        BOOL visible = overlayHost &&
            [self sourcesOverlaySelectedIndexForHost:overlayHost] ==
                (NSInteger)[self
                    sourcesOverlayIndexForHost:overlayHost];
        if (visible && !replacingSelected) {
            return;
        }
        NSUInteger internalIndex = _nativeTabContainer.pluginTabs
            ? _nativeTabContainer.pluginTabs.selectedIndex
            : _nativeTabContainer.initialInternalIndex;
        [self detachSourcesOverlay];
        _nativeTabContainer = nil;
        _nativeUITab = nil;
        LCUpdaterNativeTabViewController *replacement =
            [self makeNativeTabContainer];
        replacement.initialInternalIndex = internalIndex;
        _nativeTabContainer = replacement;
        [self syncSourcesOverlay];
        [self updateBadgeLabel];
        return;
    }
    UITabBarController *host = [self actualNativeTabHost];
    BOOL present = host != nil;
    NSArray *hostTabs = present ? [self nativeTabsOfHost:host] : nil;
    id ourTab = [self ourNativeUITabInTabs:hostTabs];
    BOOL selected = _embeddedOpen ||
        (present && _nativeTabContainer &&
         host.selectedViewController == _nativeTabContainer) ||
        (ourTab && [self selectedNativeTabOfHost:host] == ourTab);
    if (selected && !replacingSelected) {
        return; // user is in it; relaunch-note behavior stands
    }
    NSUInteger internalIndex = _nativeTabContainer.pluginTabs
        ? _nativeTabContainer.pluginTabs.selectedIndex
        : _nativeTabContainer.initialInternalIndex;
    if (_embeddedOpen) {
        // Rebuild in place: swap the container under the dock
        // overlay, preserving the plugin's internal tab.
        UIViewController *root = _embeddedRootViewController;
        [self closeEmbeddedNativeTab];
        _nativeTabContainer = nil;
        _nativeUITab = nil;
        if (root) {
            LCUpdaterNativeTabViewController *replacement =
                [self makeNativeTabContainer];
            replacement.initialInternalIndex = internalIndex;
            _nativeTabContainer = replacement;
            [self openEmbeddedNativeTabInRoot:root];
        }
        [self updateBadgeLabel];
        return;
    }
    if (!present) {
        // Not in any bar we know: drop it; sync re-adds a fresh
        // container/tab (new language) when a host fits again.
        if (_nativeTabContainer.parentViewController) {
            [_nativeTabContainer willMoveToParentViewController:nil];
            [_nativeTabContainer removeFromParentViewController];
        }
        _nativeTabContainer = nil;
        _nativeUITab = nil;
        _nativeSelectionDesired = NO;
        _nativeTabTapTime = 0;
        _nativePreparedForSelection = NO;
        _nativeTabWasPresent = NO;
        return;
    }
    LCUpdaterNativeTabViewController *replacement =
        [self makeNativeTabContainer];
    replacement.initialInternalIndex = internalIndex;
    _hostTabBarController = host; // adopt the actual parent
    _nativePreparedForSelection = NO;
    if (ourTab) {
        // UITab path: replace the tab object at the same index
        // with a fresh one (new-language title; provider
        // returns the replacement container), so a selected
        // tab re-queries its provider instead of keeping the
        // old-language pages.
        _nativeTabContainer = replacement;
        _nativeUITab = nil;
        id freshTab = [self makeNativeUITab];
        NSMutableArray *tabs = [hostTabs mutableCopy];
        NSUInteger tabIndex = [tabs indexOfObject:ourTab];
        if (freshTab && tabIndex != NSNotFound) {
            tabs[tabIndex] = freshTab;
            [self applyNativeTabs:tabs forHost:host animated:NO];
        }
        if (selected && freshTab) {
            _nativeSelectionDesired = YES;
            _nativeTabTapTime = [NSDate timeIntervalSinceReferenceDate];
            [self setSelectedNativeTab:freshTab forHost:host];
        } else {
            _nativeSelectionDesired = NO;
            _nativeTabTapTime = 0;
        }
    } else {
        NSUInteger hostIndex =
            [host.viewControllers indexOfObject:_nativeTabContainer];
        NSMutableArray<UIViewController *> *controllers =
            [host.viewControllers mutableCopy];
        if (hostIndex != NSNotFound) {
            controllers[hostIndex] = replacement;
        }
        _nativeTabContainer = replacement;
        _nativeTabSuppressReaddDepth++;
        @try {
            host.viewControllers = controllers;
        } @finally {
            _nativeTabSuppressReaddDepth--;
        }
        if (selected) {
            _nativeSelectionDesired = YES;
            _nativeTabTapTime = [NSDate timeIntervalSinceReferenceDate];
            host.selectedViewController = replacement;
        } else {
            // Replaced behind the modal / another host tab: do
            // not steal the host selection for a language refresh.
            _nativeSelectionDesired = NO;
            _nativeTabTapTime = 0;
        }
    }
    [self attachNativeTabTapObserver:host];
    [self updateBadgeLabel];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)handleNativeTabBarTap:(UITapGestureRecognizer *)tap {
    UITabBarController *tabs = _hostTabBarController;
    if (_embeddedOpen &&
        (tap.view == tabs.tabBar ||
         tap.view == _embeddedHostTabBarController.tabBar)) {
        // Tapping any host tab while the dock overlay is open
        // returns to that host page.
        [self closeEmbeddedNativeTab];
        return;
    }
    NSArray *hostTabs = [self nativeTabsOfHost:tabs];
    id ourTab = [self ourNativeUITabInTabs:hostTabs];
    BOOL inControllers = _nativeTabContainer &&
        [tabs.viewControllers containsObject:_nativeTabContainer];
    if (!tabs || tap.view != tabs.tabBar ||
        (!inControllers && !ourTab)) {
        return;
    }
    NSUInteger count = ourTab ? hostTabs.count
                              : tabs.viewControllers.count;
    CGFloat width = CGRectGetWidth(tabs.tabBar.bounds);
    if (count == 0 || width <= 0) {
        return;
    }
    CGFloat x = [tap locationInView:tabs.tabBar].x;
    NSInteger segment = -1;
    // Prefer the tab bar's actual button frames (Liquid Glass bars
    // are inset / not full-width); fall back to equal segments.
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    for (UIView *subview in tabs.tabBar.subviews) {
        if ([subview isKindOfClass:[UIControl class]] &&
            CGRectGetWidth(subview.frame) > 30 &&
            CGRectGetHeight(subview.frame) > 20) {
            [buttons addObject:subview];
        }
    }
    if (buttons.count == count) {
        [buttons sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
            CGFloat ax = CGRectGetMidX(a.frame), bx = CGRectGetMidX(b.frame);
            return ax < bx ? NSOrderedAscending
                : (ax > bx ? NSOrderedDescending : NSOrderedSame);
        }];
        CGFloat bestDistance = CGFLOAT_MAX;
        for (NSUInteger i = 0; i < buttons.count; i++) {
            CGFloat distance = fabs(CGRectGetMidX(buttons[i].frame) - x);
            // Inside the button's frame only: nearest-center
            // alone misfires on taps just outside the bar's
            // inset buttons (adjacent host tab boundary).
            if (x >= CGRectGetMinX(buttons[i].frame) &&
                x <= CGRectGetMaxX(buttons[i].frame) &&
                distance < bestDistance) {
                bestDistance = distance;
                segment = (NSInteger)i;
            }
        }
        if (tabs.view.effectiveUserInterfaceLayoutDirection ==
            UIUserInterfaceLayoutDirectionRightToLeft) {
            segment = (NSInteger)count - 1 - segment;
        }
    } else {
        segment = (NSInteger)floor(x / (width / (CGFloat)count));
        segment = MAX(0, MIN(segment, (NSInteger)count - 1));
        if (tabs.view.effectiveUserInterfaceLayoutDirection ==
            UIUserInterfaceLayoutDirectionRightToLeft) {
            segment = (NSInteger)count - 1 - segment;
        }
    }
    NSUInteger nativeIndex = ourTab
        ? [hostTabs indexOfObject:ourTab]
        : [tabs.viewControllers indexOfObject:_nativeTabContainer];
    _nativeSelectionDesired = ((NSUInteger)segment == nativeIndex);
    if (!_nativeSelectionDesired) {
        _nativeTabTapTime = 0;
        _nativeWasSelectedAtBackground = NO;
        [self persistWasSelectedAtBackground:NO];
        _nativeForegroundGuardArmed = NO;
        _nativeForegroundGuardUntil = 0;
    }
    if (_nativeSelectionDesired) {
        _nativeTabTapTime = [NSDate timeIntervalSinceReferenceDate];
        // SwiftUI may reset the selection after this tap; check
        // again on the next runloop turns, not only on the timer.
        dispatch_async(dispatch_get_main_queue(), ^{
            [self syncNativeTab];
        });
    }
}

- (LCUpdaterNativeTabViewController *)makeNativeTabContainer {
    LCUpdaterNativeTabViewController *container =
        [[LCUpdaterNativeTabViewController alloc] init];
    container.restorationIdentifier = @"LCUpdaterNativeTab";
    container.tabBarItem = [[UITabBarItem alloc]
        initWithTitle:LCLocalized(@"Update")
                image:[UIImage systemImageNamed:@"arrow.down.circle.fill"]
                  tag:0];
    __weak typeof(self) weakSelf = self;
    container.onFirstAppear =
        ^(LCUpdaterNativeTabViewController *controller) {
            [weakSelf embedPluginTabsInNativeContainer:controller];
        };
    return container;
}

- (void)embedPluginTabsInNativeContainer:
    (LCUpdaterNativeTabViewController *)container {
    if (container.pluginTabs) {
        return;
    }
    // Native mode: plain page container, no inner tab bar
    // controller at all (beta.13; nested hidden-bar tab
    // controller ghosted stale pages). Four pages switch via
    // a top segmented control; content pins to the container
    // bottom (host safe area excludes the native tab bar).
    LCUpdaterPageContainerViewController *tabs =
        [[LCUpdaterPageContainerViewController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    tabs.viewControllers = [self makePages];
    tabs.additionalSafeAreaInsets = UIEdgeInsetsZero;
    if (container.initialInternalIndex < tabs.viewControllers.count) {
        tabs.selectedIndex = container.initialInternalIndex;
    }
    container.pluginTabs = tabs;
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (UIViewController *page in tabs.viewControllers) {
        UIViewController *root = page;
        if ([page isKindOfClass:[UINavigationController class]]) {
            root = [(UINavigationController *)page viewControllers].firstObject ?: page;
        }
        [titles addObject:root.tabBarItem.title ?: @""];
    }
    UISegmentedControl *switcher =
        [[UISegmentedControl alloc] initWithItems:titles];
    switcher.translatesAutoresizingMaskIntoConstraints = NO;
    [switcher addTarget:container
                 action:@selector(pageSwitcherChanged:)
       forControlEvents:UIControlEventValueChanged];
    container.pageSwitcher = switcher;
    // Tweaks "+" lives beside its search field (beta.15, like
    // Sources), not in the switcher row.
    [container addChildViewController:tabs];
    tabs.view.translatesAutoresizingMaskIntoConstraints = NO;
    [container.view addSubview:tabs.view];
    [container.view addSubview:switcher];
    UILayoutGuide *safe = container.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [switcher.topAnchor constraintEqualToAnchor:safe.topAnchor
                                            constant:8],
        [switcher.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor
                                                constant:16],
        [switcher.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor
                                                 constant:-16],
        [switcher.heightAnchor constraintEqualToConstant:36],
        [tabs.view.topAnchor constraintEqualToAnchor:switcher.bottomAnchor
                                            constant:8],
        [tabs.view.leadingAnchor constraintEqualToAnchor:container.view.leadingAnchor],
        [tabs.view.trailingAnchor constraintEqualToAnchor:container.view.trailingAnchor],
        [tabs.view.bottomAnchor constraintEqualToAnchor:container.view.bottomAnchor],
    ]];
    [tabs didMoveToParentViewController:container];
    [container observePluginTabs];
    [container syncPageSwitcher];
    [self updateBadgeLabel];
    [self prepareManagerForDisplay:tabs];
    _nativePreparedForSelection = YES;
}

/// Remove our tab from a host in whichever form it sits there
/// (viewControllers entry and/or UITab), restoring the
/// previous host selection first so the host never sits on a
/// vanished selection, and restoring any cached Sources /
/// Tweaks tabs the Replace Sources transform filtered out.
/// Container/tab objects are kept for re-adding elsewhere;
/// teardown drops them.
- (void)removeNativeTabFromHost:(UITabBarController *)tabs {
    if (!tabs) {
        return;
    }
    BOOL inControllers = _nativeTabContainer &&
        [tabs.viewControllers containsObject:_nativeTabContainer];
    NSArray *hostTabs = [self nativeTabsOfHost:tabs];
    id ourTab = [self ourNativeUITabInTabs:hostTabs];
    if (!inControllers && !ourTab) {
        // Strip/teardown with our tab already gone but cached
        // Sources/Tweaks still filtered out: restore them
        // alone, never leave host entries missing. Owed is
        // cache-based, not applied-flag-based, so a fallback
        // that failed to restore is completed here too.
        if (hostTabs.count > 0 &&
            [self replacedHostTabsOwedInNativeTabs:hostTabs]) {
            NSMutableArray *restored =
                [self nativeTabsByRestoringReplaced:hostTabs];
            [self applyNativeTabs:restored forHost:tabs animated:NO];
            [self pruneReplacedHostTabsPresentInNativeTabs:
                [self nativeTabsOfHost:tabs]];
        } else if (tabs.viewControllers.count > 0 &&
                   [self replacedHostTabsOwedInControllers:
                       tabs.viewControllers]) {
            NSMutableArray<UIViewController *> *restored =
                [self controllersByRestoringReplaced:
                    tabs.viewControllers];
            _nativeTabSuppressReaddDepth++;
            @try {
                tabs.viewControllers = restored;
            } @finally {
                _nativeTabSuppressReaddDepth--;
            }
            [self pruneReplacedHostTabsPresentInControllers:
                tabs.viewControllers];
        }
        return;
    }
    if (ourTab) {
        NSMutableArray *remaining = [hostTabs mutableCopy];
        [remaining removeObject:ourTab];
        // Restore the filtered Sources/Tweaks at their slots.
        remaining = [self nativeTabsByRestoringReplaced:remaining];
        id selected = [self selectedNativeTabOfHost:tabs];
        id restoreTab = (selected == ourTab && remaining.count > 0)
            ? [self nativeTabRestoreUITabIn:remaining] : nil;
        // Install first: selecting a restored tab that is not
        // in the host yet is rejected/reset by SwiftUI.
        [self applyNativeTabs:remaining forHost:tabs animated:NO];
        if (restoreTab &&
            [[self nativeTabsOfHost:tabs] containsObject:restoreTab]) {
            [self setSelectedNativeTab:restoreTab forHost:tabs];
        }
        [self pruneReplacedHostTabsPresentInNativeTabs:
            [self nativeTabsOfHost:tabs]];
    }
    if (inControllers) {
        NSMutableArray<UIViewController *> *controllers =
            [tabs.viewControllers mutableCopy];
        BOOL wasSelected =
            tabs.selectedViewController == _nativeTabContainer;
        [controllers removeObject:_nativeTabContainer];
        controllers =
            [self controllersByRestoringReplaced:controllers];
        UIViewController *restoreController =
            (wasSelected && controllers.count > 0)
            ? [self nativeTabRestoreControllerIn:controllers] : nil;
        _nativeTabSuppressReaddDepth++;
        @try {
            tabs.viewControllers = controllers;
        } @finally {
            _nativeTabSuppressReaddDepth--;
        }
        // Select only after install (see UITab twin above).
        if (restoreController &&
            [tabs.viewControllers containsObject:restoreController]) {
            tabs.selectedViewController = restoreController;
        }
        [self pruneReplacedHostTabsPresentInControllers:
            tabs.viewControllers];
    }
    _nativeSelectionDesired = NO;
    _nativeTabTapTime = 0;
    _nativePreparedForSelection = NO;
    _nativeTabWasPresent = NO;
    _nativeTabWasSelected = NO;
}

- (void)syncNativeTab {
    if (![NSThread isMainThread] || _nativeSyncInProgress) {
        return;
    }
    _nativeSyncInProgress = YES;
    @try {
        // Disabled steady state: preference re-read at 1Hz is
        // enough (toggle flip also calls reloadOverlayPreference
        // -> sync, but that path must not be throttled away, so
        // only throttle when nothing is installed to clean up
        // and the swizzle gate is already off; a flip ON is
        // picked up within a second, flip OFF has a container).
        NSTimeInterval syncNow =
            [NSDate timeIntervalSinceReferenceDate];
        BOOL overlay = [self sourcesOverlayMode];
        if (!overlay &&
            !atomic_load_explicit(&LCUpdaterNativeTabSwizzleActive,
                                  memory_order_relaxed) &&
            !_nativeTabContainer && !_hostTabBarController &&
            !_embeddedOpen && !_dockButton &&
            syncNow - _lastNativeTabDisabledCheck < 1.0) {
            return;
        }
        _lastNativeTabDisabledCheck = syncNow;
        BOOL enabled = LCUpdaterNativeTabEnabled();
        // Overlay mode: swizzle gate OFF so host tab/selection
        // setters pass through untouched; overlay flag ON so
        // the augmented/guard entry points skip entirely.
        atomic_store_explicit(&LCUpdaterSourcesOverlayActiveFlag,
                              overlay, memory_order_relaxed);
        atomic_store_explicit(&LCUpdaterNativeTabSwizzleActive,
                              enabled && !overlay,
                              memory_order_relaxed);
        if (_entryModeSyncKnown && overlay &&
            !_wasSourcesOverlayMode) {
            // Switched into overlay while running: land the
            // user on the Sources page once the overlay
            // attaches (not on cold start, where the host's
            // own launch tab wins).
            _sourcesOverlaySelectUntil = syncNow + 15.0;
            LCUpdaterLog(@"Sources overlay mode entered");
        } else if (_entryModeSyncKnown && !overlay &&
                   _wasSourcesOverlayMode) {
            LCUpdaterLog(@"Sources overlay mode left");
        }
        _entryModeSyncKnown = YES;
        _wasSourcesOverlayMode = overlay;
        if (!enabled) {
            // Toggle off (or never on): full cleanup, and forget
            // any strip-breaker give-up so re-enabling retries.
            if (_nativeTabContainer || _hostTabBarController ||
                _embeddedOpen || _dockButton) {
                [self teardownNativeTab];
                [_dockButton removeFromSuperview];
                _dockButton = nil;
                _dockLabel = nil;
                _dockBadge = nil;
            }
            [self resetNativeTabCircuitBreaker];
            return;
        }
        if (overlay) {
            [self syncSourcesOverlay];
            return;
        }
        if (_sourcesOverlayAttached ||
            _sourcesOverlayHostController) {
            // Left overlay mode: restore the native Sources
            // page before normal tab injection resumes.
            [self detachSourcesOverlay];
        }
        _sourcesOverlayFallbackActive = NO;
        _sourcesOverlayMissingSince = 0;
        LCUpdaterInstallNativeTabSwizzle();
        if (_embeddedOpen) {
            // Dock overlay owns the container: sync must not
            // re-add it to the host bar (single-container
            // invariant) or count its absence as a strip.
            // Host-tab-switch detection lives in syncNativeDock.
            return;
        }
        if (_nativeTabGivenUp) {
            if ([NSDate timeIntervalSinceReferenceDate] <
                _nativeTabGivenUpUntil) {
                return; // breaker cooling down: dock fallback only
            }
            // Retry instead of giving up for the whole session:
            // beta.6 never showed the tab again after tripping.
            // Keep the give-up count so backoff keeps growing.
            _nativeTabGivenUp = NO;
            _nativeTabGivenUpUntil = 0;
            [_nativeStripTimes removeAllObjects];
        }
        UITabBarController *tabs = [self findNativeHostTabBarController];
        if (tabs) {
            LCUpdaterInstallSelectionGuardForHostClass([tabs class]);
        }
        if (!tabs) {
            // findNativeHostTabBarController logs the throttled
            // candidate picture (counts, known, titles, breaker).
            // Host temporarily not identifiable (guest app, modal,
            // rebuild): keep the container for re-adding, and do
            // not count this as a strip.
            _nativeTabWasPresent = NO;
            return;
        }
        if (_hostTabBarController && _hostTabBarController != tabs) {
            [self removeNativeTabFromHost:_hostTabBarController];
            [self detachNativeTabTapObserver:_hostTabBarController];
            _nativeTabWasPresent = NO;
        }
        _hostTabBarController = tabs;
        [self attachNativeTabTapObserver:tabs];
        NSArray *hostTabs = [self nativeTabsOfHost:tabs];
        id ourTab = [self ourNativeUITabInTabs:hostTabs];
        BOOL presentInControllers = _nativeTabContainer &&
            [tabs.viewControllers containsObject:_nativeTabContainer];
        BOOL present = presentInControllers || ourTab != nil;
        NSUInteger effectiveCount = MAX(
            MAX(tabs.viewControllers.count, tabs.tabBar.items.count),
            hostTabs.count);
        NSUInteger rawHostCount = LCUpdaterNativeTabHostTabCount(
            tabs.viewControllers.count,
            MAX(tabs.tabBar.items.count, hostTabs.count), present);
        // Replace Sources in effect (or about to apply):
        // reconcile counts the host tabs that remain after
        // the transform (Sources slot ours, Tweaks removed),
        // so a 5-tab host can replace instead of refusing a
        // hidden sixth, a transformed Update/Apps/Settings
        // bar counts 2, and ours stripped from it still
        // counts 2 (re-add allowed). Removable tabs only
        // count while the transform is wanted or applied;
        // in plain Native Tab mode nothing is subtracted.
        BOOL sourcesPresent =
            [self sourcesIndexInNativeTabs:hostTabs] != NSNotFound ||
            [self sourcesIndexInControllers:tabs.viewControllers] !=
                NSNotFound;
        BOOL tweaksPresent =
            [self tweaksIndexInNativeTabs:hostTabs] != NSNotFound ||
            [self tweaksIndexInControllers:tabs.viewControllers] !=
                NSNotFound;
        NSUInteger removablePresent =
            (_replaceSourcesApplied || [self replaceSourcesWanted])
                ? (sourcesPresent ? 1 : 0) + (tweaksPresent ? 1 : 0)
                : 0;
        NSUInteger hostCount =
            LCUpdaterReplaceSourcesEffectiveHostCount(
                rawHostCount, removablePresent);
        // Injection mode: real UIKit tab list -> viewControllers;
        // SwiftUI vc==0 with [UITab] -> UITab; neither -> dock.
        BOOL useUITab = !presentInControllers &&
            !LCUpdaterNativeTabInjectionSupported(
                tabs.viewControllers.count) &&
            hostTabs.count >= 2;
        if ((!present && !useUITab &&
             !LCUpdaterNativeTabInjectionSupported(
                 tabs.viewControllers.count)) ||
            (presentInControllers &&
             tabs.viewControllers.count < 2 && !ourTab)) {
            // Vc==0 SwiftUI host and no usable [UITab] API
            // (pre-iOS18 / tabs unreadable): injection refused
            // (installing @[container] could hijack the SwiftUI
            // tabs); the dock fallback is the visible entry.
            if (presentInControllers) {
                [self removeNativeTabFromHost:tabs];
            }
            _nativeTabWasPresent = NO;
            NSTimeInterval vc0Now =
                [NSDate timeIntervalSinceReferenceDate];
            if (vc0Now - _lastVc0DiagLog >= 30.0) {
                _lastVc0DiagLog = vc0Now;
                LCUpdaterLog(@"Native tab injection unsupported: "
                             @"vc0-swiftui items=%lu tabs=%lu, "
                             @"dock fallback",
                             (unsigned long)tabs.tabBar.items.count,
                             (unsigned long)hostTabs.count);
            }
            return;
        }
        NSTimeInterval presentNow =
            [NSDate timeIntervalSinceReferenceDate];
        if (LCUpdaterNativeTabRebuildStormTripped(_nativeRebuildTimes,
                                                  presentNow)) {
            _nativeTabGivenUp = YES;
            _nativeTabGiveUpCount++;
            NSTimeInterval delay =
                LCUpdaterNativeTabBreakerRetryDelay(_nativeTabGiveUpCount);
            _nativeTabGivenUpUntil = presentNow + delay;
            LCUpdaterLog(@"Native tab rebuild storm breaker tripped, "
                         @"retry in %.0fs", delay);
            [_nativeRebuildTimes removeAllObjects];
            [self teardownNativeTab];
            return;
        }
        if (present) {
            if (_nativeTabPresentSince == 0) {
                _nativeTabPresentSince = presentNow;
            } else if (presentNow - _nativeTabPresentSince > 60.0 &&
                       (_nativeTabGiveUpCount > 0 ||
                        _nativeStripTimes.count > 0)) {
                // Continuously present for 60s (not merely 60s
                // since the last strip, which a cooldown or a
                // guest-app detour would satisfy on the first
                // tick back): backoff and strip history reset.
                _nativeTabGiveUpCount = 0;
                [_nativeStripTimes removeAllObjects];
                [_nativeRebuildTimes removeAllObjects];
            }
        } else {
            _nativeTabPresentSince = 0;
        }
        if (present &&
            syncNow - _lastReplaceSourcesAttempt >= 1.0) {
            // Mode reconcile: entry mode flipped while our tab
            // is already in the bar. Replace wanted + Sources
            // or Tweaks still there -> apply the transform
            // (Update in the Sources slot, Tweaks removed).
            // Replace not wanted + cached tabs still missing
            // -> restore Sources+Tweaks, ours moves to the
            // end (Native Tab, 5 tabs). Throttled: a host
            // that ignores the apply must not be fought every
            // 0.15s tick; failure latches ineffective
            // (replace direction, plain fifth-tab fallback)
            // or retries at ~5s (restore direction).
            BOOL wantReplace = [self replaceSourcesWanted];
            if (ourTab) {
                BOOL filteredPresent =
                    [self sourcesIndexInNativeTabs:hostTabs] !=
                        NSNotFound ||
                    [self tweaksIndexInNativeTabs:hostTabs] !=
                        NSNotFound;
                if (wantReplace && filteredPresent) {
                    _lastReplaceSourcesAttempt = syncNow;
                    BOOL wasSelected =
                        [self selectedNativeTabOfHost:tabs] == ourTab;
                    NSArray *newTabs =
                        [self nativeTabsByInstallingOurTab:ourTab
                                                  intoTabs:hostTabs
                                                   forHost:tabs];
                    BOOL kept = [self applyNativeTabs:newTabs
                                              forHost:tabs
                                             animated:NO];
                    NSArray *after = [self nativeTabsOfHost:tabs];
                    if (!kept ||
                        [self sourcesIndexInNativeTabs:after] !=
                            NSNotFound ||
                        [self tweaksIndexInNativeTabs:after] !=
                            NSNotFound) {
                        // Fallback: plain fifth tab, Sources
                        // and Tweaks restored, experiment
                        // latched off until the mode flips
                        // again. Selection on a restored tab
                        // is kept by identity; ours reselected
                        // only if it was selected before.
                        _replaceSourcesIneffective = YES;
                        _replaceSourcesApplied = NO;
                        NSMutableArray *fallback =
                            [after mutableCopy] ?: [NSMutableArray array];
                        id existing =
                            [self ourNativeUITabInTabs:fallback];
                        if (existing) {
                            [fallback removeObject:existing];
                        }
                        fallback =
                            [self nativeTabsByRestoringReplaced:fallback];
                        [fallback addObject:ourTab];
                        [self applyNativeTabs:fallback
                                      forHost:tabs animated:NO];
                        [self pruneReplacedHostTabsPresentInNativeTabs:
                            [self nativeTabsOfHost:tabs]];
                        if (wasSelected) {
                            [self setSelectedNativeTab:ourTab
                                               forHost:tabs];
                        }
                        LCUpdaterLog(@"Replace Sources Tab failed, "
                                     @"falling back to fifth tab");
                    } else {
                        LCUpdaterLog(@"Replace Sources Tab applied "
                                     @"(tabs %lu)",
                                     (unsigned long)after.count);
                        if (wasSelected) {
                            [self setSelectedNativeTab:ourTab
                                               forHost:tabs];
                        }
                    }
                    hostTabs = [self nativeTabsOfHost:tabs];
                    ourTab = [self ourNativeUITabInTabs:hostTabs];
                    present = ourTab != nil;
                } else if (!wantReplace &&
                           [self replacedHostTabsOwedInNativeTabs:
                               hostTabs]) {
                    _lastReplaceSourcesAttempt = syncNow;
                    BOOL wasSelected =
                        [self selectedNativeTabOfHost:tabs] == ourTab;
                    NSMutableArray *restored =
                        [hostTabs mutableCopy];
                    [restored removeObject:ourTab];
                    restored =
                        [self nativeTabsByRestoringReplaced:restored];
                    [restored addObject:ourTab];
                    BOOL kept = [self applyNativeTabs:restored
                                              forHost:tabs
                                             animated:NO];
                    [self pruneReplacedHostTabsPresentInNativeTabs:
                        [self nativeTabsOfHost:tabs]];
                    if (kept && !_replacedHostTabs) {
                        LCUpdaterLog(@"Replace Sources Tab off, "
                                     @"Sources+Tweaks restored");
                        if (wasSelected) {
                            [self setSelectedNativeTab:ourTab
                                               forHost:tabs];
                        }
                    } else {
                        // Host ignored (part of) the restore:
                        // cache keeps what is still missing,
                        // retry at ~5s, not every tick.
                        _lastReplaceSourcesAttempt = syncNow + 4.0;
                    }
                    hostTabs = [self nativeTabsOfHost:tabs];
                    ourTab = [self ourNativeUITabInTabs:hostTabs];
                    present = ourTab != nil;
                }
            } else if (presentInControllers) {
                BOOL filteredPresent =
                    [self sourcesIndexInControllers:
                        tabs.viewControllers] != NSNotFound ||
                    [self tweaksIndexInControllers:
                        tabs.viewControllers] != NSNotFound;
                if (wantReplace && filteredPresent) {
                    _lastReplaceSourcesAttempt = syncNow;
                    BOOL wasSelected = tabs.selectedViewController ==
                        _nativeTabContainer;
                    _nativeTabSuppressReaddDepth++;
                    @try {
                        tabs.viewControllers =
                            [self controllersByInstallingContainer:
                                _nativeTabContainer
                                intoControllers:tabs.viewControllers
                                        forHost:tabs];
                    } @finally { _nativeTabSuppressReaddDepth--; }
                    if ([self sourcesIndexInControllers:
                            tabs.viewControllers] != NSNotFound ||
                        [self tweaksIndexInControllers:
                            tabs.viewControllers] != NSNotFound ||
                        ![tabs.viewControllers
                            containsObject:_nativeTabContainer]) {
                        _replaceSourcesIneffective = YES;
                        _replaceSourcesApplied = NO;
                        NSMutableArray<UIViewController *> *fallback =
                            [tabs.viewControllers mutableCopy];
                        [fallback removeObject:_nativeTabContainer];
                        fallback =
                            [self controllersByRestoringReplaced:fallback];
                        [fallback addObject:_nativeTabContainer];
                        _nativeTabSuppressReaddDepth++;
                        @try { tabs.viewControllers = fallback; }
                        @finally { _nativeTabSuppressReaddDepth--; }
                        [self pruneReplacedHostTabsPresentInControllers:
                            tabs.viewControllers];
                        if (wasSelected &&
                            [tabs.viewControllers
                                containsObject:_nativeTabContainer]) {
                            tabs.selectedViewController =
                                _nativeTabContainer;
                        }
                        LCUpdaterLog(@"Replace Sources Tab failed "
                                     @"(vc), falling back");
                    } else if (wasSelected) {
                        tabs.selectedViewController =
                            _nativeTabContainer;
                    }
                    present = [tabs.viewControllers
                        containsObject:_nativeTabContainer];
                } else if (!wantReplace &&
                           [self replacedHostTabsOwedInControllers:
                               tabs.viewControllers]) {
                    _lastReplaceSourcesAttempt = syncNow;
                    BOOL wasSelected = tabs.selectedViewController ==
                        _nativeTabContainer;
                    NSMutableArray<UIViewController *> *restored =
                        [tabs.viewControllers mutableCopy];
                    [restored removeObject:_nativeTabContainer];
                    restored =
                        [self controllersByRestoringReplaced:restored];
                    [restored addObject:_nativeTabContainer];
                    _nativeTabSuppressReaddDepth++;
                    @try { tabs.viewControllers = restored; }
                    @finally { _nativeTabSuppressReaddDepth--; }
                    [self pruneReplacedHostTabsPresentInControllers:
                        tabs.viewControllers];
                    if (!_replacedHostTabs) {
                        if (wasSelected) {
                            tabs.selectedViewController =
                                _nativeTabContainer;
                        }
                    } else {
                        _lastReplaceSourcesAttempt = syncNow + 4.0;
                    }
                    present = [tabs.viewControllers
                        containsObject:_nativeTabContainer];
                }
            }
        }
        if (!present && _nativeTabWasPresent &&
            (_nativeTabContainer || _nativeUITab) &&
            hostCount < 5) {
            // We put it there and it vanished without our removal:
            // SwiftUI stripped the unknown tab. Count strips in a
            // trailing window; repeated stripping trips the
            // breaker instead of add/strip fighting forever.
            NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
            if (!_nativeStripTimes) {
                _nativeStripTimes = [NSMutableArray array];
            }
            _nativeTabLastStripTime = now;
            [_nativeStripTimes addObject:@(now)];
            while (_nativeStripTimes.count > 0 &&
                   now - _nativeStripTimes.firstObject.doubleValue > 10.0) {
                [_nativeStripTimes removeObjectAtIndex:0];
            }
            if (_nativeTabWasSelected && !_badgeRefreshPending &&
                ![self externalModalUpForHost:tabs]) {
                // Strip while the user was inside our tab is not a
                // programmatic switch away: re-stamp desire so the
                // re-added tab also restores selection instead of
                // kicking the user back to the previous host tab.
                // Not during an install handoff or under a modal:
                // those cleared desire on purpose.
                _nativeSelectionDesired = YES;
                _nativeTabTapTime = now;
            }
            LCUpdaterLog(@"Native tab stripped by host (%lu in window, "
                         @"host tabs %lu, breaker trips %lu)",
                         (unsigned long)_nativeStripTimes.count,
                         (unsigned long)hostCount,
                         (unsigned long)_nativeTabGiveUpCount);
            if (LCUpdaterNativeTabStripBreakerTripped(_nativeStripTimes, now)) {
                _nativeTabGivenUp = YES;
                _nativeTabGiveUpCount++;
                NSTimeInterval delay =
                    LCUpdaterNativeTabBreakerRetryDelay(_nativeTabGiveUpCount);
                _nativeTabGivenUpUntil = now + delay;
                LCUpdaterLog(@"Native tab breaker tripped, retry in %.0fs",
                             delay);
                [self teardownNativeTab];
                return;
            }
        }
        (void)effectiveCount;
        LCUpdaterNativeTabAction action =
            LCUpdaterNativeTabReconcileAction(enabled, present, hostCount);
        if (action == LCUpdaterNativeTabActionRemove) {
            // Host grew to five while ours was present (or the
            // preference flipped between checks): remove ours
            // cleanly instead of orphaning a hidden sixth tab.
            [self teardownNativeTab];
            return;
        } else if (action == LCUpdaterNativeTabActionAdd) {
            if (_lastReplaceSourcesAttempt > syncNow) {
                _nativeTabWasPresent = NO;
                return;
            }
            BOOL freshContainer = !_nativeTabContainer;
            if (freshContainer) {
                _nativeTabContainer = [self makeNativeTabContainer];
                // A fresh container (enable / re-enable) never
                // selects: no stale desire may steal selection.
                // Re-adding an existing container after a strip
                // keeps a still-fresh tap desire, expiry-guarded
                // by the re-assert check below.
                _nativeSelectionDesired = NO;
                _nativeTabTapTime = 0;
            }
            UITabBarController *previousHost = [self actualNativeTabHost];
            if (previousHost && previousHost != tabs) {
                // Removal clears desire; a strip restamp from
                // above must survive the move to the new host.
                BOOL desired = _nativeSelectionDesired;
                NSTimeInterval tapTime = _nativeTabTapTime;
                [self removeNativeTabFromHost:previousHost];
                [self detachNativeTabTapObserver:previousHost];
                _nativeSelectionDesired = desired;
                _nativeTabTapTime = tapTime;
            }
            if (useUITab) {
                id tab = [self makeNativeUITab];
                if (!tab) {
                    return; // dock fallback covers this tick
                }
                NSArray *newTabs =
                    [self nativeTabsByInstallingOurTab:tab
                                              intoTabs:hostTabs
                                               forHost:tabs];
                BOOL attemptedReplace = _replaceSourcesApplied;
                BOOL kept = [self applyNativeTabs:newTabs
                                          forHost:tabs
                                         animated:NO];
                NSArray *afterAdd = [self nativeTabsOfHost:tabs];
                if (kept && attemptedReplace &&
                    ([self sourcesIndexInNativeTabs:afterAdd] !=
                         NSNotFound ||
                     [self tweaksIndexInNativeTabs:afterAdd] !=
                         NSNotFound)) {
                    // Host kept Sources and/or Tweaks alongside
                    // ours: the transform did not take (fully
                    // or partly). Latch the experiment off and
                    // normalize to the plain fifth tab with
                    // both host tabs restored, instead of
                    // leaving a half-transformed bar.
                    _replaceSourcesIneffective = YES;
                    _replaceSourcesApplied = NO;
                    NSMutableArray *fallback =
                        [afterAdd mutableCopy] ?: [NSMutableArray array];
                    id existing =
                        [self ourNativeUITabInTabs:fallback];
                    if (existing) {
                        [fallback removeObject:existing];
                    }
                    fallback =
                        [self nativeTabsByRestoringReplaced:fallback];
                    [fallback addObject:tab];
                    kept = [self applyNativeTabs:fallback
                                         forHost:tabs animated:NO];
                    [self pruneReplacedHostTabsPresentInNativeTabs:
                        [self nativeTabsOfHost:tabs]];
                    LCUpdaterLog(@"Replace Sources Tab ignored by "
                                 @"host, keeping fifth tab");
                }
                if (!kept && attemptedReplace) {
                    // Ours dropped AND Sources/Tweaks filtered:
                    // restore both with a plain append before
                    // giving up to the dock — never leave host
                    // entries missing.
                    _replaceSourcesIneffective = YES;
                    _replaceSourcesApplied = NO;
                    NSMutableArray *fallback =
                        [hostTabs mutableCopy] ?: [NSMutableArray array];
                    id existing =
                        [self ourNativeUITabInTabs:fallback];
                    if (existing) {
                        [fallback removeObject:existing];
                    }
                    fallback =
                        [self nativeTabsByRestoringReplaced:fallback];
                    [fallback addObject:tab];
                    kept = [self applyNativeTabs:fallback
                                         forHost:tabs animated:NO];
                    [self pruneReplacedHostTabsPresentInNativeTabs:
                        [self nativeTabsOfHost:tabs]];
                    if (kept) {
                        LCUpdaterLog(@"Replace Sources Tab failed "
                                     @"on add, fifth tab fallback");
                    }
                }
                if (!kept) {
                    _nativeTabWasPresent = NO;
                    _lastReplaceSourcesAttempt = syncNow + 4.0;
                    if (syncNow - _lastNativeDropLog >= 30.0) {
                        _lastNativeDropLog = syncNow;
                        LCUpdaterLog(@"Native tab UITab dropped by host "
                                     @"on apply (host tabs %lu)",
                                     (unsigned long)hostCount);
                    }
                    return;
                }
                ourTab = tab;
                LCUpdaterLog(@"Native tab added via UITab "
                             @"(host tabs %lu)",
                             (unsigned long)hostCount);
            } else {
                BOOL attemptedReplace = NO;
                _nativeTabSuppressReaddDepth++;
                @try {
                    tabs.viewControllers =
                        [self controllersByInstallingContainer:
                            _nativeTabContainer
                            intoControllers:tabs.viewControllers
                                    forHost:tabs];
                    attemptedReplace = _replaceSourcesApplied;
                } @finally { _nativeTabSuppressReaddDepth--; }
                if (attemptedReplace &&
                    ([self sourcesIndexInControllers:
                         tabs.viewControllers] != NSNotFound ||
                     [self tweaksIndexInControllers:
                         tabs.viewControllers] != NSNotFound ||
                     ![tabs.viewControllers
                         containsObject:_nativeTabContainer])) {
                    // Transform ignored/partly taken, or ours
                    // dropped with Sources/Tweaks filtered:
                    // latch off, restore both, plain append.
                    _replaceSourcesIneffective = YES;
                    _replaceSourcesApplied = NO;
                    NSMutableArray<UIViewController *> *fallback =
                        [tabs.viewControllers mutableCopy];
                    [fallback removeObject:_nativeTabContainer];
                    fallback =
                        [self controllersByRestoringReplaced:fallback];
                    [fallback addObject:_nativeTabContainer];
                    _nativeTabSuppressReaddDepth++;
                    @try { tabs.viewControllers = fallback; }
                    @finally { _nativeTabSuppressReaddDepth--; }
                    [self pruneReplacedHostTabsPresentInControllers:
                        tabs.viewControllers];
                    LCUpdaterLog(@"Replace Sources Tab ignored by "
                                 @"host (vc), keeping fifth tab");
                }
                if (![tabs.viewControllers
                        containsObject:_nativeTabContainer]) {
                    _nativeTabWasPresent = NO;
                    _lastReplaceSourcesAttempt = syncNow + 4.0;
                    if (syncNow - _lastNativeDropLog >= 30.0) {
                        _lastNativeDropLog = syncNow;
                        LCUpdaterLog(@"Native tab dropped by host "
                                     @"on add (host tabs %lu)",
                                     (unsigned long)hostCount);
                    }
                    return;
                }
                LCUpdaterLog(@"Native tab added (host tabs %lu)",
                             (unsigned long)hostCount);
            }
            present = YES;
            [self updateBadgeLabel];
        }
        _nativeTabWasPresent = present;
        if (!present) {
            return;
        }
        [self attachNativeTabTapObserver:tabs];
        id selectedTab = [self selectedNativeTabOfHost:tabs];
        _nativeTabWasSelected =
            (_nativeTabContainer &&
             tabs.selectedViewController == _nativeTabContainer) ||
            (ourTab && selectedTab == ourTab);
        if (_nativeTabWasSelected) {
            // Provider-built container may not have appeared
            // through viewWillAppear yet in every SwiftUI
            // hosting shape; embedding is idempotent.
            if (_nativeTabContainer &&
                !_nativeTabContainer.pluginTabs) {
                [self embedPluginTabsInNativeContainer:
                    _nativeTabContainer];
            }
            // Desire is stamped only by an actual tap on our
            // segment (or a language rebuild), never refreshed
            // here: otherwise a later programmatic/VoiceOver
            // switch away would look like a fresh tap and be
            // fought. Arrival itself needs no re-assert.
            if (_nativeTabContainer.pluginTabs &&
                !_nativePreparedForSelection) {
                [self prepareManagerForDisplay:_nativeTabContainer.pluginTabs];
                _nativePreparedForSelection = YES;
            }
            return;
        }
        _nativePreparedForSelection = NO;
        if (tabs.selectedViewController &&
            tabs.selectedViewController != _nativeTabContainer) {
            _lastHostTabIndex = tabs.selectedIndex;
            _lastHostTabController = tabs.selectedViewController;
        }
        if (selectedTab && selectedTab != ourTab) {
            _lastHostUITab = selectedTab;
            NSUInteger selectedIndex =
                [hostTabs indexOfObject:selectedTab];
            if (selectedIndex != NSNotFound) {
                _lastHostUITabIndex = (NSInteger)selectedIndex;
            }
        }
        if ([self externalModalUpForHost:tabs]) {
            // An external modal (floating-entry sheet / host
            // sheet) owns the UI: never move host selection
            // underneath it. It wins over a fresh tap desire.
            // An internal sheet (presented from the native
            // container) is NOT external: the user is inside
            // Update, so protection stays and selection is
            // re-asserted behind the sheet instead of dropping
            // to Apps.
            _nativeSelectionDesired = NO;
            _nativeTabTapTime = 0;
            return;
        }
        if ([self internalNativeSheetUp] && !_badgeRefreshPending) {
            // Internal sheet up proves the user is in Update;
            // keep desire fresh so a SwiftUI reset behind the
            // sheet is pulled back, however old the last tap is.
            _nativeSelectionDesired = YES;
            _nativeTabTapTime = [NSDate timeIntervalSinceReferenceDate];
        }
        NSTimeInterval desireAge =
            [NSDate timeIntervalSinceReferenceDate] - _nativeTabTapTime;
        if (_badgeRefreshPending) {
            // Install handoff owns the host selection (Apps /
            // install UI); never pull back to Update behind it.
            // Desire is dropped, not deferred: after the install
            // lands the user stays where LiveContainer put them.
            _nativeSelectionDesired = NO;
            _nativeTabTapTime = 0;
        } else if (LCUpdaterNativeTabShouldReassertSelection(
                enabled, present, _nativeSelectionDesired, NO, desireAge)) {
            if (ourTab) {
                [self setSelectedNativeTab:ourTab forHost:tabs];
            } else {
                tabs.selectedViewController = _nativeTabContainer;
            }
        } else if (_nativeSelectionDesired) {
            // Desire expired: the switch away was programmatic or
            // VoiceOver (no tap on our segment) and wins.
            _nativeSelectionDesired = NO;
            _nativeTabTapTime = 0;
        }
    } @finally {
        _nativeSyncInProgress = NO;
    }
}

#pragma mark - Sources Overlay entry (beta.20, experimental)

// No tab is injected in this mode and no selection setter is
// redirected: the plugin container becomes a child view
// controller of the host's own Sources page, covering it
// with an opaque view. The host (SwiftUI TabView) keeps
// owning tab selection, so foreground return cannot flash
// Apps the way the injected-tab modes could. Leaving the
// mode detaches the container and restores the native
// Sources page (nav items / search / badge) verbatim. If no
// Sources page exists (secondary LiveContainer) the dock
// fallback is the entry, exactly as in Native Tab mode.

- (BOOL)sourcesOverlayMode {
    return LCUpdaterSourcesOverlayEnabled();
}

/// Index of the host Sources tab across representations:
/// [UITab] titles first (SwiftUI vc==0 host), then
/// viewControllers, then tab-bar items. NSNotFound when no
/// Sources tab is identifiable.
- (NSUInteger)sourcesOverlayIndexForHost:
    (UITabBarController *)host {
    if (!host) {
        return NSNotFound;
    }
    NSUInteger index =
        [self sourcesIndexInNativeTabs:
            [self nativeTabsOfHost:host]];
    if (index != NSNotFound) {
        return index;
    }
    index = [self sourcesIndexInControllers:
        host.viewControllers];
    if (index != NSNotFound) {
        return index;
    }
    NSArray<UITabBarItem *> *items = host.tabBar.items;
    for (NSUInteger i = 0; i < items.count; i++) {
        if ([self isSourcesNativeTabTitle:items[i].title]) {
            return i;
        }
    }
    return NSNotFound;
}

/// Host selected tab index across representations, or -1.
/// selectedTab (UITab) wins, then the tab bar's selected
/// item, then selectedIndex for a real UIKit tab list
/// (meaningless on a vc==0 SwiftUI host).
- (NSInteger)sourcesOverlaySelectedIndexForHost:
    (UITabBarController *)host {
    if (!host) {
        return -1;
    }
    NSArray *tabs = [self nativeTabsOfHost:host];
    id selectedTab = [self selectedNativeTabOfHost:host];
    if (selectedTab && tabs.count > 0) {
        NSUInteger index = [tabs indexOfObject:selectedTab];
        if (index != NSNotFound) {
            return (NSInteger)index;
        }
    }
    UITabBarItem *item = host.tabBar.selectedItem;
    if (item && host.tabBar.items.count > 0) {
        NSUInteger index =
            [host.tabBar.items indexOfObject:item];
        if (index != NSNotFound) {
            return (NSInteger)index;
        }
    }
    if (host.viewControllers.count > 0 &&
        host.selectedIndex != NSNotFound) {
        return (NSInteger)host.selectedIndex;
    }
    return -1;
}

/// Move host selection off the Sources tab (close / install
/// handoff): first tab that is not Sources, preferring the
/// previously recorded host tab when it is not Sources.
- (void)selectHostTabAwayFromSources {
    UITabBarController *host = _hostTabBarController;
    if (!host) {
        return;
    }
    NSUInteger sourcesIndex =
        [self sourcesOverlayIndexForHost:host];
    if ([self sourcesOverlaySelectedIndexForHost:host] !=
        (NSInteger)sourcesIndex) {
        return; // not on Sources (or index unknown)
    }
    NSArray *tabs = [self nativeTabsOfHost:host];
    if (tabs.count > 1) {
        id target = nil;
        if (_lastHostUITab &&
            [tabs containsObject:_lastHostUITab] &&
            [tabs indexOfObject:_lastHostUITab] !=
                sourcesIndex) {
            target = _lastHostUITab;
        } else {
            for (NSUInteger i = 0; i < tabs.count; i++) {
                if (i != sourcesIndex) {
                    target = tabs[i];
                    break;
                }
            }
        }
        if (target) {
            [self setSelectedNativeTab:target forHost:host];
        }
        return;
    }
    if (host.viewControllers.count > 1) {
        for (NSUInteger i = 0;
             i < host.viewControllers.count; i++) {
            if (i != sourcesIndex &&
                host.viewControllers[i] !=
                    (UIViewController *)_nativeTabContainer) {
                host.selectedIndex = i;
                return;
            }
        }
    }
}

- (void)logSourcesOverlayDiag:(NSString *)signature {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - _lastSourcesOverlayDiagLog < 10.0 ||
        [signature isEqualToString:
            _lastSourcesOverlayDiagSignature]) {
        return;
    }
    _lastSourcesOverlayDiagLog = now;
    _lastSourcesOverlayDiagSignature = signature;
    LCUpdaterLog(@"Sources overlay diag: %@", signature);
}

/// Entering overlay with an injected tab still in the host
/// (mode switch): remove it (restoring any Replace Sources
/// cache), drop the UITab, clear desire/guard. The container
/// object is kept so plugin page state survives the switch.
- (void)teardownInjectedTabKeepingContainerForOverlay {
    UITabBarController *actualHost = [self actualNativeTabHost];
    BOOL injected = actualHost != nil ||
        (_nativeTabContainer &&
         _hostTabBarController &&
         [_hostTabBarController.viewControllers
             containsObject:_nativeTabContainer]) ||
        [self nativeUITabPresentInHost:_hostTabBarController] ||
        [self replacedHostTabOfKind:
            LCUpdaterReplacedHostTabKindSources] != nil ||
        (_replacedHostTabs.count > 0 &&
         !LCUpdaterSourcesOverlayHideTweaksEnabled());
    if (!injected && !_nativeUITab) {
        return;
    }
    if (_hostTabBarController) {
        [self removeNativeTabFromHost:_hostTabBarController];
        [self detachNativeTabTapObserver:_hostTabBarController];
    }
    if (actualHost && actualHost != _hostTabBarController) {
        [self removeNativeTabFromHost:actualHost];
        [self detachNativeTabTapObserver:actualHost];
    }
    if (_nativeTabContainer.parentViewController &&
        !_sourcesOverlayAttached) {
        [_nativeTabContainer willMoveToParentViewController:nil];
        [_nativeTabContainer.view removeFromSuperview];
        [_nativeTabContainer removeFromParentViewController];
    }
    _nativeUITab = nil;
    if (!LCUpdaterSourcesOverlayHideTweaksEnabled()) {
        _replacedHostTabs = nil;
    }
    _replaceSourcesApplied = NO;
    _replaceSourcesIneffective = NO;
    _nativeSelectionDesired = NO;
    _nativeTabTapTime = 0;
    _nativeForegroundGuardArmed = NO;
    _nativeForegroundGuardUntil = 0;
    _nativeWasSelectedAtBackground = NO;
    [self persistWasSelectedAtBackground:NO];
    _nativeTabWasPresent = NO;
    _nativeTabWasSelected = NO;
    LCUpdaterLog(@"Sources overlay: injected tab removed");
}

/// Never attach to our own controllers, the modal manager,
/// a tab bar controller, or a presented (sheet) subtree.
- (BOOL)isOwnSourcesOverlayCandidate:
    (UIViewController *)controller {
    if (!controller ||
        controller == (UIViewController *)_nativeTabContainer ||
        controller == (UIViewController *)_modalTabController ||
        [controller isKindOfClass:[UITabBarController class]] ||
        [controller isKindOfClass:
            [LCUpdaterNativeTabViewController class]] ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterRoot"] ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterNativeTab"]) {
        return YES;
    }
    for (UIViewController *ancestor = controller;
         ancestor; ancestor = ancestor.parentViewController) {
        if (ancestor ==
                (UIViewController *)_nativeTabContainer ||
            ancestor == (UIViewController *)_modalTabController ||
            ancestor.presentingViewController) {
            return YES;
        }
    }
    return NO;
}

/// Attach target for a tab-page controller: a navigation
/// controller unwraps to its root page, so a pushed native
/// detail still covers the overlay and Back returns to it.
- (UIViewController *)sourcesOverlayAttachTargetFor:
    (UIViewController *)controller {
    if ([controller isKindOfClass:
            [UINavigationController class]]) {
        UIViewController *root =
            ((UINavigationController *)controller)
                .viewControllers.firstObject;
        return root ?: controller;
    }
    return controller;
}

/// Bounded child-controller search for a title-identified
/// Sources page (retained by SwiftUI even when another tab
/// is selected, which lets us pre-attach with no flash on
/// the first Sources tap). Prefer an in-window candidate,
/// then the shallowest.
- (void)collectSourcesOverlayCandidatesIn:
    (UIViewController *)controller
    into:(NSMutableArray<UIViewController *> *)out
    depth:(NSUInteger)depth
    budget:(NSUInteger *)budget {
    if (!controller || depth > 12 || *budget == 0) {
        return;
    }
    (*budget)--;
    // Prune only our own subtree / presented sheets; tab
    // bar and navigation controllers are containers to
    // descend through, never candidates themselves.
    if (controller ==
            (UIViewController *)_nativeTabContainer ||
        controller == (UIViewController *)_modalTabController ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterRoot"] ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterNativeTab"] ||
        controller.presentingViewController) {
        return;
    }
    if (![controller isKindOfClass:[UITabBarController class]] &&
        ![controller isKindOfClass:
            [UINavigationController class]] &&
        [self isSourcesHostController:controller]) {
        UIViewController *target =
            [self sourcesOverlayAttachTargetFor:controller];
        if (![self isOwnSourcesOverlayCandidate:target] &&
            ![out containsObject:target]) {
            [out addObject:target];
        }
    }
    for (UIViewController *child in
         controller.childViewControllers) {
        [self collectSourcesOverlayCandidatesIn:child
                                           into:out
                                          depth:depth + 1
                                         budget:budget];
        if (*budget == 0) {
            return;
        }
    }
}

/// Discover the host Sources page controller. Order:
/// 1. viewControllers[sourcesIndex] (real UIKit tab list);
/// 2. the selected page when Sources is selected (the
///    selected hosting controller IS the Sources page even
///    when its title is unreadable — SwiftUI vc==0 host);
/// 3. title-identified retained page in the child tree.
- (UIViewController *)findSourcesOverlayHostControllerForHost:
    (UITabBarController *)host
    sourcesIndex:(NSUInteger)sourcesIndex
    selectedIndex:(NSInteger)selectedIndex {
    if (sourcesIndex < host.viewControllers.count) {
        UIViewController *target =
            [self sourcesOverlayAttachTargetFor:
                host.viewControllers[sourcesIndex]];
        if (![self isOwnSourcesOverlayCandidate:target]) {
            return target;
        }
    }
    if (selectedIndex == (NSInteger)sourcesIndex) {
        UIViewController *selected = host.selectedViewController;
        if (selected && selected != host) {
            UIViewController *target =
                [self sourcesOverlayAttachTargetFor:selected];
            if (![self isOwnSourcesOverlayCandidate:target] &&
                target.isViewLoaded && target.view.window) {
                return target;
            }
        }
        UIWindowScene *scene = LCUpdaterActiveScene();
        for (UIWindow *window in scene.windows) {
            if (window.hidden || !window.rootViewController ||
                window.windowLevel != UIWindowLevelNormal) {
                continue;
            }
            UIViewController *hosting =
                LCUpdaterFindSelectedHostingController(
                    window.rootViewController, NULL);
            if (hosting &&
                ![self isOwnSourcesOverlayCandidate:hosting] &&
                hosting.isViewLoaded && hosting.view.window) {
                return hosting;
            }
        }
    }
    NSMutableArray<UIViewController *> *candidates =
        [NSMutableArray array];
    NSUInteger budget = 4096;
    [self collectSourcesOverlayCandidatesIn:host
                                       into:candidates
                                      depth:0
                                     budget:&budget];
    if (candidates.count == 0) {
        UIWindowScene *scene = LCUpdaterActiveScene();
        for (UIWindow *window in scene.windows) {
            if (window.hidden || !window.rootViewController ||
                window.windowLevel != UIWindowLevelNormal) {
                continue;
            }
            [self collectSourcesOverlayCandidatesIn:
                      window.rootViewController
                                               into:candidates
                                              depth:0
                                             budget:&budget];
            if (candidates.count > 0 || budget == 0) {
                break;
            }
        }
    }
    UIViewController *best = nil;
    for (UIViewController *candidate in candidates) {
        if (!candidate.isViewLoaded) {
            continue;
        }
        if (candidate.view.window) {
            return candidate; // in-window wins outright
        }
        if (!best) {
            best = candidate;
        }
    }
    return best;
}

/// Still the live Sources page: container parented to it,
/// and it remains in the host subtree (controller ancestry
/// or view ancestry under the host view) or in a normal
/// window. A SwiftUI rebuild that discards the page breaks
/// one of these and the next poll re-discovers.
- (BOOL)sourcesOverlayCandidateStillValid:
    (UIViewController *)candidate
    host:(UITabBarController *)host {
    if (!candidate || !_nativeTabContainer ||
        _nativeTabContainer.parentViewController != candidate ||
        !candidate.isViewLoaded) {
        return NO;
    }
    for (UIViewController *ancestor = candidate;
         ancestor; ancestor = ancestor.parentViewController) {
        if (ancestor == host) {
            return YES;
        }
        if (ancestor.presentingViewController) {
            return NO;
        }
    }
    if (host.isViewLoaded) {
        for (UIView *view = candidate.view; view;
             view = view.superview) {
            if (view == host.view) {
                return YES;
            }
        }
    }
    UIWindow *window = candidate.view.window;
    if (window && !window.hidden &&
        window.windowLevel == UIWindowLevelNormal) {
        return YES;
    }
    // Retained off-window page (another tab selected) is
    // valid only while the host itself is in a window; a
    // rebuilt-away host takes its whole subtree off-window.
    return host.isViewLoaded && host.view.window &&
        !host.view.window.hidden &&
        host.view.window.windowLevel == UIWindowLevelNormal;
}

/// First navigation controller at or below the candidate
/// (SwiftUI NavigationStack inside the hosting controller),
/// bounded. The candidate's own navigationController (an
/// ancestor nav) is handled by the caller.
- (UINavigationController *)sourcesOverlayNavControllerBelow:
    (UIViewController *)controller
    depth:(NSUInteger)depth {
    if (!controller || depth > 6) {
        return nil;
    }
    if ([controller isKindOfClass:
            [UINavigationController class]]) {
        return (UINavigationController *)controller;
    }
    for (UIViewController *child in
         controller.childViewControllers) {
        if (child ==
            (UIViewController *)_nativeTabContainer) {
            continue;
        }
        UINavigationController *found =
            [self sourcesOverlayNavControllerBelow:child
                                             depth:depth + 1];
        if (found) {
            return found;
        }
    }
    return nil;
}

/// Hide the native Sources chrome above the overlay: nav
/// bar items + search on the page's navigationItem, and the
/// whole nav bar when it belongs to this tab's own stack
/// (descendant of the host tab bar, single page showing).
/// Originals are saved once per owner and restored verbatim
/// on detach; SwiftUI re-adding items is re-cleared each
/// poll without overwriting the saved originals. The title
/// is left alone when the bar itself stays visible.
- (void)hideSourcesOverlayChromeForController:
    (UIViewController *)candidate
    host:(UITabBarController *)host {
    UINavigationController *nav =
        candidate.navigationController ?:
        [self sourcesOverlayNavControllerBelow:candidate
                                         depth:0];
    // SwiftUI toolbar/search attach to the nav stack's root
    // page item, which may be below the hosting candidate.
    UIViewController *owner = candidate;
    if (nav && nav.viewControllers.count <= 1 &&
        nav.topViewController &&
        nav.topViewController != candidate) {
        for (UIViewController *ancestor = nav;
             ancestor; ancestor = ancestor.parentViewController) {
            if (ancestor == candidate) {
                owner = nav.topViewController;
                break;
            }
        }
    }
    if (_sourcesOverlayNavItemOwner != owner) {
        [self restoreSourcesOverlayChrome];
        _sourcesOverlayNavItemOwner = owner;
        UINavigationItem *item = owner.navigationItem;
        _savedSourcesLeftItems = item.leftBarButtonItems;
        _savedSourcesRightItems = item.rightBarButtonItems;
        _savedSourcesSearchController = item.searchController;
        _savedSourcesHidesBackButton = item.hidesBackButton;
    }
    UINavigationItem *item = owner.navigationItem;
    if (item.leftBarButtonItems.count > 0) {
        item.leftBarButtonItems = nil;
    }
    if (item.rightBarButtonItems.count > 0) {
        item.rightBarButtonItems = nil;
    }
    if (item.searchController) {
        item.searchController = nil;
    }
    item.hidesBackButton = YES;
    BOOL navIsTabLocal = NO;
    if (nav) {
        for (UIViewController *ancestor = nav;
             ancestor; ancestor = ancestor.parentViewController) {
            if (ancestor == host) {
                navIsTabLocal = YES;
                break;
            }
        }
        // Candidate inside the nav stack also proves locality
        // when SwiftUI keeps the nav out of the child tree.
        if (!navIsTabLocal &&
            [nav.viewControllers containsObject:candidate]) {
            navIsTabLocal = YES;
        }
    }
    if (!nav || !navIsTabLocal) {
        return;
    }
    if (_sourcesOverlayNavController != nav) {
        [self restoreSourcesOverlayNavBar];
        _sourcesOverlayNavController = nav;
        _savedSourcesNavBarHidden = nav.isNavigationBarHidden;
        _sourcesOverlayNavBarHiddenByUs = NO;
    }
    // Only while the root page shows: a pushed native detail
    // needs its bar (and Back) back.
    BOOL rootShowing = nav.viewControllers.count <= 1 ||
        nav.topViewController == candidate ||
        nav.topViewController == owner ||
        nav.topViewController ==
            nav.viewControllers.firstObject;
    if (rootShowing && !nav.isNavigationBarHidden) {
        [nav setNavigationBarHidden:YES animated:NO];
        _sourcesOverlayNavBarHiddenByUs = YES;
    } else if (!rootShowing &&
               _sourcesOverlayNavBarHiddenByUs) {
        [nav setNavigationBarHidden:_savedSourcesNavBarHidden
                           animated:NO];
        _sourcesOverlayNavBarHiddenByUs = NO;
    }
}

- (void)restoreSourcesOverlayNavBar {
    if (_sourcesOverlayNavController &&
        _sourcesOverlayNavBarHiddenByUs) {
        [_sourcesOverlayNavController
            setNavigationBarHidden:_savedSourcesNavBarHidden
                          animated:NO];
    }
    _sourcesOverlayNavController = nil;
    _sourcesOverlayNavBarHiddenByUs = NO;
    _savedSourcesNavBarHidden = NO;
}

- (void)restoreSourcesOverlayChrome {
    UIViewController *owner = _sourcesOverlayNavItemOwner;
    if (owner) {
        UINavigationItem *item = owner.navigationItem;
        item.leftBarButtonItems = _savedSourcesLeftItems;
        item.rightBarButtonItems = _savedSourcesRightItems;
        item.searchController = _savedSourcesSearchController;
        item.hidesBackButton = _savedSourcesHidesBackButton;
    }
    _sourcesOverlayNavItemOwner = nil;
    _savedSourcesLeftItems = nil;
    _savedSourcesRightItems = nil;
    _savedSourcesSearchController = nil;
    _savedSourcesHidesBackButton = NO;
    [self restoreSourcesOverlayNavBar];
}

/// Badge on the native Sources tab: tab-bar item and/or
/// UITab, whichever the host exposes. Original values are
/// saved per identity and restored on clear, so a host
/// rebuild (new item/tab) never strands our badge on the
/// old object or eats the host's own.
- (void)applySourcesOverlayBadge {
    if (_lastBadgeTotal == 0) {
        // Nothing to show: restore once and stop touching
        // the native item, so a host-set badge is never
        // fought by the re-assert poll.
        if (_sourcesBadgeApplied) {
            [self clearSourcesOverlayBadge];
        }
        return;
    }
    UITabBarController *host = _hostTabBarController;
    NSUInteger index = [self sourcesOverlayIndexForHost:host];
    UITabBarItem *item = nil;
    id tab = nil;
    if (host && index != NSNotFound) {
        if (index < host.tabBar.items.count) {
            item = host.tabBar.items[index];
        }
        NSArray *tabs = [self nativeTabsOfHost:host];
        if (index < tabs.count) {
            tab = tabs[index];
        }
    }
    NSString *badge = _lastBadgeTotal > 0
        ? [NSString stringWithFormat:@"%lu",
              (unsigned long)_lastBadgeTotal]
        : nil;
    if (_sourcesBadgeItem != item) {
        if (_sourcesBadgeItem && _sourcesBadgeApplied) {
            _sourcesBadgeItem.badgeValue =
                _savedSourcesBadgeValue;
        }
        _sourcesBadgeItem = item;
        _savedSourcesBadgeValue = item.badgeValue;
    }
    if (item) {
        NSString *wanted = badge ?: _savedSourcesBadgeValue;
        if (![item.badgeValue isEqualToString:wanted] &&
            (item.badgeValue || wanted)) {
            item.badgeValue = wanted;
        }
    }
    SEL badgeGetter = NSSelectorFromString(@"badgeValue");
    SEL badgeSetter = NSSelectorFromString(@"setBadgeValue:");
    if (_sourcesBadgeTab != tab) {
        if (_sourcesBadgeTab && _sourcesBadgeApplied &&
            [_sourcesBadgeTab respondsToSelector:badgeSetter]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                _sourcesBadgeTab, badgeSetter,
                _savedSourcesTabBadgeValue);
        }
        _sourcesBadgeTab = tab;
        id current = tab && [tab respondsToSelector:badgeGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(tab, badgeGetter)
            : nil;
        _savedSourcesTabBadgeValue =
            [current isKindOfClass:[NSString class]]
                ? current : nil;
    }
    if (tab && [tab respondsToSelector:badgeSetter]) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            tab, badgeSetter,
            badge ?: _savedSourcesTabBadgeValue);
    }
    _sourcesBadgeApplied = item != nil || tab != nil;
}

- (void)clearSourcesOverlayBadge {
    if (_sourcesBadgeItem && _sourcesBadgeApplied) {
        _sourcesBadgeItem.badgeValue = _savedSourcesBadgeValue;
    }
    SEL badgeSetter = NSSelectorFromString(@"setBadgeValue:");
    if (_sourcesBadgeTab && _sourcesBadgeApplied &&
        [_sourcesBadgeTab respondsToSelector:badgeSetter]) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            _sourcesBadgeTab, badgeSetter,
            _savedSourcesTabBadgeValue);
    }
    _sourcesBadgeItem = nil;
    _savedSourcesBadgeValue = nil;
    _sourcesBadgeTab = nil;
    _savedSourcesTabBadgeValue = nil;
    _sourcesBadgeApplied = NO;
}

/// Attach (or re-assert) the plugin container over the
/// Sources page: child VC filling the page view, opaque,
/// frontmost. Sheets present from the container through
/// the existing PresentFromHost ancestor walk (same
/// restorationIdentifier as the native tab container).
- (void)attachSourcesOverlayToController:
    (UIViewController *)candidate
    host:(UITabBarController *)host {
    if (!_nativeTabContainer) {
        _nativeTabContainer = [self makeNativeTabContainer];
    }
    LCUpdaterNativeTabViewController *container =
        _nativeTabContainer;
    BOOL alreadyAttached =
        container.parentViewController == candidate &&
        container.isViewLoaded &&
        container.view.superview == candidate.view;
    if (!alreadyAttached) {
        if (container.parentViewController) {
            [container willMoveToParentViewController:nil];
            [container.view removeFromSuperview];
            [container removeFromParentViewController];
        }
        container.view.backgroundColor =
            [UIColor systemGroupedBackgroundColor];
        container.view.opaque = YES;
        container.view.layer.cornerRadius = 0;
        container.view.clipsToBounds = NO;
        [candidate addChildViewController:container];
        container.view.translatesAutoresizingMaskIntoConstraints =
            NO;
        [candidate.view addSubview:container.view];
        [NSLayoutConstraint activateConstraints:@[
            [container.view.topAnchor
                constraintEqualToAnchor:candidate.view.topAnchor],
            [container.view.leadingAnchor
                constraintEqualToAnchor:
                    candidate.view.leadingAnchor],
            [container.view.trailingAnchor
                constraintEqualToAnchor:
                    candidate.view.trailingAnchor],
            [container.view.bottomAnchor
                constraintEqualToAnchor:
                    candidate.view.bottomAnchor],
        ]];
        [container didMoveToParentViewController:candidate];
        if (!container.pluginTabs) {
            [self embedPluginTabsInNativeContainer:container];
        }
        LCUpdaterLog(
            @"Sources overlay attached: host=%@ title=%@",
            NSStringFromClass([candidate class]),
            [self nativeTabDiagTitle:
                candidate.navigationItem.title ?:
                    candidate.title]);
    }
    _sourcesOverlayHostController = candidate;
    _sourcesOverlayAttached = YES;
    // SwiftUI may add subviews above us on rebuild; stay
    // frontmost so the native list/search never peeks out.
    [candidate.view bringSubviewToFront:container.view];
    [self hideSourcesOverlayChromeForController:candidate
                                           host:host];
    [self applySourcesOverlayBadge];
}

/// Detach cleanly: native Sources page restored (chrome,
/// badge), container kept for reuse in another mode.
- (void)detachSourcesOverlay {
    BOOL wasAttached = _sourcesOverlayAttached;
    [self restoreSourcesOverlayChrome];
    [self clearSourcesOverlayBadge];
    if (_nativeTabContainer.parentViewController ==
            _sourcesOverlayHostController &&
        _sourcesOverlayHostController) {
        [_nativeTabContainer
            willMoveToParentViewController:nil];
        [_nativeTabContainer.view removeFromSuperview];
        [_nativeTabContainer removeFromParentViewController];
        _nativeTabContainer.view.layer.cornerRadius = 0;
    } else if (wasAttached &&
               !_nativeTabContainer.parentViewController) {
        // Host page was discarded under us: drop the orphan
        // view from its dead superview.
        [_nativeTabContainer.view removeFromSuperview];
        _nativeTabContainer.view.layer.cornerRadius = 0;
    }
    _sourcesOverlayAttached = NO;
    _sourcesOverlayHostController = nil;
    _nativePreparedForSelection = NO;
    if (wasAttached) {
        LCUpdaterLog(@"Sources overlay detached");
    }
}

/// Overlay reconcile on the visibility tick. Fast (0.15s)
/// while unattached so the first Sources tap attaches
/// before the native list is readable; 1Hz once attached
/// (updateOverlayVisibility backoff).
/// Sources Overlay + Hide Tweaks: filter the host Tweaks
/// tab out (cached for restore), or put it back when the
/// plain overlay mode is selected. Runs every overlay
/// sync tick, so a host rebuild that re-adds Tweaks is
/// re-hidden and a failed restore is retried. Selection
/// sitting on Tweaks moves to Sources before removal.
- (void)reconcileOverlayTweaksTabForHost:
    (UITabBarController *)host {
    if (!host) {
        return;
    }
    BOOL hide = LCUpdaterSourcesOverlayHideTweaksEnabled();
    NSArray *tabs = [self nativeTabsOfHost:host];
    if (tabs.count > 0) {
        NSUInteger tweaksIndex =
            [self tweaksIndexInNativeTabs:tabs];
        if (hide) {
            if (tweaksIndex == NSNotFound ||
                tabs.count < 3) {
                return;
            }
            id tweaksTab = tabs[tweaksIndex];
            BOOL wasSelected =
                [self selectedNativeTabOfHost:host] ==
                    tweaksTab;
            [self cacheReplacedHostTabOfKind:
                      LCUpdaterReplacedHostTabKindTweaks
                                       uiTab:tweaksTab
                                  controller:nil
                                       index:tweaksIndex];
            NSMutableArray *kept = [tabs mutableCopy];
            [kept removeObjectAtIndex:tweaksIndex];
            [self applyNativeTabs:kept
                          forHost:host
                         animated:NO];
            if (wasSelected) {
                NSArray *now = [self nativeTabsOfHost:host];
                NSUInteger sourcesIndex =
                    [self sourcesIndexInNativeTabs:now];
                if (sourcesIndex < now.count) {
                    [self setSelectedNativeTab:
                              now[sourcesIndex]
                                       forHost:host];
                }
            }
            LCUpdaterLog(
                @"Sources overlay: Tweaks tab hidden");
            return;
        }
        if (tweaksIndex != NSNotFound) {
            [self pruneReplacedHostTabsPresentInNativeTabs:
                      tabs];
            return;
        }
        LCUpdaterReplacedHostTab *cached =
            [self replacedHostTabOfKind:
                LCUpdaterReplacedHostTabKindTweaks];
        if (cached.uiTab) {
            NSMutableArray *restored = [tabs mutableCopy];
            NSUInteger at = cached.index < 0 ? restored.count
                : MIN((NSUInteger)cached.index,
                      restored.count);
            [restored insertObject:cached.uiTab atIndex:at];
            [self applyNativeTabs:restored
                          forHost:host
                         animated:NO];
            [self pruneReplacedHostTabsPresentInNativeTabs:
                      [self nativeTabsOfHost:host]];
            LCUpdaterLog(
                @"Sources overlay: Tweaks tab restored");
        }
        return;
    }
    NSArray<UIViewController *> *controllers =
        host.viewControllers;
    if (controllers.count == 0) {
        return;
    }
    NSUInteger tweaksIndex =
        [self tweaksIndexInControllers:controllers];
    if (hide) {
        if (tweaksIndex == NSNotFound ||
            controllers.count < 3) {
            return;
        }
        UIViewController *tweaksController =
            controllers[tweaksIndex];
        BOOL wasSelected =
            host.selectedViewController ==
                tweaksController;
        [self cacheReplacedHostTabOfKind:
                  LCUpdaterReplacedHostTabKindTweaks
                                   uiTab:nil
                              controller:tweaksController
                                   index:tweaksIndex];
        NSMutableArray<UIViewController *> *kept =
            [controllers mutableCopy];
        [kept removeObjectAtIndex:tweaksIndex];
        _nativeTabSuppressReaddDepth++;
        @try {
            host.viewControllers = kept;
        } @finally {
            _nativeTabSuppressReaddDepth--;
        }
        if (wasSelected) {
            NSUInteger sourcesIndex =
                [self sourcesIndexInControllers:
                    host.viewControllers];
            if (sourcesIndex <
                host.viewControllers.count) {
                host.selectedIndex = sourcesIndex;
            }
        }
        LCUpdaterLog(@"Sources overlay: Tweaks tab hidden");
        return;
    }
    if (tweaksIndex != NSNotFound) {
        [self pruneReplacedHostTabsPresentInControllers:
                  controllers];
        return;
    }
    LCUpdaterReplacedHostTab *cached =
        [self replacedHostTabOfKind:
            LCUpdaterReplacedHostTabKindTweaks];
    if (cached.controller) {
        NSMutableArray<UIViewController *> *restored =
            [controllers mutableCopy];
        NSUInteger at = cached.index < 0 ? restored.count
            : MIN((NSUInteger)cached.index, restored.count);
        [restored insertObject:cached.controller
                       atIndex:at];
        _nativeTabSuppressReaddDepth++;
        @try {
            host.viewControllers = restored;
        } @finally {
            _nativeTabSuppressReaddDepth--;
        }
        [self pruneReplacedHostTabsPresentInControllers:
                  host.viewControllers];
        LCUpdaterLog(@"Sources overlay: Tweaks tab restored");
    }
}

- (void)syncSourcesOverlay {
    if (_embeddedOpen) {
        // Dock fallback overlay owns the container
        // (single-container invariant); attach resumes
        // after it closes.
        return;
    }
    [self teardownInjectedTabKeepingContainerForOverlay];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!LCUpdaterIsHostUI()) {
        if (_sourcesOverlayAttached) {
            [self detachSourcesOverlay];
        }
        _sourcesOverlayFallbackActive = NO;
        [self logSourcesOverlayDiag:@"not-host-ui"];
        return;
    }
    // Steady state: attached to a still-valid page of the
    // recorded host — re-assert without a discovery scan
    // (also keeps the overlay up under its own sheets,
    // when host discovery may transiently fail).
    if (_sourcesOverlayAttached && _hostTabBarController &&
        [self sourcesOverlayCandidateStillValid:
                  _sourcesOverlayHostController
                                           host:
                                               _hostTabBarController]) {
        UITabBarController *host = _hostTabBarController;
        [self reconcileOverlayTweaksTabForHost:host];
        NSUInteger sourcesIndex =
            [self sourcesOverlayIndexForHost:host];
        NSInteger selectedIndex =
            [self sourcesOverlaySelectedIndexForHost:host];
        [self attachSourcesOverlayToController:
                  _sourcesOverlayHostController
                                          host:host];
        if (selectedIndex == (NSInteger)sourcesIndex) {
            if (_nativeTabContainer.pluginTabs &&
                !_nativePreparedForSelection) {
                [self prepareManagerForDisplay:
                    _nativeTabContainer.pluginTabs];
                _nativePreparedForSelection = YES;
            }
        } else {
            _nativePreparedForSelection = NO;
            if (selectedIndex >= 0) {
                _lastHostUITabIndex = selectedIndex;
                NSArray *tabs = [self nativeTabsOfHost:host];
                if ((NSUInteger)selectedIndex < tabs.count) {
                    _lastHostUITab = tabs[selectedIndex];
                }
                if ((NSUInteger)selectedIndex <
                    host.viewControllers.count) {
                    _lastHostTabIndex = selectedIndex;
                    _lastHostTabController =
                        host.viewControllers[selectedIndex];
                }
            }
        }
        return;
    }
    UITabBarController *host =
        [self findNativeHostTabBarController];
    if (host) {
        _hostTabBarController = host;
        [self reconcileOverlayTweaksTabForHost:host];
    }
    NSUInteger sourcesIndex =
        [self sourcesOverlayIndexForHost:host];
    NSInteger selectedIndex =
        [self sourcesOverlaySelectedIndexForHost:host];
    UIViewController *candidate = nil;
    if (host && sourcesIndex != NSNotFound) {
        if (_sourcesOverlayAttached &&
            [self sourcesOverlayCandidateStillValid:
                      _sourcesOverlayHostController
                                               host:host]) {
            candidate = _sourcesOverlayHostController;
        } else {
            candidate =
                [self findSourcesOverlayHostControllerForHost:host
                                                 sourcesIndex:
                                                     sourcesIndex
                                                selectedIndex:
                                                    selectedIndex];
        }
    }
    if (candidate) {
        _sourcesOverlayMissingSince = 0;
        if (_sourcesOverlayFallbackActive) {
            _sourcesOverlayFallbackActive = NO;
            LCUpdaterLog(
                @"Sources overlay fallback off: host found");
        }
        [self attachSourcesOverlayToController:candidate
                                          host:host];
        BOOL sourcesSelected =
            selectedIndex == (NSInteger)sourcesIndex;
        if (!sourcesSelected &&
            _sourcesOverlaySelectUntil > now) {
            // Mode-switch landing: select Sources once.
            _sourcesOverlaySelectUntil = 0;
            NSArray *tabs = [self nativeTabsOfHost:host];
            if (sourcesIndex < tabs.count) {
                [self setSelectedNativeTab:tabs[sourcesIndex]
                                   forHost:host];
            } else if (sourcesIndex <
                       host.viewControllers.count) {
                host.selectedIndex = sourcesIndex;
            }
            sourcesSelected = YES;
        } else if (_sourcesOverlaySelectUntil > 0 &&
                   _sourcesOverlaySelectUntil <= now) {
            _sourcesOverlaySelectUntil = 0;
        }
        if (sourcesSelected) {
            if (_nativeTabContainer.pluginTabs &&
                !_nativePreparedForSelection) {
                [self prepareManagerForDisplay:
                    _nativeTabContainer.pluginTabs];
                _nativePreparedForSelection = YES;
            }
        } else {
            _nativePreparedForSelection = NO;
            if (selectedIndex >= 0) {
                _lastHostUITabIndex = selectedIndex;
                NSArray *tabs = [self nativeTabsOfHost:host];
                if ((NSUInteger)selectedIndex < tabs.count) {
                    _lastHostUITab = tabs[selectedIndex];
                }
                if ((NSUInteger)selectedIndex <
                    host.viewControllers.count) {
                    _lastHostTabIndex = selectedIndex;
                    _lastHostTabController =
                        host.viewControllers[selectedIndex];
                }
            }
        }
        [self logSourcesOverlayDiag:[NSString stringWithFormat:
            @"attached host=%@ sources=%lu selected=%ld",
            NSStringFromClass([candidate class]),
            (unsigned long)sourcesIndex, (long)selectedIndex]];
        return;
    }
    // No Sources page controller right now.
    if (_sourcesOverlayAttached) {
        LCUpdaterLog(
            @"Sources overlay host lost (rebuild?), detaching");
        [self detachSourcesOverlay];
    }
    if (_sourcesOverlayMissingSince == 0) {
        _sourcesOverlayMissingSince = now;
    }
    NSTimeInterval missingFor =
        now - _sourcesOverlayMissingSince;
    // Dock fallback only when there is no Sources entry to
    // tap: no host / no Sources tab (secondary LC), or
    // discovery keeps failing while Sources itself is
    // selected. A Sources tab whose page simply has not
    // been created yet keeps the dock hidden.
    BOOL noSourcesEntry = !host || sourcesIndex == NSNotFound;
    BOOL discoveryFailedOnSources =
        sourcesIndex != NSNotFound &&
        selectedIndex == (NSInteger)sourcesIndex;
    BOOL fallback = missingFor > 2.5 &&
        (noSourcesEntry || discoveryFailedOnSources);
    if (fallback && !_sourcesOverlayFallbackActive) {
        LCUpdaterLog(
            @"Sources overlay fallback on: host=%@ "
            @"sources=%@ selected=%ld missing=%.1fs",
            host ? NSStringFromClass([host class]) : @"none",
            sourcesIndex == NSNotFound
                ? @"none"
                : [NSString stringWithFormat:@"%lu",
                      (unsigned long)sourcesIndex],
            (long)selectedIndex, missingFor);
    }
    _sourcesOverlayFallbackActive = fallback;
    [self logSourcesOverlayDiag:[NSString stringWithFormat:
        @"no-host-page host=%@ sources=%@ selected=%ld "
        @"fallback=%d",
        host ? NSStringFromClass([host class]) : @"none",
        sourcesIndex == NSNotFound
            ? @"none"
            : [NSString stringWithFormat:@"%lu",
                  (unsigned long)sourcesIndex],
        (long)selectedIndex, fallback]];
}

#pragma mark - Docked tab-accessory fallback

/// Real injected tab visibly rendered: UITab present in the
/// host's tabs, or container in viewControllers AND its
/// tab-bar item in the bar's items. Anything else (breaker
/// give-up, no host, vc==0 without UITab, item not rendered)
/// leaves the dock as the visible Native Tab entry.
- (BOOL)nativeRealTabVisible {
    UITabBarController *host = [self actualNativeTabHost] ?:
        _hostTabBarController;
    if (!host) {
        return NO;
    }
    if ([self nativeUITabPresentInHost:host]) {
        // Tabs accepted but not rendered into tabBar.items
        // must not hide the dock (both entries gone). Items
        // lagging one tick only keeps the dock briefly.
        NSArray *hostTabs = [self nativeTabsOfHost:host];
        if (host.tabBar.items.count < hostTabs.count) {
            return NO;
        }
        NSString *ourTitle = [self nativeTabTitleOfTab:
            [self ourNativeUITabInTabs:hostTabs]];
        if (ourTitle.length == 0) {
            return YES;
        }
        for (UITabBarItem *item in host.tabBar.items) {
            if ([item.title isEqualToString:ourTitle]) {
                return YES;
            }
        }
        return NO;
    }
    return _nativeTabContainer &&
        [host.viewControllers containsObject:_nativeTabContainer] &&
        [host.tabBar.items containsObject:
            _nativeTabContainer.tabBarItem];
}

- (BOOL)entryFallbackActive {
    if ([self sourcesOverlayMode]) {
        return _sourcesOverlayFallbackActive &&
            !_sourcesOverlayAttached;
    }
    return LCUpdaterNativeTabEnabled() &&
        ![self nativeRealTabVisible];
}

- (UIViewController *)nativeDockRootViewController {
    UIWindowScene *scene = LCUpdaterActiveScene();
    UIViewController *fallback = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController ||
            window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        if (window.isKeyWindow) {
            return window.rootViewController;
        }
        if (!fallback) {
            fallback = window.rootViewController;
        }
    }
    return fallback;
}

- (BOOL)nativeModalPresentedForDock:(UIViewController *)root {
    if (_modalTabController &&
        _modalTabController.presentingViewController) {
        return YES;
    }
    for (UIViewController *vc = root; vc;
         vc = vc.presentedViewController) {
        if (vc.presentedViewController) {
            return YES;
        }
    }
    if (_hostTabBarController.presentedViewController ||
        _nativeTabContainer.presentedViewController ||
        _nativeTabContainer.pluginTabs.presentedViewController) {
        return YES;
    }
    return NO;
}

/// Dock frame in root-view coordinates, anchored to the host
/// tab bar's actual frame when found (just above its top
/// edge, trailing), else the guessed safe-area inset
/// (bottom edge 72pt above the safe-area bottom).
- (CGRect)nativeDockFrameInRootView:(UIView *)rootView {
    CGRect bounds = rootView.bounds;
    UIEdgeInsets safe = rootView.safeAreaInsets;
    NSString *title = LCLocalized(@"Update");
    UIFont *font = [UIFont systemFontOfSize:15
                                     weight:UIFontWeightSemibold];
    CGFloat textWidth = [title sizeWithAttributes:
        @{NSFontAttributeName: font}].width;
    CGFloat width = MIN(MAX(14 + 20 + 6 + ceil(textWidth) + 14, 96.0),
                        CGRectGetWidth(bounds) - safe.left -
                            safe.right - 24);
    CGFloat height = 44.0;
    CGFloat dockBottomY =
        CGRectGetHeight(bounds) - safe.bottom - 72.0;
    UITabBarController *host = _hostTabBarController;
    if (host.isViewLoaded && host.tabBar.superview &&
        host.tabBar.window == rootView.window) {
        CGRect barFrame = [host.tabBar.superview
            convertRect:host.tabBar.frame toView:rootView];
        if (CGRectGetHeight(barFrame) > 0 &&
            CGRectGetMinY(barFrame) > CGRectGetHeight(bounds) * 0.5 &&
            CGRectGetMinY(barFrame) < CGRectGetHeight(bounds)) {
            dockBottomY = CGRectGetMinY(barFrame) - 8.0;
        }
    }
    BOOL rtl = rootView.effectiveUserInterfaceLayoutDirection ==
        UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat x = rtl ? safe.left + 12.0
                    : CGRectGetWidth(bounds) - safe.right - 12.0 - width;
    CGFloat y = MAX(dockBottomY - height, safe.top + 8.0);
    return CGRectMake(x, y, width, height);
}

/// Embedded overlay frame: pinned top/leading/trailing,
/// bottom above the dock so the plugin's own tab bar (incl.
/// its trailing Settings tab) is never covered by the dock.
- (CGRect)embeddedNativeTabFrameInRootView:(UIView *)rootView {
    CGRect dockFrame = [self nativeDockFrameInRootView:rootView];
    CGFloat bottomY = CGRectGetMinY(dockFrame) - 8.0;
    CGFloat minHeight = 200.0;
    if (bottomY < minHeight) {
        bottomY = MIN(CGRectGetHeight(rootView.bounds) -
                          rootView.safeAreaInsets.bottom - 60.0,
                      CGRectGetHeight(rootView.bounds));
    }
    return CGRectMake(0, 0, CGRectGetWidth(rootView.bounds),
                      MAX(bottomY, 0));
}

- (void)buildNativeDockButton {
    LCUpdaterDockButton *dock =
        [LCUpdaterDockButton buttonWithType:UIButtonTypeSystem];
    dock.layer.cornerRadius = 22.0;
    dock.layer.cornerCurve = kCACornerCurveContinuous;
    dock.layer.shadowColor = [UIColor blackColor].CGColor;
    dock.layer.shadowOpacity = 0.18;
    dock.layer.shadowRadius = 7;
    dock.layer.shadowOffset = CGSizeMake(0, 3);
    dock.accessibilityTraits = UIAccessibilityTraitButton;
    dock.accessibilityHint = LCLocalized(
        @"Tap to open or close LCAppUpdater above the tab bar.");
    // Liquid Glass on iOS 26+, resolved dynamically like the
    // dock button; solid blue below that.
    BOOL glassApplied = NO;
    if (@available(iOS 26.0, *)) {
        Class glassClass = NSClassFromString(@"UIGlassEffect");
        id effect = glassClass ? [[glassClass alloc] init] : nil;
        if (effect) {
            if ([effect respondsToSelector:@selector(setTintColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    effect, @selector(setTintColor:),
                    [[UIColor systemBlueColor]
                        colorWithAlphaComponent:0.55]);
            }
            if ([effect respondsToSelector:@selector(setIsInteractive:)]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    effect, @selector(setIsInteractive:), YES);
            }
            UIVisualEffectView *glass =
                [[UIVisualEffectView alloc] initWithEffect:effect];
            glass.frame = dock.bounds;
            glass.autoresizingMask =
                UIViewAutoresizingFlexibleWidth |
                UIViewAutoresizingFlexibleHeight;
            glass.layer.cornerRadius = 22.0;
            glass.layer.cornerCurve = kCACornerCurveContinuous;
            glass.clipsToBounds = YES;
            glass.userInteractionEnabled = NO;
            [dock addSubview:glass];
            dock.backgroundColor = [UIColor clearColor];
            glassApplied = YES;
        }
    }
    if (!glassApplied) {
        dock.backgroundColor =
            [[UIColor systemBlueColor] colorWithAlphaComponent:0.94];
        dock.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
        dock.layer.borderColor =
            [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
    }
    UIImageSymbolConfiguration *symbolConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:17
                                                        weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"arrow.down.circle.fill"
                withConfiguration:symbolConfig]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:icon];
    UILabel *label = [[UILabel alloc] init];
    label.text = LCLocalized(@"Update");
    label.font = [UIFont systemFontOfSize:15
                                   weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:label];
    UILabel *badge = [[UILabel alloc] init];
    badge.font = [UIFont monospacedDigitSystemFontOfSize:9
                                                  weight:UIFontWeightBold];
    badge.textColor = UIColor.whiteColor;
    badge.backgroundColor = [UIColor systemRedColor];
    badge.textAlignment = NSTextAlignmentCenter;
    badge.layer.cornerRadius = 9;
    badge.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    badge.layer.borderColor =
        [[UIColor whiteColor] colorWithAlphaComponent:0.72].CGColor;
    badge.clipsToBounds = YES;
    badge.hidden = YES;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:badge];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:dock.leadingAnchor
                                           constant:14],
        [icon.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:20],
        [icon.heightAnchor constraintEqualToConstant:20],
        [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor
                                            constant:6],
        [label.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [badge.topAnchor constraintEqualToAnchor:dock.topAnchor
                                        constant:-3],
        [badge.trailingAnchor constraintEqualToAnchor:dock.trailingAnchor
                                             constant:3],
        [badge.widthAnchor constraintGreaterThanOrEqualToConstant:18],
        [badge.heightAnchor constraintEqualToConstant:18],
    ]];
    [dock addTarget:self
             action:@selector(toggleEmbeddedNativeTab)
   forControlEvents:UIControlEventTouchUpInside];
    _dockButton = dock;
    _dockLabel = label;
    _dockBadge = badge;
    [self updateBadgeLabel];
}

- (void)toggleEmbeddedNativeTab {
    if (_embeddedOpen) {
        [self closeEmbeddedNativeTab];
        return;
    }
    UIViewController *root = [self nativeDockRootViewController];
    if (root) {
        [self openEmbeddedNativeTabInRoot:root];
    }
}

/// Open the plugin embedded over the host page. The container
/// is first removed from any host bar (single-container
/// invariant); sync is guard-blocked from re-adding it while
/// embeddedOpen, and resumes on the tick after close.
- (void)openEmbeddedNativeTabInRoot:(UIViewController *)root {
    if (_embeddedOpen || !root || !root.isViewLoaded ||
        !LCUpdaterNativeTabEnabled() || !LCUpdaterIsHostUI() ||
        [self nativeModalPresentedForDock:root] ||
        [self nativeRealTabVisible]) {
        return;
    }
    UITabBarController *actualHost = [self actualNativeTabHost];
    if (actualHost) {
        [self removeNativeTabFromHost:actualHost];
    }
    if (_hostTabBarController &&
        _hostTabBarController != actualHost) {
        [self removeNativeTabFromHost:_hostTabBarController];
    }
    if (!_nativeTabContainer) {
        _nativeTabContainer = [self makeNativeTabContainer];
        _nativeSelectionDesired = NO;
        _nativeTabTapTime = 0;
    }
    if (_nativeTabContainer.parentViewController) {
        [_nativeTabContainer willMoveToParentViewController:nil];
        [_nativeTabContainer.view removeFromSuperview];
        [_nativeTabContainer removeFromParentViewController];
    }
    _embeddedOpen = YES;
    _embeddedRootViewController = root;
    _embeddedHostTabBarController = _hostTabBarController;
    id selectedTab = [self selectedNativeTabOfHost:
        _hostTabBarController];
    _embeddedHostSelectedItem =
        _hostTabBarController.tabBar.selectedItem;
    _embeddedHostSelectedTitle = selectedTab
        ? [self nativeTabTitleOfTab:selectedTab]
        : _embeddedHostSelectedItem.title;
    _embeddedHostSelectedController =
        _hostTabBarController.selectedViewController;
    if (_hostTabBarController) {
        [self attachNativeTabTapObserver:_hostTabBarController];
    }
    LCUpdaterNativeTabViewController *container = _nativeTabContainer;
    container.view.backgroundColor =
        [UIColor systemGroupedBackgroundColor];
    container.view.layer.cornerRadius = 16.0;
    container.view.layer.maskedCorners =
        kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    container.view.clipsToBounds = YES;
    container.view.frame =
        [self embeddedNativeTabFrameInRootView:root.view];
    container.view.autoresizingMask =
        UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    [root addChildViewController:container];
    [root.view addSubview:container.view];
    [container didMoveToParentViewController:root];
    if (!container.pluginTabs) {
        [self embedPluginTabsInNativeContainer:container];
    } else if (!_nativePreparedForSelection) {
        [self prepareManagerForDisplay:container.pluginTabs];
        _nativePreparedForSelection = YES;
    }
    if (_dockButton.superview == root.view) {
        [root.view bringSubviewToFront:_dockButton];
    }
    [self updateBadgeLabel];
    LCUpdaterLog(@"Native tab dock overlay opened");
}

- (void)closeEmbeddedNativeTab {
    if (!_embeddedOpen) {
        return;
    }
    _embeddedOpen = NO;
    _embeddedRootViewController = nil;
    _embeddedHostTabBarController = nil;
    _embeddedHostSelectedItem = nil;
    _embeddedHostSelectedTitle = nil;
    _embeddedHostSelectedController = nil;
    _nativePreparedForSelection = NO;
    if (_nativeTabContainer.parentViewController) {
        [_nativeTabContainer willMoveToParentViewController:nil];
        [_nativeTabContainer.view removeFromSuperview];
        [_nativeTabContainer removeFromParentViewController];
    }
    LCUpdaterLog(@"Native tab dock overlay closed");
}

/// Host tab switch while embedded: selected UITab/item/
/// controller identity changed (title compared too, so a
/// SwiftUI rebuild recreating items for the same tab does
/// not spuriously close). Host-controller replacement alone
/// re-baselines instead of closing.
- (void)checkEmbeddedHostTabSwitch {
    if (!_embeddedOpen) {
        return;
    }
    UITabBarController *host = _hostTabBarController;
    if (!host) {
        return;
    }
    if (host != _embeddedHostTabBarController) {
        _embeddedHostTabBarController = host;
        _embeddedHostSelectedItem = host.tabBar.selectedItem;
        id selectedTab = [self selectedNativeTabOfHost:host];
        _embeddedHostSelectedTitle = selectedTab
            ? [self nativeTabTitleOfTab:selectedTab]
            : _embeddedHostSelectedItem.title;
        _embeddedHostSelectedController = host.selectedViewController;
        [self attachNativeTabTapObserver:host];
        return;
    }
    id selectedTab = [self selectedNativeTabOfHost:host];
    NSString *title = selectedTab
        ? [self nativeTabTitleOfTab:selectedTab]
        : host.tabBar.selectedItem.title;
    BOOL itemChanged =
        host.tabBar.selectedItem != _embeddedHostSelectedItem;
    BOOL controllerChanged = host.selectedViewController &&
        _embeddedHostSelectedController &&
        host.selectedViewController !=
            _embeddedHostSelectedController;
    BOOL titleChanged = title && _embeddedHostSelectedTitle &&
        ![title isEqualToString:_embeddedHostSelectedTitle];
    if (titleChanged || (controllerChanged && itemChanged)) {
        [self closeEmbeddedNativeTab];
        return;
    }
    if (itemChanged) {
        _embeddedHostSelectedItem = host.tabBar.selectedItem;
    }
    if (host.selectedViewController) {
        _embeddedHostSelectedController = host.selectedViewController;
    }
}

/// Dock visibility/layout on the 0.15s tick, independent of
/// all host pages, hidden
/// under modals / outside host UI / toggle off / real tab
/// visible. Also lays out the embedded overlay (rotation)
/// and detects host tab switches.
- (void)syncNativeDock {
    if (![NSThread isMainThread]) {
        return;
    }
    BOOL enabled = LCUpdaterNativeTabEnabled();
    BOOL hostUI = LCUpdaterIsHostUI();
    if (_embeddedOpen && (!enabled || !hostUI)) {
        [self closeEmbeddedNativeTab];
    }
    UIViewController *root = hostUI
        ? [self nativeDockRootViewController] : nil;
    if (_embeddedOpen) {
        [self checkEmbeddedHostTabSwitch];
    }
    BOOL modal = root ? [self nativeModalPresentedForDock:root] : NO;
    // Overlay mode: the dock is only the no-Sources-page
    // fallback. Attached (or Sources tab present but its
    // page not created yet) hides it; fallback-active shows
    // it. Embedded-open keeps it up via the policy.
    BOOL overlay = [self sourcesOverlayMode];
    BOOL realVisible = overlay
        ? (_sourcesOverlayAttached ||
           !_sourcesOverlayFallbackActive)
        : [self nativeRealTabVisible];
    BOOL show = LCUpdaterNativeTabDockShouldShow(
        enabled, hostUI, modal, realVisible, _embeddedOpen) &&
        root && root.isViewLoaded;
    NSString *reason = !enabled ? @"disabled"
        : !hostUI ? @"not-host-ui"
        : !root ? @"no-root"
        : modal ? @"modal"
        : overlay && _sourcesOverlayAttached
            ? @"sources-overlay-attached"
        : overlay && !_sourcesOverlayFallbackActive
            ? @"sources-overlay-pending"
        : overlay ? @"show-sources-overlay-fallback"
        : realVisible ? @"real-tab-visible"
        : _nativeTabGivenUp ? @"show-breaker"
        : !_hostTabBarController ? @"show-no-host"
        : _hostTabBarController.viewControllers.count < 2
            ? @"show-vc0"
            : @"show-injection-not-rendered";
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (![reason isEqualToString:_lastDockDiagReason] &&
        now - _lastDockDiagLog >= 5.0) {
        _lastDockDiagLog = now;
        _lastDockDiagReason = reason;
        LCUpdaterLog(@"Native tab dock: %@ (embedded=%d)",
                     reason, _embeddedOpen);
    }
    if (_embeddedOpen && root && _embeddedRootViewController &&
        root != _embeddedRootViewController) {
        // Root replaced under the overlay (scene rebuild):
        // close safely; the dock reappears on the new root.
        [self closeEmbeddedNativeTab];
    }
    if (_embeddedOpen && root && root.isViewLoaded &&
        _nativeTabContainer.isViewLoaded) {
        if (_nativeTabContainer.view.superview != root.view) {
            // SwiftUI pruned the unknown subview: re-attach
            // the still-open overlay instead of stranding it.
            [root.view addSubview:_nativeTabContainer.view];
        }
        _nativeTabContainer.view.frame =
            [self embeddedNativeTabFrameInRootView:root.view];
    }
    if (!show) {
        _dockButton.hidden = YES;
        return;
    }
    if (!_dockButton) {
        [self buildNativeDockButton];
    }
    if (_dockButton.superview != root.view) {
        [root.view addSubview:_dockButton];
    }
    if (![_dockLabel.text isEqualToString:LCLocalized(@"Update")]) {
        _dockLabel.text = LCLocalized(@"Update");
        _dockButton.accessibilityHint = LCLocalized(
            @"Tap to open or close LCAppUpdater above the tab bar.");
    }
    _dockButton.frame = [self nativeDockFrameInRootView:root.view];
    _dockButton.hidden = NO;
    [root.view bringSubviewToFront:_dockButton];
}

- (void)prepareManagerForDisplay:(UIViewController *)tabs {
    [self presentOnboardingIfNeededFrom:tabs];
    if (_badgeRefreshPending &&
        _badgePollPresentForcedGeneration != _badgePollGeneration) {
        _badgePollPresentForcedGeneration = _badgePollGeneration;
        [self refreshBadgeAfterInstall];
    } else if (_badgeRefreshPending) {
        [self badgePollTick];
    }
    if (![LCUpdaterService sharedService].latestSnapshot) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        }];
    }
    static BOOL autoCheckedPluginUpdate = NO;
    if (!autoCheckedPluginUpdate) {
        autoCheckedPluginUpdate = YES;
        [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
    }
}

- (void)closeManagerFromController:(UIViewController *)controller {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self closeManagerFromController:controller];
        });
        return;
    }
    UITabBarController *tabs = controller.tabBarController;
    BOOL inNative = _nativeTabContainer &&
        LCUpdaterPluginContainer(controller) ==
            (id<LCUpdaterPageContainer>)_nativeTabContainer.pluginTabs;
    if (_embeddedOpen && inNative) {
        [self closeEmbeddedNativeTab];
        return;
    }
    if (_sourcesOverlayAttached && inNative) {
        // Close = leave the Sources page; the overlay stays
        // attached for the next visit.
        [self selectHostTabAwayFromSources];
        return;
    }
    UITabBarController *actualHost = [self actualNativeTabHost];
    if (inNative && actualHost) {
        _nativeSelectionDesired = NO;
        _nativeTabTapTime = 0;
        _nativePreparedForSelection = NO;
        NSArray *hostTabs = [self nativeTabsOfHost:actualHost];
        id ourTab = [self ourNativeUITabInTabs:hostTabs];
        if (ourTab &&
            [self selectedNativeTabOfHost:actualHost] == ourTab) {
            NSMutableArray *remaining = [hostTabs mutableCopy];
            [remaining removeObject:ourTab];
            if (remaining.count > 0) {
                [self setSelectedNativeTab:
                    [self nativeTabRestoreUITabIn:remaining]
                                   forHost:actualHost];
            }
            return;
        }
        NSMutableArray<UIViewController *> *hostControllers =
            [actualHost.viewControllers mutableCopy];
        [hostControllers removeObject:_nativeTabContainer];
        if (hostControllers.count > 0) {
            actualHost.selectedViewController =
                [self nativeTabRestoreControllerIn:hostControllers];
        }
        return;
    }
    if (LCUpdaterPluginContainer(controller)) {
        [(UIViewController *)LCUpdaterPluginContainer(controller)
            dismissViewControllerAnimated:YES completion:nil];
    } else {
        [controller dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)rebuildManagerForLanguageFromController:
    (UIViewController *)controller {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self rebuildManagerForLanguageFromController:controller];
        });
        return;
    }
    UIViewController *tabs =
        (UIViewController *)LCUpdaterPluginContainer(controller);
    BOOL inNative = _nativeTabContainer && tabs ==
        (UIViewController *)_nativeTabContainer.pluginTabs;
    if (inNative && (_embeddedOpen || _sourcesOverlayAttached ||
                     [self actualNativeTabHost])) {
        [self invalidateNativeTabContainerForLanguageChangeReplacingSelected:YES];
        return;
    }
    // Language changed from the modal sheet: the native tab (if
    // built) still carries the old language title/pages. Replace
    // its container in place without stealing host selection,
    // then rebuild the modal as before.
    [self invalidateNativeTabContainerForLanguageChangeReplacingSelected:NO];
    if (!tabs) {
        [self presentManager];
        return;
    }
    [tabs dismissViewControllerAnimated:YES completion:^{
        [self presentManager];
    }];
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
    // Beta.11: native tab is the only entry; dock fallback
    // shows only if injection is not rendered.
    [self syncNativeTab];
    [self syncNativeDock];
    [self startVisibilityTimer];
    LCUpdaterAttachFallbackGestures();
    LCUpdaterRegisterPendingDownloadOutcomes();
}

- (void)removeOverlay {
    [self stopVisibilityTimer];
    [self teardownNativeTab];
    [_dockButton removeFromSuperview];
    _dockButton = nil;
    _dockLabel = nil;
    _dockBadge = nil;
    [self resetNativeTabCircuitBreaker];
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
    // Polling backoff: steady state (real tab rendered, no
    // embedded overlay, dock hidden) needs only 1Hz full
    // sync; strip/modal changes are picked up within 1s.
    // Any fallback/embedded state keeps the 0.15s tick.
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL steady = [self nativeRealTabVisible] ||
        _sourcesOverlayAttached;
    if (!steady && !_sourcesOverlayFallbackActive &&
        _hostTabBarController && [self sourcesOverlayMode]) {
        // Overlay pending (Sources page not created yet):
        // 1Hz is enough while another tab shows; the tick
        // after the user taps Sources sees it selected and
        // syncs at once, so attach still lands within 0.15s.
        NSUInteger sourcesIndex =
            [self sourcesOverlayIndexForHost:
                _hostTabBarController];
        steady = sourcesIndex != NSNotFound &&
            [self sourcesOverlaySelectedIndexForHost:
                _hostTabBarController] !=
                (NSInteger)sourcesIndex;
    }
    if (!_embeddedOpen && (!_dockButton || _dockButton.hidden) &&
        steady && now - _lastOverlayFullSync < 1.0) {
        return;
    }
    _lastOverlayFullSync = now;
    [self syncNativeTab];
    [self syncNativeDock];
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
    [self syncNativeTab];
    [self syncNativeDock];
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
    BOOL pluginUpdate = [LCUpdaterSelfUpdate sharedUpdater].latestInfo.isNewer;
    NSUInteger total = _badgeCount + tweakCount + (pluginUpdate ? 1 : 0);
    // Keep every live manager instance in sync: the fallback
    // sheet and the native tab can both exist.
    // Native pluginTabs is a plain page container, NOT a
    // UITabBarController: type as the shared protocol so no
    // tabBar/delegate selector can be sent to it.
    NSMutableArray<id<LCUpdaterPageContainer>> *managers =
        [NSMutableArray array];
    if (_modalTabController) {
        [managers addObject:(id<LCUpdaterPageContainer>)_modalTabController];
    }
    if (_nativeTabContainer.pluginTabs &&
        (UIViewController *)_nativeTabContainer.pluginTabs != _modalTabController) {
        [managers addObject:_nativeTabContainer.pluginTabs];
    }
    for (id<LCUpdaterPageContainer> manager in managers) {
        for (UIViewController *child in manager.viewControllers) {
            UIViewController *root = child;
            if ([child isKindOfClass:[UINavigationController class]]) {
                root = ((UINavigationController *)child).viewControllers.firstObject;
            }
            if (root.tabBarItem.tag == 0) {
                root.tabBarItem.badgeValue = _badgeCount > 0
                    ? [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount] : nil;
            } else if (root.tabBarItem.tag == 2) {
                root.tabBarItem.badgeValue = tweakCount > 0
                    ? [NSString stringWithFormat:@"%lu", (unsigned long)tweakCount] : nil;
            }
        }
    }
    NSString *totalBadge = total > 0
        ? [NSString stringWithFormat:@"%lu", (unsigned long)total] : nil;
    _lastBadgeTotal = total;
    if ([self sourcesOverlayMode]) {
        // Badge rides the native Sources tab item (dock
        // badge below covers the fallback).
        [self applySourcesOverlayBadge];
    } else if (_sourcesBadgeApplied) {
        [self clearSourcesOverlayBadge];
    }
    if (_nativeTabContainer) {
        _nativeTabContainer.tabBarItem.badgeValue = totalBadge;
        [_nativeTabContainer syncPageSwitcher];
    }
    if (_nativeUITab) {
        SEL setBadge = NSSelectorFromString(@"setBadgeValue:");
        if ([_nativeUITab respondsToSelector:setBadge]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                _nativeUITab, setBadge, totalBadge);
        }
    }
    if (_dockBadge) {
        _dockBadge.hidden = total == 0;
        _dockBadge.text = total == 0 ? nil
            : total > 99 ? @"99+"
            : [NSString stringWithFormat:@"%lu", (unsigned long)total];
    }
    if (!_dockButton) {
        return;
    }
    // 1.5.21 (Issue #26): the badge counts guest-app updates, managed
    // tweak updates, and a plugin self-update (+1). The old 10pt corner
    // dot for the plugin itself was too easy to miss, so it is gone;
    // the accessibility label below says which kinds are pending.
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (_badgeCount > 0) {
        [parts addObject:LCLocalizedFormat(@"App updates: %lu", (unsigned long)_badgeCount)];
    }
    if (tweakCount > 0) {
        [parts addObject:LCLocalizedFormat(@"Tweak updates: %lu", (unsigned long)tweakCount)];
    }
    if (pluginUpdate) {
        [parts addObject:LCLocalized(@"A new LCAppUpdater version is available")];
    }
    NSString *accessibilityLabel = parts.count
        ? [parts componentsJoinedByString:LCLocalized(@", ")]
        : LCLocalized(@"Update");
    _dockButton.accessibilityLabel = accessibilityLabel;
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
    // Direct guards, checked before any top-controller walk (the
    // walk missed these): already in the plugin via the native
    // tab, or the modal sheet is already up — never stack a
    // second manager on either.
    if (_embeddedOpen) {
        return; // already in the plugin via the dock overlay
    }
    if (_sourcesOverlayAttached && _hostTabBarController &&
        [self sourcesOverlaySelectedIndexForHost:
            _hostTabBarController] ==
            (NSInteger)[self sourcesOverlayIndexForHost:
                _hostTabBarController]) {
        return; // already in the plugin via the Sources overlay
    }
    if (_nativeTabContainer && _hostTabBarController &&
        _hostTabBarController.selectedViewController == _nativeTabContainer) {
        return;
    }
    if (_hostTabBarController &&
        [self nativeUITabPresentInHost:_hostTabBarController] &&
        [self selectedNativeTabOfHost:_hostTabBarController] ==
            [self ourNativeUITabInTabs:
                [self nativeTabsOfHost:_hostTabBarController]]) {
        return;
    }
    if (_modalTabController &&
        _modalTabController.presentingViewController) {
        return;
    }
    // Opening the modal wins over a fresh native-tab tap desire:
    // sync must not move host selection under the sheet.
    _nativeSelectionDesired = NO;
    _nativeTabTapTime = 0;
    UIViewController *host = LCUpdaterHostTopViewController();
    if (!host) {
        return;
    }
    if ([host.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [host.tabBarController.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return;
    }
    for (UIViewController *current = host; current;
         current = current.parentViewController) {
        if (current == _nativeTabContainer) {
            return; // already in the plugin via the native tab
        }
    }
    UITabBarController *tabs = [self makeTabBar];
    _modalTabController = tabs;
    // 1.5.2: the sheet's grabber sits on the same row as the navigation
    // bar's buttons and overlaps the nav-bar buttons (reported on
    // device 2026-12-01): the nav bar is laid out flush with the sheet's
    // top edge, with no room reserved for the grabber. Push the whole
    // tab bar controller's content down so the nav bar clears the
    // grabber; the grabber itself stays visible. 16pt clears the ~5pt
    // grabber plus its top margin with a small gap. Applied to the tab
    // bar controller so all tabs move together.
    tabs.additionalSafeAreaInsets = UIEdgeInsetsMake(16.0, 0, 0, 0);
    tabs.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        if (tabs.sheetPresentationController) {
            tabs.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
            tabs.sheetPresentationController.prefersGrabberVisible = YES;
        }
    }
    [host presentViewController:tabs animated:YES completion:^{
        [self prepareManagerForDisplay:tabs];
    }];
}

- (void)presentOnboardingIfNeededFrom:(UIViewController *)tabs {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:kOnboardingSeenKey]) {
        return;
    }
    // Upgrading users already have plugin state; don't onboard
    // them. Any prior plugin preference/state counts — including
    // a settings-only user who changed toggles/intervals/language
    // but never added a source or binding (the old hand-listed
    // keys missed exactly that user). Keys written automatically
    // before this first presentation (auto-check stamps, source
    // health, reopen hint, ...) are excluded inside the policy.
    BOOL existingUser = LCUpdaterDefaultsIndicateExistingUser(
        [defaults dictionaryRepresentation]);
    if (existingUser) {
        [defaults setBool:YES forKey:kOnboardingSeenKey];
        return;
    }
    if (tabs.presentedViewController || !tabs.view.window) {
        // Cannot present now: leave the flag unset so the guide
        // still shows on the next manager open instead of being
        // silently consumed.
        return;
    }
    [defaults setBool:YES forKey:kOnboardingSeenKey];
    LCUpdaterOnboardingViewController *onboarding =
        [[LCUpdaterOnboardingViewController alloc] init];
    onboarding.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        onboarding.sheetPresentationController.detents =
            @[UISheetPresentationControllerDetent.largeDetent];
        onboarding.sheetPresentationController.prefersGrabberVisible = YES;
    }
    __weak UIViewController *weakTabs = tabs;
    onboarding.onFinish = ^(BOOL goToSources) {
        if (goToSources) {
            LCUpdaterPluginContainer(weakTabs).selectedIndex = 1; // Sources
        }
    };
    [tabs presentViewController:onboarding animated:YES completion:nil];
}

- (NSArray<UIViewController *> *)makePages {
    LCUpdaterInstalledViewController *installed = [[LCUpdaterInstalledViewController alloc] init];
    LCUpdaterBrowseViewController *browse = [[LCUpdaterBrowseViewController alloc] init];
    LCUpdaterTweaksViewController *tweaks = [[LCUpdaterTweaksViewController alloc] initWithFolder:nil];
    LCUpdaterTokenViewController *settings = [[LCUpdaterTokenViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UIImage *img1 = [UIImage systemImageNamed:@"apps.iphone"];
    UIImage *img2 = [UIImage systemImageNamed:@"tray.full"];
    UIImage *img3 = [UIImage systemImageNamed:@"puzzlepiece"];
    UIImage *img4 = [UIImage systemImageNamed:@"gearshape"];
    installed.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Installed") image:img1 tag:0];
    browse.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Sources") image:img2 tag:1];
    tweaks.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Tweaks") image:img3 tag:2];
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Settings") image:img4 tag:3];
    UINavigationController *n2 = [[UINavigationController alloc] initWithRootViewController:installed];
    UINavigationController *n3 = [[UINavigationController alloc] initWithRootViewController:browse];
    UINavigationController *n4 = [[UINavigationController alloc] initWithRootViewController:tweaks];
    UINavigationController *n5 = [[UINavigationController alloc] initWithRootViewController:settings];
    n2.navigationBar.prefersLargeTitles = YES;
    n3.navigationBar.prefersLargeTitles = YES;
    n4.navigationBar.prefersLargeTitles = YES;
    n5.navigationBar.prefersLargeTitles = YES;
    // Opaque navigation bars: transparent bars let the
    // previous page ghost through during push/pop.
    UINavigationBarAppearance *appearance =
        [[UINavigationBarAppearance alloc] init];
    [appearance configureWithOpaqueBackground];
    appearance.backgroundColor = [UIColor systemGroupedBackgroundColor];
    for (UINavigationController *nav in @[n2, n3, n4, n5]) {
        nav.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
        nav.view.opaque = YES;
        nav.navigationBar.standardAppearance = appearance;
        nav.navigationBar.scrollEdgeAppearance = appearance;
        nav.navigationBar.compactAppearance = appearance;
    }
    _installedTabItem = installed.tabBarItem;
    if (_badgeCount > 0) {
        installed.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount];
        // Entry lands on pending updates directly.
        [installed showUpdatesFilter];
    }
    _tweaksTabItem = tweaks.tabBarItem;
    NSUInteger tweakBadge = [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount;
    if (tweakBadge > 0) {
        tweaks.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)tweakBadge];
    }
    return @[n2, n3, n4, n5];
}

- (UITabBarController *)makeTabBar {
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    tabs.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    tabs.view.opaque = YES;
    tabs.viewControllers = [self makePages];
    tabs.delegate = self;
    return tabs;
}

/// 1.5.1: every tab is an entry point. Selecting a tab — switching from
/// another tab or re-tapping the current one — returns it to its root
/// page (Installed / Sources / Tweaks / Settings main page).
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

