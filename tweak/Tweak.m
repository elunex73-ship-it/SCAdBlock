#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// SCAdBlock - SoundCloud ad blocker with a tweak menu.
//
// Menu:
//   - Press and hold the Home button (bottom-left corner of the tab bar).
//   - Or open Messages (top-right icon) and tap the "Ven's Tweak" button.
//
// The menu has one toggle: "Ad blocker". It is on by default.
//
// Ad blocking has two layers:
//   1. SoundCloud's own checks for "may I request ads?" return NO, so audio ads,
//      video ads and banner slots are never requested.
//   2. A NSURLProtocol is added to every NSURLSession. Requests to SoundCloud's ad
//      endpoints and to ad network hosts fail at once.

#pragma mark - Preferences

static NSString *const SCABEnabledDefaultsKey = @"ven.tweak.adblock.enabled";

static BOOL SCABIsAdBlockEnabled(void) {
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:SCABEnabledDefaultsKey];
    return value == nil ? YES : [value boolValue];
}

static void SCABSetAdBlockEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:SCABEnabledDefaultsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

#pragma mark - Blocked requests

static NSArray<NSString *> *SCABBlockedHosts(void) {
    static NSArray<NSString *> *hosts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        hosts = @[
            // SoundCloud ad delivery
            @"ads.soundcloud.com",
            @"promoted.soundcloud.com",
            @"adswizz.com",
            @"htlbid.com",
            @"prebid-server.com",
            @"aditude.io",
            @"pandora.com",
            // Google ads
            @"doubleclick.net",
            @"doubleclick-cn.net",
            @"googlesyndication.com",
            @"googleadservices.com",
            @"adsenseformobileapps.com",
            @"app-ads-services.com",
            @"imasdk.googleapis.com",
            @"admob-gmats.uc.r.appspot.com",
            @"2mdn.net",
            // Meta ads
            @"an.facebook.com",
            // Ad measurement
            @"moatads.com",
            @"adsafeprotected.com",
            @"flashtalking.com",
            @"agkn.com",
            @"cdnsynd.com",
            @"scorecardresearch.com",
            @"quantserve.com",
            // Other ad exchanges
            @"amazon-adsystem.com",
            @"adnxs.com",
            @"adsrvr.org",
            @"criteo.com",
            @"criteo.net",
            @"pubmatic.com",
            @"rubiconproject.com",
            @"openx.net",
            @"casalemedia.com",
            @"taboola.com",
            @"outbrain.com",
            @"vungle.com",
            @"applovin.com",
            @"chartboost.com",
            @"inmobi.com",
            @"adcolony.com"
        ];
    });
    return hosts;
}

static BOOL SCABIsAdRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    NSString *host = url.host.lowercaseString;
    if (host.length == 0) return NO;

    // SoundCloud's own ad endpoints, for example /ads/queue_start and /audio-ads
    NSString *path = url.path;
    if ([host hasSuffix:@"soundcloud.com"]) {
        if ([path isEqualToString:@"/ads"] || [path hasPrefix:@"/ads/"] ||
            [path isEqualToString:@"/audio-ads"] || [path hasPrefix:@"/audio-ads/"]) {
            return YES;
        }
    }

    for (NSString *blocked in SCABBlockedHosts()) {
        if ([host isEqualToString:blocked] || [host hasSuffix:[@"." stringByAppendingString:blocked]]) {
            return YES;
        }
    }
    return NO;
}

#pragma mark - Ad blocking URL protocol

@interface SCAdBlockProtocol : NSURLProtocol
@end

@implementation SCAdBlockProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    if (!SCABIsAdBlockEnabled()) return NO;
    return SCABIsAdRequest(request);
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    // Fail at once. Nothing is loaded from the ad server.
    [self.client URLProtocol:self didFailWithError:
        [NSError errorWithDomain:NSURLErrorDomain
                            code:NSURLErrorCannotConnectToHost
                        userInfo:nil]];
}

- (void)stopLoading {
}

@end

#pragma mark - Add the protocol to every URL session

static NSArray *(*SCABOriginalProtocolClasses)(id, SEL);

static NSArray *SCABProtocolClasses(id self, SEL _cmd) {
    NSArray *classes = SCABOriginalProtocolClasses ? SCABOriginalProtocolClasses(self, _cmd) : nil;
    if (!classes) classes = @[];
    if (!SCABIsAdBlockEnabled()) return classes;
    if ([classes containsObject:[SCAdBlockProtocol class]]) return classes;
    return [@[[SCAdBlockProtocol class]] arrayByAddingObjectsFromArray:classes];
}

#pragma mark - SoundCloud ad checks

static BOOL (*SCABOrigShouldRequestAds)(id, SEL);
static BOOL (*SCABOrigCanRequestAdBanner)(id, SEL);

static BOOL SCABShouldRequestAds(id self, SEL _cmd) {
    if (SCABIsAdBlockEnabled()) return NO;
    return SCABOrigShouldRequestAds ? SCABOrigShouldRequestAds(self, _cmd) : YES;
}

static BOOL SCABCanRequestAdBanner(id self, SEL _cmd) {
    if (SCABIsAdBlockEnabled()) return NO;
    return SCABOrigCanRequestAdBanner ? SCABOrigCanRequestAdBanner(self, _cmd) : YES;
}

static void SCABInstallBoolHook(const char *className, const char *selectorName,
                                BOOL (**origOut)(id, SEL), BOOL (*replacement)(id, SEL)) {
    Class cls = objc_getClass(className);
    if (!cls) return;

    Method method = class_getInstanceMethod(cls, sel_registerName(selectorName));
    if (!method) return;

    *origOut = (BOOL (*)(id, SEL))method_setImplementation(method, (IMP)replacement);
}

#pragma mark - Settings menu

@interface SCABSettingsViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UISwitch *adBlockSwitch;
@end

@implementation SCABSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Ven's Tweak";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(doneTapped)];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    [self.view addSubview:self.tableView];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];

    self.adBlockSwitch = [[UISwitch alloc] init];
    self.adBlockSwitch.on = SCABIsAdBlockEnabled();
    [self.adBlockSwitch addTarget:self
                           action:@selector(adBlockChanged:)
                 forControlEvents:UIControlEventValueChanged];
}

- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)adBlockChanged:(UISwitch *)sender {
    SCABSetAdBlockEnabled(sender.isOn);
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"Features";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"Ad blocker removes audio ads, banners and ad network requests in SoundCloud.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const cellID = @"SCABFeatureCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellID];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    cell.textLabel.text = @"Ad blocker";
    cell.accessoryView = self.adBlockSwitch;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    self.adBlockSwitch.on = !self.adBlockSwitch.isOn;
    SCABSetAdBlockEnabled(self.adBlockSwitch.isOn);
}

@end

#pragma mark - Window and view controller helpers

static UIWindow *SCABKeyWindow(void) {
    UIApplication *app = [UIApplication sharedApplication];
    UIWindow *fallback = nil;

    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow && !window.hidden) return window;
            if (!fallback && !window.hidden) fallback = window;
        }
    }
    return fallback;
}

static UIViewController *SCABTopmostViewController(UIViewController *vc) {
    if (!vc) return nil;

    UIViewController *presented = vc.presentedViewController;
    if (presented && !presented.isBeingDismissed) {
        return SCABTopmostViewController(presented);
    }
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UIViewController *visible = ((UINavigationController *)vc).visibleViewController;
        if (visible && visible != vc) return SCABTopmostViewController(visible);
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)vc).selectedViewController;
        if (selected && selected != vc) return SCABTopmostViewController(selected);
    }
    return vc;
}

#pragma mark - Menu manager

@interface SCABMenuManager : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIButton *messagesButton;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) BOOL menuPresenting;
+ (instancetype)shared;
- (void)installOnWindow:(UIWindow *)window;
- (void)appDidBecomeActive;
@end

@implementation SCABMenuManager

+ (instancetype)shared {
    static SCABMenuManager *manager;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        manager = [[SCABMenuManager alloc] init];
    });
    return manager;
}

#pragma mark Gesture

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (UITabBar *)findTabBarInView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 12) return nil;
    if ([view isKindOfClass:[UITabBar class]] && !view.hidden && view.alpha > 0.01) {
        return (UITabBar *)view;
    }
    for (UIView *subview in view.subviews) {
        UITabBar *found = [self findTabBarInView:subview depth:depth + 1];
        if (found) return found;
    }
    return nil;
}

// True when the touch is on the left part of the tab bar (the Home button).
- (BOOL)isPointOnHomeTab:(CGPoint)point inWindow:(UIWindow *)window {
    CGRect bounds = window.bounds;

    // If the app has a real UITabBar, use its exact frame.
    UITabBar *tabBar = [self findTabBarInView:window depth:0];
    if (tabBar) {
        CGRect barFrame = [tabBar convertRect:tabBar.bounds toView:window];
        if (!CGRectContainsPoint(barFrame, point)) return NO;
        return point.x <= CGRectGetMinX(barFrame) + CGRectGetWidth(barFrame) / 3.0;
    }

    // Custom (SwiftUI) tab bar: use the bottom-left corner of the screen.
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;
    CGFloat bottomInset = window.safeAreaInsets.bottom;
    CGFloat minY = height - bottomInset - 80.0;
    return point.x <= width * 0.32 && point.y >= minY;
}

- (void)handleTabBarLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;

    if (![gesture.view isKindOfClass:[UIWindow class]]) return;
    UIWindow *window = (UIWindow *)gesture.view;
    CGPoint point = [gesture locationInView:window];
    if (![self isPointOnHomeTab:point inWindow:window]) return;

    [self openMenu];
}

- (void)installOnWindow:(UIWindow *)window {
    if (!window) return;

    static const void *kSCABGestureKey = &kSCABGestureKey;
    if (!objc_getAssociatedObject(window, kSCABGestureKey)) {
        UILongPressGestureRecognizer *gesture =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                          action:@selector(handleTabBarLongPress:)];
        gesture.minimumPressDuration = 0.45;
        gesture.numberOfTouchesRequired = 1;
        gesture.allowableMovement = 24.0;
        gesture.cancelsTouchesInView = NO;
        gesture.delaysTouchesBegan = NO;
        gesture.delaysTouchesEnded = NO;
        gesture.delegate = self;
        [window addGestureRecognizer:gesture];
        objc_setAssociatedObject(window, kSCABGestureKey, gesture, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    [self startTimerIfNeeded];
}

- (void)startTimerIfNeeded {
    if (self.timer) return;

    self.timer = [NSTimer timerWithTimeInterval:0.8
                                         target:self
                                       selector:@selector(tick)
                                       userInfo:nil
                                        repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)appDidBecomeActive {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *window = SCABKeyWindow();
        if (window) [self installOnWindow:window];
    });
}

#pragma mark Menu

- (void)openMenu {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self openMenu]; });
        return;
    }
    if (self.menuPresenting) return;

    UIWindow *window = SCABKeyWindow();
    UIViewController *root = window.rootViewController;
    if (!root) return;

    UIViewController *top = SCABTopmostViewController(root);
    if (!top) return;
    if ([top isKindOfClass:[SCABSettingsViewController class]]) return;
    if ([top.navigationController.topViewController isKindOfClass:[SCABSettingsViewController class]]) return;

    self.menuPresenting = YES;

    SCABSettingsViewController *settings = [[SCABSettingsViewController alloc] init];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:settings];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;

    [top presentViewController:navigation
                       animated:YES
                     completion:^{
                         self.menuPresenting = NO;
                     }];
}

- (void)openMenuTapped {
    [self openMenu];
}

#pragma mark Messages screen detection

static void SCABCollectLabels(id object, NSMutableArray<NSString *> *out) {
    if (![object isKindOfClass:[UIView class]]) return;
    UIView *view = (UIView *)object;

    if ([view isKindOfClass:[UILabel class]]) {
        NSString *text = ((UILabel *)view).text;
        if (text.length) [out addObject:text];
    }
    if ([view isKindOfClass:[UITextField class]]) {
        UITextField *field = (UITextField *)view;
        if (field.placeholder.length) [out addObject:field.placeholder];
        if (field.text.length) [out addObject:field.text];
    }
    if ([view isKindOfClass:[UISearchBar class]]) {
        NSString *placeholder = ((UISearchBar *)view).placeholder;
        if (placeholder.length) [out addObject:placeholder];
    }
    if (view.accessibilityLabel.length) [out addObject:view.accessibilityLabel];
    if (view.accessibilityIdentifier.length) [out addObject:view.accessibilityIdentifier];
    if ([view.accessibilityValue isKindOfClass:[NSString class]] &&
        ((NSString *)view.accessibilityValue).length) {
        [out addObject:(NSString *)view.accessibilityValue];
    }

    // SwiftUI text often lives in the accessibility elements of a hosting view.
    @try {
        NSArray *elements = nil;
        if ([view respondsToSelector:@selector(accessibilityElements)]) {
            elements = [view accessibilityElements];
        }
        if ([elements isKindOfClass:[NSArray class]]) {
            NSInteger count = 0;
            for (id element in elements) {
                if (++count > 120) break;
                if ([element respondsToSelector:@selector(accessibilityLabel)]) {
                    NSString *label = [element accessibilityLabel];
                    if ([label isKindOfClass:[NSString class]] && label.length) [out addObject:label];
                }
            }
        }
    } @catch (__unused NSException *exception) {
    }
}

static NSArray<NSString *> *SCABCollectVisibleStrings(UIView *root) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    if (!root) return out;

    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (queue.count > 0 && visited < 1500) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;

        if (view.hidden || view.alpha < 0.01) continue;

        SCABCollectLabels(view, out);

        for (UIView *subview in view.subviews) {
            [queue addObject:subview];
        }
    }
    return out;
}

// The Messages screen shows these texts. At least one is enough.
static BOOL SCABIsMessagesScreenVisible(UIWindow *window) {
    if (!window) return NO;

    NSArray<NSString *> *markers = @[
        @"all messages",
        @"unread only",
        @"search message",
        @"no conversations yet",
        @"no unread messages",
        @"no matching conversations",
        @"new message"
    ];

    NSArray<NSString *> *strings = SCABCollectVisibleStrings(window);
    for (NSString *string in strings) {
        NSString *lower = string.lowercaseString;
        if (lower.length > 80) continue;
        for (NSString *marker in markers) {
            if ([lower isEqualToString:marker] || [lower containsString:marker]) {
                return YES;
            }
        }
    }
    return NO;
}

- (void)updateMessagesButtonForWindow:(UIWindow *)window visible:(BOOL)visible {
    if (!visible) {
        if (self.messagesButton) {
            [self.messagesButton removeFromSuperview];
            self.messagesButton = nil;
        }
        return;
    }

    if (self.messagesButton && self.messagesButton.window == window && !self.messagesButton.hidden) return;

    [self.messagesButton removeFromSuperview];

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;

    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.title = @"Ven's Tweak";
    configuration.image = [UIImage systemImageNamed:@"gearshape.fill"];
    configuration.imagePlacement = NSDirectionalRectEdgeLeading;
    configuration.imagePadding = 8.0;
    configuration.baseBackgroundColor = [UIColor secondarySystemBackgroundColor];
    configuration.baseForegroundColor = [UIColor labelColor];
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(10.0, 18.0, 10.0, 18.0);
    button.configuration = configuration;

    button.layer.shadowColor = [UIColor blackColor].CGColor;
    button.layer.shadowOpacity = 0.18f;
    button.layer.shadowRadius = 10.0;
    button.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    button.accessibilityIdentifier = @"ven_tweak_button";

    [button addTarget:self action:@selector(openMenuTapped) forControlEvents:UIControlEventTouchUpInside];
    [window addSubview:button];

    [NSLayoutConstraint activateConstraints:@[
        [button.centerXAnchor constraintEqualToAnchor:window.centerXAnchor],
        [button.bottomAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.bottomAnchor constant:-14.0],
        [button.heightAnchor constraintEqualToConstant:48.0],
        [button.leadingAnchor constraintGreaterThanOrEqualToAnchor:window.leadingAnchor constant:24.0],
        [button.trailingAnchor constraintLessThanOrEqualToAnchor:window.trailingAnchor constant:-24.0],
    ]];

    self.messagesButton = button;
}

- (void)tick {
    if (self.menuPresenting) return;

    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) return;

    UIWindow *window = SCABKeyWindow();
    if (!window) return;

    [self installOnWindow:window];

    BOOL messagesVisible = SCABIsMessagesScreenVisible(window);
    [self updateMessagesButtonForWindow:window visible:messagesVisible];
}

@end

#pragma mark - Window hooks

static void (*SCABOrigMakeKeyAndVisible)(id, SEL);
static void (*SCABOrigMakeKeyWindow)(id, SEL);

static void SCABHookMakeKeyAndVisible(id self, SEL _cmd) {
    SCABOrigMakeKeyAndVisible(self, _cmd);
    if ([self isKindOfClass:[UIWindow class]]) {
        [[SCABMenuManager shared] installOnWindow:(UIWindow *)self];
    }
}

static void SCABHookMakeKeyWindow(id self, SEL _cmd) {
    SCABOrigMakeKeyWindow(self, _cmd);
    if ([self isKindOfClass:[UIWindow class]]) {
        [[SCABMenuManager shared] installOnWindow:(UIWindow *)self];
    }
}

static void SCABSwizzle(Class cls, SEL selector, IMP replacement, IMP *originalOut) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return;
    IMP original = method_setImplementation(method, replacement);
    if (originalOut) *originalOut = original;
}

#pragma mark - Start

__attribute__((constructor)) static void SCAdBlockInit(void) {
    @autoreleasepool {
        // --- ad blocking ---
        [NSURLProtocol registerClass:[SCAdBlockProtocol class]];

        SCABSwizzle([NSURLSessionConfiguration class],
                    @selector(protocolClasses),
                    (IMP)SCABProtocolClasses,
                    (IMP *)&SCABOriginalProtocolClasses);

        // Asked before any ad is requested: audio ads, video ads, interstitials, banners.
        SCABInstallBoolHook("_TtC10SoundCloud19AdsRequestPermitter",
                            "shouldRequestAds",
                            &SCABOrigShouldRequestAds,
                            SCABShouldRequestAds);

        // Banner slots on track, playlist, profile and search pages.
        SCABInstallBoolHook("_TtC3Ads30DisplayAdBannerFeatureProvider",
                            "canRequestAdBanner",
                            &SCABOrigCanRequestAdBanner,
                            SCABCanRequestAdBanner);

        // --- tweak menu ---
        SCABSwizzle([UIWindow class],
                    @selector(makeKeyAndVisible),
                    (IMP)SCABHookMakeKeyAndVisible,
                    (IMP *)&SCABOrigMakeKeyAndVisible);
        SCABSwizzle([UIWindow class],
                    @selector(makeKeyWindow),
                    (IMP)SCABHookMakeKeyWindow,
                    (IMP *)&SCABOrigMakeKeyWindow);

        [[NSNotificationCenter defaultCenter] addObserver:[SCABMenuManager shared]
                                                 selector:@selector(appDidBecomeActive)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];

        dispatch_async(dispatch_get_main_queue(), ^{
            [[SCABMenuManager shared] appDidBecomeActive];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [[SCABMenuManager shared] appDidBecomeActive];
        });
    }
}
