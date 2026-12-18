#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import "fishhook/fishhook.h"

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

static NSString *const SCABFullCatalogueDefaultsKey = @"ven.tweak.fullcatalogue.enabled";

static BOOL SCABIsFullCatalogueEnabled(void) {
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:SCABFullCatalogueDefaultsKey];
    return value == nil ? YES : [value boolValue];
}

static void SCABSetFullCatalogueEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:SCABFullCatalogueDefaultsKey];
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

#pragma mark - Configuration rewriting (full catalogue)

// SoundCloud asks https://api-mobile.soundcloud.com/configuration/ios which plan the
// account has and which features are on. It builds the plan, ads and audio quality
// state from that answer. When the Full catalogue toggle is on, the answer is changed
// so the app sees an active SoundCloud Go+ plan with every Go+ feature enabled and no
// upsell entries. The same change as the SoundCloud Go+ Loon plugin does at the
// network level. The GraphQL answer that carries the upgrade tab and badge is
// cleaned too.

static BOOL SCABIsConfigRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    NSString *host = url.host.lowercaseString;
    NSString *path = url.path ?: @"";
    if (![host hasSuffix:@"soundcloud.com"]) return NO;
    return [path hasSuffix:@"/configuration/ios"];
}

static BOOL SCABIsGraphUpsellRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    if (![url.host.lowercaseString isEqualToString:@"graph.soundcloud.com"]) return NO;
    if (![url.path isEqualToString:@"/graphql"]) return NO;
    NSData *body = request.HTTPBody;
    if (body.length == 0) return NO;
    NSString *bodyString = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    return [bodyString containsString:@"appleUpsellsLegacy"];
}

// SoundCloud API answers to clean: track lists, feeds, search, track pages, GraphQL.
// Body streams (uploads) are left alone.
static BOOL SCABIsAPIRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    NSString *host = url.host.lowercaseString;
    BOOL isAPIHost =
        [host isEqualToString:@"api.soundcloud.com"] ||
        [host isEqualToString:@"api-v2.soundcloud.com"] ||
        [host isEqualToString:@"api-mobile.soundcloud.com"] ||
        [host isEqualToString:@"graph.soundcloud.com"];
    if (!isAPIHost) return NO;
    if (request.HTTPBodyStream != nil) return NO;
    return YES;
}

// Track authorization fields in SoundCloud API and GraphQL answers.
// Example GraphQL: authorization { monetizable snipped syncable subMidTier subHighTier policy externallyShareable blocked monetizationModel }
static void SCABCleanTrackFlagsInJSON(id object) {
    if ([object isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *dictionary = (NSMutableDictionary *)object;

        BOOL looksLikeTrackFlags =
            dictionary[@"monetizationModel"] != nil ||
            dictionary[@"externallyShareable"] != nil ||
            dictionary[@"subHighTier"] != nil ||
            dictionary[@"subMidTier"] != nil ||
            dictionary[@"snipped"] != nil ||
            (dictionary[@"blocked"] != nil && dictionary[@"monetizable"] != nil);
        if (looksLikeTrackFlags) {
            for (NSString *key in @[@"blocked", @"snipped", @"monetizable", @"subMidTier", @"subHighTier"]) {
                id value = dictionary[key];
                if ([value isKindOfClass:[NSNumber class]]) {
                    dictionary[key] = @NO;
                }
            }
        }

        for (id key in [dictionary allKeys]) {
            id value = dictionary[key];
            if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) {
                SCABCleanTrackFlagsInJSON(value);
            }
        }
    } else if ([object isKindOfClass:[NSMutableArray class]]) {
        for (id value in (NSMutableArray *)object) {
            if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) {
                SCABCleanTrackFlagsInJSON(value);
            }
        }
    }
}

static NSData *SCABRewriteAPIResponse(NSData *data) {
    if (data.length == 0) return data;

    // Quick skip if no track flag keys are in the answer.
    NSArray<NSString *> *markers = @[@"\"snipped\"", @"\"blocked\"", @"\"subHighTier\"", @"\"subMidTier\"", @"\"monetizable\""];
    BOOL hasMarker = NO;
    for (NSString *marker in markers) {
        NSData *markerData = [marker dataUsingEncoding:NSUTF8StringEncoding];
        if ([data rangeOfData:markerData options:0 range:NSMakeRange(0, data.length)].location != NSNotFound) {
            hasMarker = YES;
            break;
        }
    }
    if (!hasMarker) return data;

    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data
                                              options:(NSJSONReadingMutableContainers | NSJSONReadingFragmentsAllowed)
                                                error:&error];
    if (!json) return data;

    SCABCleanTrackFlagsInJSON(json);
    NSData *rewritten = [NSJSONSerialization dataWithJSONObject:json options:0 error:&error];
    return rewritten ?: data;
}

static NSDictionary *SCABGoPlusPlan(void) {
    return @{
        @"vendor": @"apple",
        @"id": @"high_tier",
        @"manageable": @YES,
        @"plan_upsells": @[],
        @"plan_id": @"go-plus",
        @"upsells": @[],
        @"plan_name": @"SoundCloud Go+",
        @"trial_days": @0,
    };
}

static NSArray *SCABGoPlusFeatures(void) {
    return @[
        @{@"name": @"offline_sync", @"enabled": @YES, @"plans": @[@"mid_tier", @"high_tier"]},
        @{@"name": @"no_audio_ads", @"enabled": @YES, @"plans": @[@"mid_tier", @"high_tier"]},
        @{@"name": @"hq_audio", @"enabled": @YES, @"plans": @[@"high_tier"]},
        @{@"name": @"system_playlist_in_library", @"enabled": @YES, @"plans": @[]},
        @{@"name": @"ads_krux", @"enabled": @NO, @"plans": @[]},
        @{@"name": @"new_home", @"enabled": @YES, @"plans": @[]},
        @{@"name": @"spotlight", @"enabled": @NO, @"plans": @[]},
    ];
}

static NSData *SCABRewriteConfigResponse(NSData *data) {
    if (data.length == 0) return data;
    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data
                                              options:NSJSONReadingMutableContainers
                                                error:&error];
    if (![json isKindOfClass:[NSMutableDictionary class]]) return data;

    NSMutableDictionary *dictionary = (NSMutableDictionary *)json;
    dictionary[@"plan"] = SCABGoPlusPlan();
    dictionary[@"features"] = SCABGoPlusFeatures();
    dictionary[@"upsells"] = @{};

    NSData *rewritten = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:&error];
    return rewritten ?: data;
}

static NSData *SCABRewriteGraphQLResponse(NSData *data) {
    if (data.length == 0) return data;
    NSData *marker = [@"appleUpsellsLegacy" dataUsingEncoding:NSUTF8StringEncoding];
    if ([data rangeOfData:marker options:0 range:NSMakeRange(0, data.length)].location == NSNotFound) {
        return data;
    }

    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data
                                              options:NSJSONReadingMutableContainers
                                                error:&error];
    if (![json isKindOfClass:[NSMutableDictionary class]]) return data;

    NSMutableDictionary *dictionary = (NSMutableDictionary *)json;
    id dataDictionary = dictionary[@"data"];
    if (![dataDictionary isKindOfClass:[NSMutableDictionary class]]) return data;

    id upsells = ((NSMutableDictionary *)dataDictionary)[@"appleUpsellsLegacy"];
    if (![upsells isKindOfClass:[NSMutableDictionary class]]) return data;

    ((NSMutableDictionary *)upsells)[@"navBar"] = [NSNull null];
    ((NSMutableDictionary *)upsells)[@"tabBar"] = [NSNull null];

    NSData *rewritten = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:&error];
    return rewritten ?: data;
}

#pragma mark - Ad blocking and configuration URL protocol

@interface SCAdBlockProtocol : NSURLProtocol
@end

@interface SCAdBlockProtocol ()
@property (nonatomic, strong) NSURLSessionDataTask *task;
@end

@implementation SCAdBlockProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    // Skip requests that this protocol started itself.
    if ([NSURLProtocol propertyForKey:@"SCAdBlockHandled" inRequest:request]) return NO;
    if (SCABIsAdBlockEnabled() && SCABIsAdRequest(request)) return YES;
    if (SCABIsFullCatalogueEnabled() &&
        (SCABIsConfigRequest(request) || SCABIsGraphUpsellRequest(request) || SCABIsAPIRequest(request))) {
        return YES;
    }
    return NO;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    if (SCABIsAdBlockEnabled() && SCABIsAdRequest(self.request)) {
        // Ad request: fail at once. Nothing is loaded from the ad server.
        [self.client URLProtocol:self didFailWithError:
            [NSError errorWithDomain:NSURLErrorDomain
                                code:NSURLErrorCannotConnectToHost
                            userInfo:nil]];
        return;
    }

    BOOL isConfig = SCABIsConfigRequest(self.request);
    BOOL isGraphUpsell = SCABIsGraphUpsellRequest(self.request);
    BOOL isAPI = SCABIsAPIRequest(self.request);
    if (!isConfig && !isGraphUpsell && !isAPI) {
        [self.client URLProtocol:self didFailWithError:
            [NSError errorWithDomain:NSURLErrorDomain
                                code:NSURLErrorCannotConnectToHost
                            userInfo:nil]];
        return;
    }

    // Load the real answer, then change it before the app sees it.
    NSMutableURLRequest *fetchRequest = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:@"SCAdBlockHandled" inRequest:fetchRequest];

    __weak SCAdBlockProtocol *weakSelf = self;
    self.task = [[NSURLSession sharedSession] dataTaskWithRequest:fetchRequest
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            SCAdBlockProtocol *strongSelf = weakSelf;
            if (!strongSelf) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SCAdBlockProtocol *innerSelf = strongSelf;
                if (!innerSelf.task) return;
                innerSelf.task = nil;

                if (error) {
                    [innerSelf.client URLProtocol:innerSelf didFailWithError:error];
                    return;
                }

                NSData *body = data;
                if (SCABIsConfigRequest(innerSelf.request)) {
                    body = SCABRewriteConfigResponse(body);
                } else if (SCABIsGraphUpsellRequest(innerSelf.request)) {
                    body = SCABRewriteGraphQLResponse(body);
                } else if (SCABIsAPIRequest(innerSelf.request)) {
                    body = SCABRewriteAPIResponse(body);
                }

                // The body is now plain JSON, so drop the old length and encoding headers.
                NSURLResponse *finalResponse = response;
                if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
                    NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
                    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
                    for (NSString *key in http.allHeaderFields) {
                        NSString *lower = key.lowercaseString;
                        if ([lower isEqualToString:@"content-length"] ||
                            [lower isEqualToString:@"content-encoding"] ||
                            [lower isEqualToString:@"transfer-encoding"]) {
                            continue;
                        }
                        headers[key] = http.allHeaderFields[key];
                    }
                    finalResponse = [[NSHTTPURLResponse alloc] initWithURL:http.URL
                                                                statusCode:http.statusCode
                                                               HTTPVersion:@"HTTP/1.1"
                                                              headerFields:headers];
                }

                [innerSelf.client URLProtocol:innerSelf
                            didReceiveResponse:finalResponse
                            cacheStoragePolicy:NSURLCacheStorageNotAllowed];
                if (body.length > 0) {
                    [innerSelf.client URLProtocol:innerSelf didLoadData:body];
                }
                [innerSelf.client URLProtocolDidFinishLoading:innerSelf];
            });
        }];
    [self.task resume];
}

- (void)stopLoading {
    [self.task cancel];
    self.task = nil;
}

@end

#pragma mark - Add the protocol to every URL session

static NSArray *(*SCABOriginalProtocolClasses)(id, SEL);

static NSArray *SCABProtocolClasses(id self, SEL _cmd) {
    NSArray *classes = SCABOriginalProtocolClasses ? SCABOriginalProtocolClasses(self, _cmd) : nil;
    if (!classes) classes = @[];
    if (!SCABIsAdBlockEnabled() && !SCABIsFullCatalogueEnabled()) return classes;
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

#pragma mark - Full catalogue

// When this is on, tracks that SoundCloud marks as previews (snipped), Go+ only
// (monetizable, subMidTier, subHighTier) or blocked in your region play in full.
// The flags live on the play queue track objects: the old ObjC PlayQueueTrack,
// the Swift PlayQueueItemTrackEntity, PlayQueueItemProxy and the lazy Playback track.

static Method SCABOwnInstanceMethod(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method found = NULL;
    for (unsigned int i = 0; i < count; i++) {
        if (sel_isEqual(method_getName(methods[i]), sel)) {
            found = methods[i];
            break;
        }
    }
    if (methods) free(methods);
    return found;
}

// BOOL getter: returns NO when the toggle is on, the real value when it is off.
static void SCABHookBoolGetterNo(const char *className, const char *selectorName) {
    Class cls = objc_getClass(className);
    if (!cls) return;

    SEL sel = sel_registerName(selectorName);
    Method method = SCABOwnInstanceMethod(cls, sel);
    if (!method) return;

    IMP original = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^BOOL(id _self) {
        if (SCABIsFullCatalogueEnabled()) return NO;
        return ((BOOL (*)(id, SEL))original)(_self, sel);
    });
    method_setImplementation(method, replacement);
}

// BOOL getter that returns YES when the toggle is on.
static void SCABHookBoolGetterYes(const char *className, const char *selectorName) {
    Class cls = objc_getClass(className);
    if (!cls) return;

    SEL sel = sel_registerName(selectorName);
    Method method = SCABOwnInstanceMethod(cls, sel);
    if (!method) return;

    IMP original = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^BOOL(id _self) {
        if (SCABIsFullCatalogueEnabled()) return YES;
        return ((BOOL (*)(id, SEL))original)(_self, sel);
    });
    method_setImplementation(method, replacement);
}

// BOOL setter: drops the write when the toggle is on, so the value stays NO.
static void SCABHookBoolSetterNo(const char *className, const char *selectorName) {
    Class cls = objc_getClass(className);
    if (!cls) return;

    SEL sel = sel_registerName(selectorName);
    Method method = SCABOwnInstanceMethod(cls, sel);
    if (!method) return;

    IMP original = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^void(id _self, BOOL value) {
        if (SCABIsFullCatalogueEnabled()) return;
        ((void (*)(id, SEL, BOOL))original)(_self, sel, value);
    });
    method_setImplementation(method, replacement);
}

// BOOL method with one object argument (for example isItemMonetizable:).
static void SCABHookBoolGetterWithObjectNo(const char *className, const char *selectorName) {
    Class cls = objc_getClass(className);
    if (!cls) return;

    SEL sel = sel_registerName(selectorName);
    Method method = SCABOwnInstanceMethod(cls, sel);
    if (!method) return;

    IMP original = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^BOOL(id _self, id argument) {
        if (SCABIsFullCatalogueEnabled()) return NO;
        return ((BOOL (*)(id, SEL, id))original)(_self, sel, argument);
    });
    method_setImplementation(method, replacement);
}

static void SCABInstallFullCatalogueHooks(void) {
    const char *classes[] = {
        "PlayQueueTrack",
        "_TtC10SoundCloud24PlayQueueItemTrackEntity",
        "PlayQueueItemProxy",
        "_TtC8PlaybackP33_369B6C52DBDDC945B3752121F00627CA22LazyPlayQueueItemTrack",
    };
    const char *getters[] = {
        "snipped",
        "blocked",
        "monetizable",
        "subMidTier",
        "subHighTier",
        "isMonetizable",
        "isMonetizableAdGeo",
    };
    const char *setters[] = {
        "setSnipped:",
        "setBlocked:",
        "setMonetizable:",
        "setSubMidTier:",
        "setSubHighTier:",
    };

    for (size_t c = 0; c < sizeof(classes) / sizeof(classes[0]); c++) {
        for (size_t g = 0; g < sizeof(getters) / sizeof(getters[0]); g++) {
            SCABHookBoolGetterNo(classes[c], getters[g]);
        }
        for (size_t s = 0; s < sizeof(setters) / sizeof(setters[0]); s++) {
            SCABHookBoolSetterNo(classes[c], setters[s]);
        }
    }

    SCABHookBoolGetterWithObjectNo("AdPlayQueueManager", "isItemMonetizable:");

    // No paywall or upsell screens.
    SCABHookBoolGetterNo("_TtC10SoundCloud13UpsellManager", "shouldUpsell");
    SCABHookBoolGetterNo("_TtC10SoundCloud13UpsellManager", "shouldUpsellCreator");
    SCABHookBoolGetterNo("_TtC10SoundCloud13UpsellManager", "shouldShowTabBarUpsell");
    SCABHookBoolGetterNo("_TtC10SoundCloud13UpsellManager", "shouldUpsellGoLite");
    SCABHookBoolGetterWithObjectNo("_TtC10SoundCloud13UpsellManager", "shouldUpsellForTrack:");
    SCABHookBoolGetterWithObjectNo("_TtC10SoundCloud13UpsellManager", "shouldUpsellForPlaylist:");
    SCABHookBoolGetterYes("_TtC10SoundCloud13UpsellManager", "canNotUpsell");
    SCABHookBoolGetterNo("_TtC10SoundCloud17GoLitePlanManager", "isGoLiteAvailable");

    // Go+ user features look enabled.
    SCABHookBoolGetterYes("_TtC10SoundCloud19UserFeaturesService", "isNoAudioAdsEnabled");
    SCABHookBoolGetterYes("_TtC10SoundCloud19UserFeaturesService", "isHQAudioFeatureEnabled");
    SCABHookBoolGetterYes("_TtC10SoundCloud19UserFeaturesService", "isOfflineSyncFeatureEnabled");

    // The track data model in SCData (Core Data and the legacy API model) carries the
    // policy flags the track list, track page and availability logic read. Clear them
    // at the source too, so a Go+ track is not shown as "Not available".
    const char *trackClasses[] = {
        "_CDTrack", "CDTrack",
        "_CDPlayable", "CDPlayable",
        "_CDTranscoding", "CDTranscoding",
        "_MobileApiTrack", "MobileApiTrack",
        "_MobileApiTranscoding", "MobileApiTranscoding",
    };
    const char *trackGetters[] = {
        "blocked",
        "snipped",
        "monetizable",
        "subMidTier",
        "subHighTier",
        "isBlocked",
        "isSnipped",
        "isMonetizable",
        "geoblocked",
        "isGeoblocked",
    };
    const char *trackSetters[] = {
        "setBlocked:",
        "setSnipped:",
        "setMonetizable:",
        "setSubMidTier:",
        "setSubHighTier:",
    };
    for (size_t c = 0; c < sizeof(trackClasses) / sizeof(trackClasses[0]); c++) {
        for (size_t g = 0; g < sizeof(trackGetters) / sizeof(trackGetters[0]); g++) {
            SCABHookBoolGetterNo(trackClasses[c], trackGetters[g]);
        }
        for (size_t s = 0; s < sizeof(trackSetters) / sizeof(trackSetters[0]); s++) {
            SCABHookBoolSetterNo(trackClasses[c], trackSetters[s]);
        }
        SCABHookBoolGetterYes(trackClasses[c], "isPlayable");
    }
}

#pragma mark - Settings menu

@interface SCABSettingsViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UISwitch *adBlockSwitch;
@property (nonatomic, strong) UISwitch *fullCatalogueSwitch;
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

    self.fullCatalogueSwitch = [[UISwitch alloc] init];
    self.fullCatalogueSwitch.on = SCABIsFullCatalogueEnabled();
    [self.fullCatalogueSwitch addTarget:self
                                 action:@selector(fullCatalogueChanged:)
                       forControlEvents:UIControlEventValueChanged];
}

- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)adBlockChanged:(UISwitch *)sender {
    SCABSetAdBlockEnabled(sender.isOn);
}

- (void)fullCatalogueChanged:(UISwitch *)sender {
    SCABSetFullCatalogueEnabled(sender.isOn);
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"Features";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"Ad blocker removes audio ads, banners and ad network requests. Full catalogue plays preview-only, Go+ and region-blocked tracks in full.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const cellID = @"SCABFeatureCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellID];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    if (indexPath.row == 0) {
        cell.textLabel.text = @"Ad blocker";
        cell.accessoryView = self.adBlockSwitch;
    } else {
        cell.textLabel.text = @"Full catalogue";
        cell.accessoryView = self.fullCatalogueSwitch;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) {
        self.adBlockSwitch.on = !self.adBlockSwitch.isOn;
        SCABSetAdBlockEnabled(self.adBlockSwitch.isOn);
    } else {
        self.fullCatalogueSwitch.on = !self.fullCatalogueSwitch.isOn;
        SCABSetFullCatalogueEnabled(self.fullCatalogueSwitch.isOn);
    }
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

#pragma mark - Sideload fixes

// The app is signed again with a different bundle ID and without SoundCloud's app groups
// and keychain access group. SoundCloud needs them:
//  - It opens its database for writing only when its bundle ID is com.soundcloud.TouchApp.
//    With any other bundle ID it opens a read-only copy and the first launch crashes.
//  - Its database and settings live in the app group group.com.soundcloud.ios.
//  - Its login items live in its keychain access group.
// When the real group is not available, this code redirects it to a folder inside the
// app's own Library folder and to the keychain group the app can use.

static NSString *const SCABOriginalBundleID = @"com.soundcloud.TouchApp";
static NSString *const SCABGroupFolder = @"SCABAppGroups";
static NSString *const SCABGroupMarker = @"/SCABAppGroups/";

#pragma mark App group container

static NSURL *SCABFallbackGroupContainer(NSString *groupIdentifier) {
    NSURL *library = [[[NSFileManager defaultManager] URLsForDirectory:NSLibraryDirectory
                                                             inDomains:NSUserDomainMask] firstObject];
    NSURL *container = [[library URLByAppendingPathComponent:SCABGroupFolder isDirectory:YES]
        URLByAppendingPathComponent:groupIdentifier isDirectory:YES];

    [[NSFileManager defaultManager] createDirectoryAtURL:container
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:nil];
    return container;
}

static NSURL *(*SCABOrigGroupContainerURL)(id, SEL, NSString *);

static NSURL *SCABGroupContainerURL(id self, SEL _cmd, NSString *groupIdentifier) {
    NSURL *container = SCABOrigGroupContainerURL ? SCABOrigGroupContainerURL(self, _cmd, groupIdentifier) : nil;
    if (container || groupIdentifier.length == 0) return container;
    return SCABFallbackGroupContainer(groupIdentifier);
}

#pragma mark App group user defaults

@interface NSUserDefaults (SCABPrivate)
- (instancetype)_initWithSuiteName:(NSString *)suiteName container:(NSURL *)container;
@end

static id (*SCABOrigInitWithSuiteName)(id, SEL, NSString *);
static id (*SCABOrigInitWithSuiteNameContainer)(id, SEL, NSString *, NSURL *);

static id SCABInitWithSuiteName(id self, SEL _cmd, NSString *suiteName) {
    if ([suiteName hasPrefix:@"group."]) {
        NSURL *container = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:suiteName];
        if (![container.path containsString:SCABGroupMarker]) {
            return SCABOrigInitWithSuiteName(self, _cmd, suiteName);
        }
        return SCABOrigInitWithSuiteName(self, _cmd, [@"scab." stringByAppendingString:suiteName]);
    }
    return SCABOrigInitWithSuiteName(self, _cmd, suiteName);
}

static id SCABInitWithSuiteNameContainer(id self, SEL _cmd, NSString *suiteName, NSURL *container) {
    if ([container.path containsString:SCABGroupMarker]) {
        NSString *mapped = [suiteName hasPrefix:@"group."] ? [@"scab." stringByAppendingString:suiteName] : suiteName;
        return SCABOrigInitWithSuiteNameContainer(self, _cmd, mapped, nil);
    }
    return SCABOrigInitWithSuiteNameContainer(self, _cmd, suiteName, container);
}

#pragma mark Bundle identifier

static NSString *(*SCABOrigBundleIdentifier)(id, SEL);

static NSString *SCABBundleIdentifier(id self, SEL _cmd) {
    if (self == [NSBundle mainBundle]) return SCABOriginalBundleID;
    return SCABOrigBundleIdentifier(self, _cmd);
}

static id (*SCABOrigObjectForInfoDictionaryKey)(id, SEL, NSString *);

static id SCABObjectForInfoDictionaryKey(id self, SEL _cmd, NSString *key) {
    if (self == [NSBundle mainBundle] && [key isEqualToString:@"CFBundleIdentifier"]) {
        return SCABOriginalBundleID;
    }
    return SCABOrigObjectForInfoDictionaryKey(self, _cmd, key);
}

static NSDictionary *(*SCABOrigInfoDictionary)(id, SEL);

static NSDictionary *SCABInfoDictionary(id self, SEL _cmd) {
    NSDictionary *info = SCABOrigInfoDictionary ? SCABOrigInfoDictionary(self, _cmd) : nil;
    if (self != [NSBundle mainBundle] || [info[@"CFBundleIdentifier"] isEqualToString:SCABOriginalBundleID]) {
        return info;
    }
    NSMutableDictionary *spoofed = [info mutableCopy];
    spoofed[@"CFBundleIdentifier"] = SCABOriginalBundleID;
    return spoofed;
}

static NSBundle *(*SCABOrigBundleWithIdentifier)(id, SEL, NSString *);

static NSBundle *SCABBundleWithIdentifier(id self, SEL _cmd, NSString *identifier) {
    if ([identifier isEqualToString:SCABOriginalBundleID]) return [NSBundle mainBundle];
    return SCABOrigBundleWithIdentifier ? SCABOrigBundleWithIdentifier(self, _cmd, identifier) : nil;
}

static NSURL *(*SCABOrigAppStoreReceiptURL)(id, SEL);

static NSURL *SCABAppStoreReceiptURL(id self, SEL _cmd) {
    NSURL *url = SCABOrigAppStoreReceiptURL ? SCABOrigAppStoreReceiptURL(self, _cmd) : nil;
    if ([url.lastPathComponent isEqualToString:@"sandboxReceipt"]) {
        return [[url URLByDeletingLastPathComponent] URLByAppendingPathComponent:@"receipt"];
    }
    return url;
}

#pragma mark Keychain access group

static NSString *SCABKeychainAccessGroup;

static NSString *SCABResolveKeychainAccessGroup(void) {
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: @"SCAdBlock",
        (__bridge id)kSecAttrAccount: @"SCAdBlockAccessGroupProbe",
        (__bridge id)kSecReturnAttributes: @YES
    };

    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) {
        status = SecItemAdd((__bridge CFDictionaryRef)query, &result);
    }

    if (status != errSecSuccess || !result) {
        return nil;
    }

    NSDictionary *attributes = (__bridge_transfer NSDictionary *)result;
    return attributes[(__bridge id)kSecAttrAccessGroup];
}

static NSString *SCABGroupTag(NSString *group) {
    return [@"scab:" stringByAppendingString:group];
}

static BOOL SCABShouldRemapGroup(NSString *group) {
    return group && ![group isEqualToString:SCABKeychainAccessGroup] && ![group isEqualToString:@"com.apple.token"];
}

static NSDictionary *SCABRemapAccessGroup(CFDictionaryRef query) {
    if (!query || !CFDictionaryContainsKey(query, kSecAttrAccessGroup)) return nil;

    NSMutableDictionary *mutableQuery = [(__bridge NSDictionary *)query mutableCopy];
    NSString *group = mutableQuery[(__bridge id)kSecAttrAccessGroup];
    if (!SCABShouldRemapGroup(group)) return nil;

    if (SCABKeychainAccessGroup) {
        mutableQuery[(__bridge id)kSecAttrAccessGroup] = SCABKeychainAccessGroup;
    } else {
        [mutableQuery removeObjectForKey:(__bridge id)kSecAttrAccessGroup];
    }

    // Only password items have a description attribute (keys and certificates do not)
    id itemClass = mutableQuery[(__bridge id)kSecClass];
    if ([itemClass isEqual:(__bridge id)kSecClassGenericPassword] ||
        [itemClass isEqual:(__bridge id)kSecClassInternetPassword]) {
        mutableQuery[(__bridge id)kSecAttrDescription] = SCABGroupTag(group);
    }

    return mutableQuery;
}

static OSStatus (*SCABOrigSecItemUpdate)(CFDictionaryRef, CFDictionaryRef);
static OSStatus (*SCABOrigSecItemAdd)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*SCABOrigSecItemCopyMatching)(CFDictionaryRef, CFTypeRef *);
static OSStatus (*SCABOrigSecItemDelete)(CFDictionaryRef);

// An item with the same service and account may already exist without our group tag
// (left by another sideloaded copy of the app). Take that item over.
static OSStatus SCABReplaceUntaggedDuplicate(NSDictionary *item) {
    NSArray *primaryKeys = @[
        (__bridge id)kSecClass, (__bridge id)kSecAttrService, (__bridge id)kSecAttrAccount,
        (__bridge id)kSecAttrServer, (__bridge id)kSecAttrProtocol, (__bridge id)kSecAttrPort,
        (__bridge id)kSecAttrPath, (__bridge id)kSecAttrAccessGroup, (__bridge id)kSecAttrSynchronizable
    ];

    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    NSMutableDictionary *update = [NSMutableDictionary dictionary];
    for (id key in item) {
        if ([primaryKeys containsObject:key]) {
            query[key] = item[key];
        } else if (![key hasPrefix:@"r_"] && ![key hasPrefix:@"m_"] && ![key hasPrefix:@"u_"]) {
            update[key] = item[key];
        }
    }

    return SCABOrigSecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
}

static OSStatus SCABSecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    NSDictionary *remapped = SCABRemapAccessGroup(attributes);
    OSStatus status = SCABOrigSecItemAdd(remapped ? (__bridge CFDictionaryRef)remapped : attributes, result);

    if (status == errSecDuplicateItem && remapped[(__bridge id)kSecAttrDescription]) {
        status = SCABReplaceUntaggedDuplicate(remapped);
        if (result) *result = NULL;
    }
    return status;
}

static OSStatus SCABSecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    NSDictionary *remapped = SCABRemapAccessGroup(query);
    return SCABOrigSecItemCopyMatching(remapped ? (__bridge CFDictionaryRef)remapped : query, result);
}

static OSStatus SCABSecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributesToUpdate) {
    NSDictionary *remappedQuery = SCABRemapAccessGroup(query);
    NSDictionary *remappedAttributes = SCABRemapAccessGroup(attributesToUpdate);

    return SCABOrigSecItemUpdate(
        remappedQuery ? (__bridge CFDictionaryRef)remappedQuery : query,
        remappedAttributes ? (__bridge CFDictionaryRef)remappedAttributes : attributesToUpdate);
}

static OSStatus SCABSecItemDelete(CFDictionaryRef query) {
    NSDictionary *remapped = SCABRemapAccessGroup(query);
    return SCABOrigSecItemDelete(remapped ? (__bridge CFDictionaryRef)remapped : query);
}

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
        // --- sideload fixes (run first) ---

        // App group containers and app group user defaults.
        SCABSwizzle([NSFileManager class],
                    @selector(containerURLForSecurityApplicationGroupIdentifier:),
                    (IMP)SCABGroupContainerURL,
                    (IMP *)&SCABOrigGroupContainerURL);
        SCABSwizzle([NSUserDefaults class],
                    @selector(initWithSuiteName:),
                    (IMP)SCABInitWithSuiteName,
                    (IMP *)&SCABOrigInitWithSuiteName);
        if (class_getInstanceMethod([NSUserDefaults class], @selector(_initWithSuiteName:container:))) {
            SCABSwizzle([NSUserDefaults class],
                        @selector(_initWithSuiteName:container:),
                        (IMP)SCABInitWithSuiteNameContainer,
                        (IMP *)&SCABOrigInitWithSuiteNameContainer);
        }

        // The app's code must see its real bundle ID.
        SCABSwizzle([NSBundle class],
                    @selector(bundleIdentifier),
                    (IMP)SCABBundleIdentifier,
                    (IMP *)&SCABOrigBundleIdentifier);
        SCABSwizzle([NSBundle class],
                    @selector(objectForInfoDictionaryKey:),
                    (IMP)SCABObjectForInfoDictionaryKey,
                    (IMP *)&SCABOrigObjectForInfoDictionaryKey);
        SCABSwizzle([NSBundle class],
                    @selector(infoDictionary),
                    (IMP)SCABInfoDictionary,
                    (IMP *)&SCABOrigInfoDictionary);
        if (class_getClassMethod([NSBundle class], @selector(bundleWithIdentifier:))) {
            SCABSwizzle(object_getClass([NSBundle class]),
                        @selector(bundleWithIdentifier:),
                        (IMP)SCABBundleWithIdentifier,
                        (IMP *)&SCABOrigBundleWithIdentifier);
        }
        SCABSwizzle([NSBundle class],
                    @selector(appStoreReceiptURL),
                    (IMP)SCABAppStoreReceiptURL,
                    (IMP *)&SCABOrigAppStoreReceiptURL);

        // Keychain: move items to the access group this signature can use.
        SCABKeychainAccessGroup = SCABResolveKeychainAccessGroup();
        struct rebinding keychainRebindings[4] = {
            {"SecItemAdd", (void *)SCABSecItemAdd, (void **)&SCABOrigSecItemAdd},
            {"SecItemCopyMatching", (void *)SCABSecItemCopyMatching, (void **)&SCABOrigSecItemCopyMatching},
            {"SecItemUpdate", (void *)SCABSecItemUpdate, (void **)&SCABOrigSecItemUpdate},
            {"SecItemDelete", (void *)SCABSecItemDelete, (void **)&SCABOrigSecItemDelete},
        };
        rebind_symbols(keychainRebindings, 4);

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

        // --- full catalogue ---
        SCABInstallFullCatalogueHooks();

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
