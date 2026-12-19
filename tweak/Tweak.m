#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <MediaPlayer/MediaPlayer.h>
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

static NSString *const SCABLiquidGlassDefaultsKey = @"ven.tweak.liquidglass.enabled";

static BOOL SCABIsLiquidGlassEnabled(void) {
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:SCABLiquidGlassDefaultsKey];
    return value == nil ? YES : [value boolValue];
}

static void SCABSetLiquidGlassEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:SCABLiquidGlassDefaultsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static NSString *const SCABLyricsDefaultsKey = @"ven.tweak.lyrics.enabled";

static BOOL SCABIsLyricsEnabled(void) {
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:SCABLyricsDefaultsKey];
    return value == nil ? YES : [value boolValue];
}

static void SCABSetLyricsEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:SCABLyricsDefaultsKey];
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

// Full catalogue: SoundCloud keeps the preview length (about 30 s) in playableDuration and the whole
// song in fullDuration. After the flags are cleared the full stream plays, but the player still treats
// a seek past playableDuration as the end of the track and moves to the next item. While the toggle is
// on, playableDuration returns fullDuration, so seeks and the lyrics button stay in the full song.
static _Thread_local BOOL SCABInDurationHook;

static void SCABHookPlayableDurationOnClass(Class cls) {
    if (!cls) return;
    SEL playableSel = sel_registerName("playableDuration");
    SEL fullSel = sel_registerName("fullDuration");
    Method playable = SCABOwnInstanceMethod(cls, playableSel);
    Method full = SCABOwnInstanceMethod(cls, fullSel);
    if (!playable || !full) return;
    char *playableType = method_copyReturnType(playable);
    char *fullType = method_copyReturnType(full);
    BOOL isDouble = playableType && fullType && playableType[0] == 'd' && fullType[0] == 'd';
    if (!isDouble) {
        if (playableType) free(playableType);
        if (fullType) free(fullType);
        return;
    }
    free(playableType);
    free(fullType);
    IMP originalPlayable = method_getImplementation(playable);
    IMP originalFull = method_getImplementation(full);
    IMP replacement = imp_implementationWithBlock(^double(id _self) {
        if (SCABInDurationHook) return ((double (*)(id, SEL))originalPlayable)(_self, playableSel);
        if (!SCABIsFullCatalogueEnabled()) return ((double (*)(id, SEL))originalPlayable)(_self, playableSel);
        double playableValue = ((double (*)(id, SEL))originalPlayable)(_self, playableSel);
        SCABInDurationHook = YES;
        double fullValue = ((double (*)(id, SEL))originalFull)(_self, fullSel);
        SCABInDurationHook = NO;
        return fullValue > playableValue ? fullValue : playableValue;
    });
    method_setImplementation(playable, replacement);
}

static void SCABInstallPlayableDurationHooks(void) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    Class *classes = (Class *)malloc(sizeof(Class) * (NSUInteger)count);
    if (!classes) return;
    count = objc_getClassList(classes, count);
    SEL playableSel = sel_registerName("playableDuration");
    SEL fullSel = sel_registerName("fullDuration");
    for (int i = 0; i < count; i++) {
        Class cls = classes[i];
        if (!class_getInstanceMethod(cls, playableSel)) continue;
        if (!class_getInstanceMethod(cls, fullSel)) continue;
        SCABHookPlayableDurationOnClass(cls);
    }
    free(classes);
}

#pragma mark - Liquid Glass UI

// A liquid glass pane is a UIVisualEffectView with UIGlassEffect (iOS 26+), with a
// dark chrome blur as the fallback. It is placed behind the content of the view it
// styles. The Liquid Glass toggle styles the tab bar, the navigation bars, the tweak
// menu and the lyrics sheet.

static char SCABGlassPaneKey;
static char SCABBarAppearanceKey;
static char SCABGlassSheenKey;

static UIVisualEffect *SCABGlassEffect(void) {
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    if (glassClass && [glassClass respondsToSelector:@selector(effectWithStyle:)]) {
        IMP imp = [glassClass methodForSelector:@selector(effectWithStyle:)];
        if (imp) {
            id (*makeEffect)(id, SEL, NSInteger) = (void *)imp;
            id effect = makeEffect(glassClass, @selector(effectWithStyle:), 0);
            if ([effect isKindOfClass:[UIVisualEffect class]]) return (UIVisualEffect *)effect;
        }
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
}

// Styles a glass surface with the extra liquid glass layers:
// tint, specular edge light (border + inner rim), diagonal sheen and a capsule shape.
static void SCABShapeGlass(UIView *glass, CGFloat radius) {
    if (!glass) return;
    glass.layer.cornerRadius = radius;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.clipsToBounds = (radius > 0.0);
    glass.layer.borderWidth = 0.5;
    glass.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;

    BOOL dark = glass.traitCollection.userInterfaceStyle != UIUserInterfaceStyleLight;
    UIColor *tint = dark ? [UIColor colorWithWhite:1.0 alpha:0.07] : [UIColor colorWithWhite:1.0 alpha:0.45];
    if ([glass isKindOfClass:[UIVisualEffectView class]]) {
        ((UIVisualEffectView *)glass).contentView.backgroundColor = tint;
    }

    CAGradientLayer *sheen = objc_getAssociatedObject(glass, &SCABGlassSheenKey);
    if (!sheen) {
        sheen = [CAGradientLayer layer];
        sheen.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.35].CGColor,
                         (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                         (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                         (id)[UIColor colorWithWhite:1.0 alpha:0.15].CGColor];
        sheen.locations = @[@0.0, @0.35, @0.65, @1.0];
        sheen.startPoint = CGPointMake(0.0, 0.0);
        sheen.endPoint = CGPointMake(1.0, 1.0);
        [glass.layer addSublayer:sheen];
        objc_setAssociatedObject(glass, &SCABGlassSheenKey, sheen, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    sheen.frame = glass.bounds;
    sheen.cornerRadius = radius;
    sheen.cornerCurve = kCACornerCurveContinuous;
    sheen.hidden = NO;
    [CATransaction commit];

    // Bright top-left rim and dimmer bottom-right rim.
    glass.layer.shadowColor = [UIColor whiteColor].CGColor;
    glass.layer.shadowOpacity = 0.0;
    glass.layer.shadowRadius = 0.0;
    glass.layer.shadowOffset = CGSizeZero;
}

static UIVisualEffectView *SCABGlassPane(UIView *host) {
    if (!host) return nil;
    UIVisualEffectView *pane = objc_getAssociatedObject(host, &SCABGlassPaneKey);
    if (!pane) {
        pane = [[UIVisualEffectView alloc] initWithEffect:SCABGlassEffect()];
        pane.userInteractionEnabled = NO;
        pane.translatesAutoresizingMaskIntoConstraints = YES;
        pane.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        pane.layer.zPosition = -1.0;
        objc_setAssociatedObject(host, &SCABGlassPaneKey, pane, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (pane.superview != host) {
        [host insertSubview:pane atIndex:0];
    }
    return pane;
}

static void SCABSetGlass(UIView *host, BOOL on, CGFloat radius) {
    if (!host) return;
    UIVisualEffectView *pane = objc_getAssociatedObject(host, &SCABGlassPaneKey);
    if (!on) {
        if (pane) pane.hidden = YES;
        return;
    }
    pane = SCABGlassPane(host);
    pane.hidden = NO;
    pane.frame = host.bounds;
    SCABShapeGlass(pane, radius);
}

static void SCABRefreshGlassInView(UIView *view) {
    if (!view) return;
    if ([view isKindOfClass:[UITabBar class]] || [view isKindOfClass:[UINavigationBar class]]) {
        [view setNeedsLayout];
    }
    for (UIView *subview in view.subviews) {
        SCABRefreshGlassInView(subview);
    }
}

static void SCABRefreshLiquidGlass(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            for (UIView *subview in [window.subviews copy]) {
                NSString *identifier = subview.accessibilityIdentifier;
                if ([identifier isEqualToString:@"ven_lyrics_button"] ||
                    [identifier isEqualToString:@"ven_tweak_button"] ||
                    [identifier isEqualToString:@"ven_player_row"]) {
                    [subview removeFromSuperview];
                }
            }
            SCABRefreshGlassInView(window);
            [window layoutIfNeeded];
        }
    }
}

static void SCABConfigureTransparentBar(UIView *bar) {
    if (objc_getAssociatedObject(bar, &SCABBarAppearanceKey)) return;
    objc_setAssociatedObject(bar, &SCABBarAppearanceKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if ([bar isKindOfClass:[UITabBar class]]) {
        UITabBar *tabBar = (UITabBar *)bar;
        UITabBarAppearance *appearance = [[UITabBarAppearance alloc] init];
        [appearance configureWithTransparentBackground];
        appearance.backgroundEffect = nil;
        appearance.backgroundColor = [UIColor clearColor];
        tabBar.standardAppearance = appearance;
        tabBar.scrollEdgeAppearance = appearance;
        tabBar.backgroundColor = [UIColor clearColor];
        tabBar.backgroundImage = [UIImage new];
        tabBar.shadowImage = [UIImage new];
    } else if ([bar isKindOfClass:[UINavigationBar class]]) {
        UINavigationBar *navBar = (UINavigationBar *)bar;
        UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
        [appearance configureWithTransparentBackground];
        appearance.backgroundEffect = nil;
        appearance.backgroundColor = [UIColor clearColor];
        navBar.standardAppearance = appearance;
        navBar.scrollEdgeAppearance = appearance;
        navBar.compactAppearance = appearance;
        navBar.backgroundColor = [UIColor clearColor];
    }
}

static void (*SCABOrigTabBarLayoutSubviews)(id, SEL);
static void (*SCABOrigNavigationBarLayoutSubviews)(id, SEL);

static void SCABTabBarLayoutSubviews(id self, SEL _cmd) {
    if (SCABOrigTabBarLayoutSubviews) SCABOrigTabBarLayoutSubviews(self, _cmd);
    UIView *bar = (UIView *)self;
    if (!SCABIsLiquidGlassEnabled()) {
        UIVisualEffectView *pane = objc_getAssociatedObject(bar, &SCABGlassPaneKey);
        if (pane) pane.hidden = YES;
        return;
    }
    SCABConfigureTransparentBar(bar);
    UIVisualEffectView *pane = SCABGlassPane(bar);
    pane.hidden = NO;
    // Floating capsule, 8 pt from the sides and 6 pt from the top/bottom.
    pane.frame = CGRectInset(bar.bounds, 8.0, 6.0);
    if (pane.frame.size.height < 20.0) pane.frame = bar.bounds;
    SCABShapeGlass(pane, pane.frame.size.height / 2.0);
}

static void SCABNavigationBarLayoutSubviews(id self, SEL _cmd) {
    if (SCABOrigNavigationBarLayoutSubviews) SCABOrigNavigationBarLayoutSubviews(self, _cmd);
    UIView *bar = (UIView *)self;
    if (!SCABIsLiquidGlassEnabled()) {
        UIVisualEffectView *pane = objc_getAssociatedObject(bar, &SCABGlassPaneKey);
        if (pane) pane.hidden = YES;
        return;
    }
    SCABConfigureTransparentBar(bar);
    UIVisualEffectView *pane = SCABGlassPane(bar);
    pane.hidden = NO;
    pane.frame = bar.bounds;
    SCABShapeGlass(pane, 0.0);
}

@interface SCABGlassButton : UIButton
@end

@implementation SCABGlassButton

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self addTarget:self action:@selector(glassPressDown) forControlEvents:UIControlEventTouchDown];
        [self addTarget:self action:@selector(glassPressUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    }
    return self;
}

- (void)glassPressDown {
    if (!SCABIsLiquidGlassEnabled()) return;
    [UIView animateWithDuration:0.35 delay:0.0 usingSpringWithDamping:0.55 initialSpringVelocity:1.0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.transform = CGAffineTransformMakeScale(0.96, 0.96);
        self.alpha = 0.92;
    } completion:nil];
}

- (void)glassPressUp {
    if (!SCABIsLiquidGlassEnabled()) return;
    [UIView animateWithDuration:0.35 delay:0.0 usingSpringWithDamping:0.55 initialSpringVelocity:1.0
                        options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.transform = CGAffineTransformIdentity;
        self.alpha = 1.0;
    } completion:nil];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIVisualEffectView *pane = objc_getAssociatedObject(self, &SCABGlassPaneKey);
    if (!SCABIsLiquidGlassEnabled()) {
        if (pane) pane.hidden = YES;
        return;
    }
    if (!pane) {
        pane = [[UIVisualEffectView alloc] initWithEffect:SCABGlassEffect()];
        pane.userInteractionEnabled = NO;
        objc_setAssociatedObject(self, &SCABGlassPaneKey, pane, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (pane.superview != self) [self insertSubview:pane atIndex:0];
    pane.hidden = NO;
    pane.frame = self.bounds;
    SCABShapeGlass(pane, self.bounds.size.height / 2.0);
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.28f;
    self.layer.shadowRadius = 16.0;
    self.layer.shadowOffset = CGSizeMake(0.0, 8.0);
    [self sendSubviewToBack:pane];
}

@end

static UIButton *SCABMakeRoundGlassButton(NSString *imageName, NSString *label) {
    UIButton *button = [SCABGlassButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.image = [UIImage systemImageNamed:imageName];
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(12.0, 12.0, 12.0, 12.0);
    configuration.baseBackgroundColor = [UIColor clearColor];
    configuration.baseForegroundColor = [UIColor labelColor];
    button.configuration = configuration;
    button.accessibilityLabel = label;
    return button;
}

static UIButton *SCABMakePillButton(NSString *title, NSString *imageName) {
    UIButton *button = [SCABGlassButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.title = title;
    configuration.image = [UIImage systemImageNamed:imageName];
    configuration.imagePlacement = NSDirectionalRectEdgeLeading;
    configuration.imagePadding = 6.0;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(8.0, 15.0, 8.0, 15.0);
    if (SCABIsLiquidGlassEnabled()) {
        configuration.baseBackgroundColor = [UIColor clearColor];
        configuration.baseForegroundColor = [UIColor labelColor];
    } else {
        configuration.baseBackgroundColor = [UIColor secondarySystemBackgroundColor];
        configuration.baseForegroundColor = [UIColor labelColor];
    }
    button.configuration = configuration;
    button.layer.shadowColor = [UIColor blackColor].CGColor;
    button.layer.shadowOpacity = 0.18f;
    button.layer.shadowRadius = 10.0;
    button.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    return button;
}

#pragma mark - Settings menu

@interface SCABSettingsViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UISwitch *adBlockSwitch;
@property (nonatomic, strong) UISwitch *fullCatalogueSwitch;
@property (nonatomic, strong) UISwitch *liquidGlassSwitch;
@property (nonatomic, strong) UISwitch *lyricsSwitch;
@end

@implementation SCABSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Ven's Tweak";
    self.view.backgroundColor = [UIColor clearColor];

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

    self.liquidGlassSwitch = [[UISwitch alloc] init];
    self.liquidGlassSwitch.on = SCABIsLiquidGlassEnabled();
    [self.liquidGlassSwitch addTarget:self
                               action:@selector(liquidGlassChanged:)
                     forControlEvents:UIControlEventValueChanged];

    self.lyricsSwitch = [[UISwitch alloc] init];
    self.lyricsSwitch.on = SCABIsLyricsEnabled();
    [self.lyricsSwitch addTarget:self
                          action:@selector(lyricsChanged:)
                forControlEvents:UIControlEventValueChanged];

    [self applyMenuGlass];
}

- (void)applyMenuGlass {
    BOOL glass = SCABIsLiquidGlassEnabled();
    self.view.backgroundColor = glass ? [UIColor clearColor] : [UIColor systemGroupedBackgroundColor];
    self.tableView.backgroundColor = glass ? [UIColor clearColor] : [UIColor systemGroupedBackgroundColor];
    SCABSetGlass(self.view, glass, 0.0);
    [self.tableView reloadData];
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

- (void)liquidGlassChanged:(UISwitch *)sender {
    SCABSetLiquidGlassEnabled(sender.isOn);
    [self applyMenuGlass];
    SCABRefreshLiquidGlass();
}

- (void)lyricsChanged:(UISwitch *)sender {
    SCABSetLyricsEnabled(sender.isOn);
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 4;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @"Features";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"Ad blocker removes audio ads, banners and ad network requests. Full catalogue plays preview-only, Go+ and region-blocked tracks in full. Liquid Glass gives the app a liquid glass look. Lyrics adds a row of three glass buttons on the player (Lyrics, Output, Queue). The lyrics view shows synced words, highlights the current line and seeks when you tap a line.";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const cellID = @"SCABFeatureCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellID];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    if (SCABIsLiquidGlassEnabled()) {
        cell.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    } else {
        cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    }
    if (indexPath.row == 0) {
        cell.textLabel.text = @"Ad blocker";
        cell.accessoryView = self.adBlockSwitch;
    } else if (indexPath.row == 1) {
        cell.textLabel.text = @"Full catalogue";
        cell.accessoryView = self.fullCatalogueSwitch;
    } else if (indexPath.row == 2) {
        cell.textLabel.text = @"Liquid Glass UI";
        cell.accessoryView = self.liquidGlassSwitch;
    } else {
        cell.textLabel.text = @"Lyrics";
        cell.accessoryView = self.lyricsSwitch;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == 0) {
        self.adBlockSwitch.on = !self.adBlockSwitch.isOn;
        SCABSetAdBlockEnabled(self.adBlockSwitch.isOn);
    } else if (indexPath.row == 1) {
        self.fullCatalogueSwitch.on = !self.fullCatalogueSwitch.isOn;
        SCABSetFullCatalogueEnabled(self.fullCatalogueSwitch.isOn);
    } else if (indexPath.row == 2) {
        self.liquidGlassSwitch.on = !self.liquidGlassSwitch.isOn;
        [self liquidGlassChanged:self.liquidGlassSwitch];
    } else {
        self.lyricsSwitch.on = !self.lyricsSwitch.isOn;
        SCABSetLyricsEnabled(self.lyricsSwitch.isOn);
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

#pragma mark - Player control and player glass

static NSTimeInterval SCABNowPlayingDuration(void);

static __weak id SCABCapturedPlayer;
static double (*SCABOrigPlayheadPosition)(id, SEL);

static double SCABPlayheadPosition(id self, SEL _cmd) {
    SCABCapturedPlayer = self;
    return SCABOrigPlayheadPosition ? SCABOrigPlayheadPosition(self, _cmd) : 0.0;
}

// Catch the playback Player object while the app reads its playhead, so that a
// lyric line can seek it later. Safe to call often; it installs once.
static void SCABInstallPlayerCaptureHooks(void) {
    static BOOL installed = NO;
    if (installed) return;
    const char *classNames[] = {"Player", "_TtC8Playback6Player", "_TtC10SoundCloud6Player"};
    for (size_t i = 0; i < sizeof(classNames) / sizeof(classNames[0]); i++) {
        Class cls = objc_getClass(classNames[i]);
        if (!cls) continue;
        SEL sel = sel_registerName("playheadPosition");
        Method method = SCABOwnInstanceMethod(cls, sel);
        if (!method) continue;
        SCABOrigPlayheadPosition = (double (*)(id, SEL))method_getImplementation(method);
        IMP replacement = imp_implementationWithBlock(^double(id _self) {
            SCABCapturedPlayer = _self;
            return SCABOrigPlayheadPosition ? SCABOrigPlayheadPosition(_self, sel) : 0.0;
        });
        method_setImplementation(method, replacement);
        installed = YES;
        break;
    }
}

static UIViewController *SCABVisiblePlayerViewController(void) {
    UIWindow *window = SCABKeyWindow();
    if (!window) return nil;

    UIViewController *top = SCABTopmostViewController(window.rootViewController);
    for (UIViewController *cursor = top; cursor; cursor = cursor.presentingViewController) {
        NSString *name = NSStringFromClass([cursor class]);
        if ([name containsString:@"Player"] && ![name containsString:@"AdPlayer"] &&
            ![name containsString:@"PlayerTransition"]) {
            return cursor;
        }
    }
    for (UIViewController *child in top.childViewControllers) {
        NSString *name = NSStringFromClass([child class]);
        if ([name containsString:@"Player"] && ![name containsString:@"AdPlayer"] &&
            ![name containsString:@"PlayerTransition"]) {
            return child;
        }
    }
    return nil;
}

static BOOL SCABInvokeNumberSelector(id target, NSString *selectorName, double value) {
    if (!target) return NO;
    SEL selector = NSSelectorFromString(selectorName);
    if (![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments < 3) return NO;

    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = target;
    invocation.selector = selector;
    const char *type = [signature getArgumentTypeAtIndex:2];
    if (!type) return NO;
    if (type[0] == 'd') {
        double argument = value;
        [invocation setArgument:&argument atIndex:2];
    } else if (type[0] == 'f') {
        float argument = (float)value;
        [invocation setArgument:&argument atIndex:2];
    } else if (type[0] == 'q') {
        long long argument = (long long)value;
        [invocation setArgument:&argument atIndex:2];
    } else if (type[0] == 'i') {
        int argument = (int)value;
        [invocation setArgument:&argument atIndex:2];
    } else if (type[0] == '@') {
        NSNumber *argument = [NSNumber numberWithDouble:value];
        [invocation setArgument:&argument atIndex:2];
    } else {
        return NO;
    }
    [invocation retainArguments];
    [invocation invoke];
    return YES;
}

static double SCABDoubleProperty(id target, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:selector]) return NAN;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 || signature.methodReturnLength != sizeof(double)) return NAN;
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = target;
    invocation.selector = selector;
    [invocation invoke];
    double value = 0.0;
    [invocation getReturnValue:&value];
    return value;
}

static BOOL SCABBoolProperty(id target, NSString *selectorName, BOOL fallback) {
    SEL selector = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:selector]) return fallback;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 || signature.methodReturnLength == 0) return fallback;
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = target;
    invocation.selector = selector;
    [invocation invoke];
    unsigned char value = 0;
    [invocation getReturnValue:&value];
    return value != 0;
}

// SoundCloud keeps its PlayerItemService on the player view controller
// (PlayQueueItemViewController, the parent of TrackPlayerViewController). It has
// the real seek method (seekToProgress:) and the real playhead position.
static id SCABPlayerItemServiceInController(UIViewController *controller) {
    if (!controller) return nil;
    @try {
        id service = [controller valueForKey:@"playerItemService"];
        if (service && [service respondsToSelector:NSSelectorFromString(@"seekToProgress:")]) return service;
    } @catch (__unused NSException *exception) {
    }
    return nil;
}

// Adds view controllers that are held in ivars (for example the page view
// controller that holds TrackPlayerViewController).
static void SCABAddControllerIvars(UIViewController *controller, NSMutableArray *queue) {
    if (!controller) return;
    for (Class cls = [controller class]; cls; cls = class_getSuperclass(cls)) {
        if (cls == [UIViewController class] || cls == [UIResponder class] || cls == [NSObject class]) break;
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        if (!ivars) continue;
        for (unsigned int i = 0; i < count; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0] != '@') continue;
            id value = nil;
            @try {
                value = object_getIvar(controller, ivars[i]);
            } @catch (__unused NSException *exception) {
                value = nil;
            }
            if ([value isKindOfClass:[UIViewController class]] && value != controller) [queue addObject:value];
        }
        free(ivars);
    }
}

static id SCABFindPlayerItemService(void) {
    if (![NSThread isMainThread]) return nil;
    UIWindow *window = SCABKeyWindow();
    UIViewController *root = window ? window.rootViewController : nil;
    if (!root) return nil;

    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSMutableSet *seen = [NSMutableSet set];
    NSInteger visited = 0;
    while (queue.count > 0 && visited < 500) {
        UIViewController *controller = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if ([seen containsObject:controller]) continue;
        [seen addObject:controller];

        id service = SCABPlayerItemServiceInController(controller);
        if (service) return service;

        if (controller.presentedViewController) [queue addObject:controller.presentedViewController];
        for (UIViewController *child in controller.childViewControllers) [queue addObject:child];
        SCABAddControllerIvars(controller, queue);
    }
    return nil;
}

static void SCABSeekToTime(NSTimeInterval time) {
    if (time < 0.0) time = 0.0;

    // Best path: the player's own PlayerItemService. seekToProgress: takes 0..1.
    // Use the full length first: for a Go+ track playableDuration can still hold the short preview
    // length, and a lyric line or a forward skip past it would land on the end and move to the next track.
    id service = SCABFindPlayerItemService();
    if (service) {
        double duration = SCABDoubleProperty(service, @"fullDuration");
        if (!(duration > 0.5)) duration = SCABDoubleProperty(service, @"playableDuration");
        if (!(duration > 0.5)) duration = SCABNowPlayingDuration();
        if (duration > 0.5) {
            double progress = MIN(1.0, MAX(0.0, time / duration));
            if (SCABInvokeNumberSelector(service, @"seekToProgress:", progress)) return;
        }
    }

    NSTimeInterval duration = SCABNowPlayingDuration();

    id playerController = SCABVisiblePlayerViewController();
    if (playerController) {
        if (duration > 0.5) {
            double progress = MIN(1.0, MAX(0.0, time / duration));
            if (SCABInvokeNumberSelector(playerController, @"seekToProgress:", progress)) return;
        }
        if (SCABInvokeNumberSelector(playerController, @"seekToTime:", time)) return;
    }

    id player = SCABCapturedPlayer;
    if (player) {
        if (duration > 0.5) {
            double progress = MIN(1.0, MAX(0.0, time / duration));
            if (SCABInvokeNumberSelector(player, @"seekToProgress:", progress)) return;
        }
        if (SCABInvokeNumberSelector(player, @"seekToTime:", time)) return;
    }
}

static void SCABCollectGradientViews(UIView *root, NSMutableArray<UIView *> *out) {
    for (UIView *view in root.subviews) {
        NSString *name = NSStringFromClass([view class]);
        if ([name containsString:@"Gradient"]) [out addObject:view];
        SCABCollectGradientViews(view, out);
    }
}

// True when the song title is shown in the top part of the screen (the full player).
static BOOL SCABViewShowsTitleNearTop(UIView *view, UIWindow *window, NSString *title) {
    if (!view || view.hidden || view.alpha < 0.01) return NO;

    NSString *text = nil;
    if ([view isKindOfClass:[UILabel class]]) text = ((UILabel *)view).text;
    else if ([view isKindOfClass:[UITextView class]]) text = ((UITextView *)view).text;
    else if ([view isKindOfClass:[UIButton class]]) text = ((UIButton *)view).currentTitle;
    if (text.length == 0) text = view.accessibilityLabel;

    if (text.length > 0 && [text rangeOfString:title options:NSCaseInsensitiveSearch].location != NSNotFound) {
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (frame.size.width > 1.0 && frame.size.height > 1.0 &&
            CGRectGetMidY(frame) < window.bounds.size.height * 0.45) {
            return YES;
        }
    }

    @try {
        if ([view respondsToSelector:@selector(accessibilityElements)]) {
            id elements = [view accessibilityElements];
            if ([elements isKindOfClass:[NSArray class]]) {
                for (id element in (NSArray *)elements) {
                    if (![element respondsToSelector:@selector(accessibilityLabel)]) continue;
                    id label = [element accessibilityLabel];
                    if ([label isKindOfClass:[NSString class]] &&
                        [(NSString *)label rangeOfString:title options:NSCaseInsensitiveSearch].location != NSNotFound) {
                        return YES;
                    }
                }
            }
        }
    } @catch (__unused NSException *exception) {
    }

    for (UIView *subview in view.subviews) {
        if (SCABViewShowsTitleNearTop(subview, window, title)) return YES;
    }
    return NO;
}

#pragma mark - Lyrics

static NSString *SCABNowPlayingTitle(void) {
    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    id value = info[MPMediaItemPropertyTitle];
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
}

static NSString *SCABNowPlayingArtist(void) {
    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    id value = info[MPMediaItemPropertyArtist];
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
}

static NSTimeInterval SCABNowPlayingDuration(void) {
    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    id value = info[MPMediaItemPropertyPlaybackDuration];
    return [value isKindOfClass:[NSNumber class]] ? [value doubleValue] : 0.0;
}

static NSTimeInterval SCABNowPlayingElapsed(void) {
    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    id value = info[MPNowPlayingInfoPropertyElapsedPlaybackTime];
    return [value isKindOfClass:[NSNumber class]] ? [value doubleValue] : 0.0;
}

static UIImage *SCABNowPlayingArtworkImage(CGSize size) {
    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    id artwork = info[MPMediaItemPropertyArtwork];
    if (!artwork || ![artwork respondsToSelector:@selector(imageWithSize:)]) return nil;
    @try {
        IMP imp = [artwork methodForSelector:@selector(imageWithSize:)];
        UIImage *(*makeImage)(id, SEL, CGSize) = (void *)imp;
        UIImage *image = makeImage(artwork, @selector(imageWithSize:), size);
        return [image isKindOfClass:[UIImage class]] ? image : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

// Pluggable lyrics source: drop <song title>_<artist>.lrc files in the app's
// Documents/SCABLyrics folder to override the online lookup. Swap the lookup in
// loadLyrics to use another API or a licensed provider.
static NSString *SCABLocalLyricsForTrack(NSString *title, NSString *artist) {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [docs stringByAppendingPathComponent:@"SCABLyrics"];
    NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    NSString *needle = [[NSString stringWithFormat:@"%@ %@", title ?: @"", artist ?: @""] lowercaseString];
    NSString *titleLower = (title ?: @"").lowercaseString;
    for (NSString *file in files) {
        if (![file.pathExtension.lowercaseString isEqualToString:@"lrc"]) continue;
        NSString *base = [[file.stringByDeletingPathExtension stringByReplacingOccurrencesOfString:@"_" withString:@" "] lowercaseString];
        if ([base isEqualToString:needle] || [needle containsString:base] ||
            (titleLower.length > 0 && [base containsString:titleLower])) {
            return [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:file]
                                            encoding:NSUTF8StringEncoding error:nil];
        }
    }
    return nil;
}

// [mm:ss], [mm:ss.xx] or [mm:ss:xx]. Returns NO for LRC tags like [ar:...].
static BOOL SCABParseTimestampTag(NSString *tag, double *outTime) {
    if (!outTime) return NO;
    NSArray<NSString *> *parts = [tag componentsSeparatedByString:@":"];
    if (parts.count < 2 || parts.count > 3) return NO;
    NSString *minutes = parts[0];
    if (minutes.length == 0) return NO;
    for (NSUInteger i = 0; i < minutes.length; i++) {
        unichar c = [minutes characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    NSString *seconds = parts[1];
    if (seconds.length == 0) return NO;
    BOOL hasDigit = NO;
    NSInteger dots = 0;
    for (NSUInteger i = 0; i < seconds.length; i++) {
        unichar c = [seconds characterAtIndex:i];
        if (c >= '0' && c <= '9') {
            hasDigit = YES;
            continue;
        }
        if (c == '.') {
            dots++;
            continue;
        }
        return NO;
    }
    if (!hasDigit || dots > 1) return NO;
    double value = minutes.doubleValue * 60.0 + seconds.doubleValue;
    if (parts.count == 3) {
        NSString *fraction = parts[2];
        if (fraction.length == 0) return NO;
        for (NSUInteger i = 0; i < fraction.length; i++) {
            unichar c = [fraction characterAtIndex:i];
            if (c < '0' || c > '9') return NO;
        }
        value += fraction.doubleValue / pow(10.0, (double)fraction.length);
    }
    if (value < 0.0) return NO;
    *outTime = value;
    return YES;
}

// Lowercase letters and digits only, single spaces between words.
static NSString *SCABLettersAndDigits(NSString *text) {
    NSString *lower = text.lowercaseString ?: @"";
    NSMutableString *out = [NSMutableString string];
    BOOL pendingSpace = NO;
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ([[NSCharacterSet alphanumericCharacterSet] characterIsMember:c]) {
            if (pendingSpace && out.length > 0) [out appendString:@" "];
            pendingSpace = NO;
            [out appendFormat:@"%C", c];
        } else if ([[NSCharacterSet whitespaceCharacterSet] characterIsMember:c]) {
            pendingSpace = YES;
        }
    }
    return out;
}

// Song title without (brackets) and without a "feat ..." part.
static NSString *SCABTitleCore(NSString *text) {
    if (text.length == 0) return @"";
    NSMutableString *stripped = [NSMutableString string];
    NSInteger depth = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '(' || c == '[' || c == '{') {
            depth++;
            continue;
        }
        if (c == ')' || c == ']' || c == '}') {
            if (depth > 0) depth--;
            continue;
        }
        if (depth == 0) [stripped appendFormat:@"%C", c];
    }
    NSString *result = stripped;
    NSRange feat = [result.lowercaseString rangeOfString:@" feat"];
    if (feat.location != NSNotFound) result = [result substringToIndex:feat.location];
    return SCABLettersAndDigits(result);
}

// First artist only.
static NSString *SCABArtistCore(NSString *text) {
    NSString *lower = text.lowercaseString ?: @"";
    NSRange feat = [lower rangeOfString:@" feat"];
    if (feat.location != NSNotFound) lower = [lower substringToIndex:feat.location];
    NSRange ft = [lower rangeOfString:@" ft."];
    if (ft.location != NSNotFound) lower = [lower substringToIndex:ft.location];
    NSRange comma = [lower rangeOfString:@","];
    if (comma.location != NSNotFound) lower = [lower substringToIndex:comma.location];
    return SCABLettersAndDigits(lower);
}

@interface SCABLyricsViewController : UIViewController <UITextViewDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSString *trackTitle;
@property (nonatomic, copy) NSString *artistName;
@property (nonatomic, assign) NSTimeInterval trackDuration;
@property (nonatomic, strong) UIImageView *artworkView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *artistLabel;
@property (nonatomic, strong) UITextView *lyricsView;
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UILabel *headerLabel;
@property (nonatomic, strong) CAGradientLayer *fadeLayer;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong, nullable) NSTimer *resumeTimer;
@property (nonatomic, strong) NSURLSessionDataTask *task;
@property (nonatomic, strong) NSArray<NSNumber *> *lineTimes;
@property (nonatomic, strong) NSArray<NSValue *> *lineRanges;
@property (nonatomic, strong) NSArray<NSString *> *lineTexts;
@property (nonatomic, assign) NSInteger currentLine;
@property (nonatomic, assign) BOOL synced;
@property (nonatomic, assign) NSInteger requestAttempt;
@property (nonatomic, assign) NSTimeInterval baseElapsed;
@property (nonatomic, assign) NSTimeInterval baseTimestamp;
@property (nonatomic, assign) NSTimeInterval lastInfoElapsed;
@property (nonatomic, assign) double playbackRate;
@property (nonatomic, assign) BOOL hasAnchor;
@property (nonatomic, assign) BOOL userScrolling;
@property (nonatomic, assign) NSInteger frameCount;
@property (nonatomic, weak) id playerItemService;
@property (nonatomic, assign) NSTimeInterval seekTargetTime;
@property (nonatomic, assign) NSTimeInterval seekHoldUntil;
- (instancetype)initWithTitle:(NSString *)title artist:(NSString *)artist duration:(NSTimeInterval)duration;
@end

@implementation SCABLyricsViewController

- (instancetype)initWithTitle:(NSString *)title artist:(NSString *)artist duration:(NSTimeInterval)duration {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _trackTitle = [title copy] ?: @"";
        _artistName = [artist copy] ?: @"";
        _trackDuration = duration;
        _currentLine = -1;
    }
    return self;
}

- (void)dealloc {
    [_displayLink invalidate];
    [_resumeTimer invalidate];
    [_task cancel];
}

// The lyrics card palette: dark surround, teal card, dimmed lines above the current line, white current
// line and light blue lines below it (the SoundCloud lyrics look).
static UIColor *SCABLyricsBackground(void) {
    return [UIColor colorWithRed:18.0 / 255.0 green:18.0 / 255.0 blue:18.0 / 255.0 alpha:1.0];
}
static UIColor *SCABLyricsCard(void) {
    return [UIColor colorWithRed:20.0 / 255.0 green:58.0 / 255.0 blue:64.0 / 255.0 alpha:1.0];
}
static UIColor *SCABLyricsDim(void) {
    return [UIColor colorWithRed:96.0 / 255.0 green:135.0 / 255.0 blue:142.0 / 255.0 alpha:1.0];
}
static UIColor *SCABLyricsNext(void) {
    return [UIColor colorWithRed:172.0 / 255.0 green:212.0 / 255.0 blue:221.0 / 255.0 alpha:1.0];
}
static UIFont *SCABLyricsFont(void) {
    return [UIFont systemFontOfSize:28.0 weight:UIFontWeightBold];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.view.backgroundColor = SCABLyricsBackground();

    self.cardView = [[UIView alloc] init];
    self.cardView.translatesAutoresizingMaskIntoConstraints = NO;
    self.cardView.backgroundColor = SCABLyricsCard();
    self.cardView.layer.cornerRadius = 18.0;
    self.cardView.layer.cornerCurve = kCACornerCurveContinuous;
    self.cardView.clipsToBounds = YES;
    [self.view addSubview:self.cardView];

    self.headerLabel = [[UILabel alloc] init];
    self.headerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.headerLabel.text = @"Lyrics";
    self.headerLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
    self.headerLabel.textColor = [UIColor whiteColor];
    [self.cardView addSubview:self.headerLabel];

    self.lyricsView = [[UITextView alloc] init];
    self.lyricsView.translatesAutoresizingMaskIntoConstraints = NO;
    self.lyricsView.backgroundColor = [UIColor clearColor];
    self.lyricsView.editable = NO;
    self.lyricsView.selectable = NO;
    self.lyricsView.alwaysBounceVertical = YES;
    self.lyricsView.delegate = self;
    self.lyricsView.textContainerInset = UIEdgeInsetsMake(10.0, 0.0, 140.0, 0.0);
    self.lyricsView.textContainer.lineFragmentPadding = 0.0;
    [self.cardView addSubview:self.lyricsView];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(lyricsTapped:)];
    tap.cancelsTouchesInView = NO;
    tap.delegate = self;
    [self.lyricsView addGestureRecognizer:tap];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
    self.spinner.color = SCABLyricsNext();
    self.spinner.hidesWhenStopped = YES;
    [self.cardView addSubview:self.spinner];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.cardView.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],
        [self.cardView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8.0],
        [self.cardView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8.0],
        [self.cardView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8.0],

        [self.headerLabel.topAnchor constraintEqualToAnchor:self.cardView.topAnchor constant:18.0],
        [self.headerLabel.leadingAnchor constraintEqualToAnchor:self.cardView.leadingAnchor constant:18.0],
        [self.headerLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.cardView.trailingAnchor constant:-18.0],

        [self.lyricsView.topAnchor constraintEqualToAnchor:self.headerLabel.bottomAnchor constant:8.0],
        [self.lyricsView.leadingAnchor constraintEqualToAnchor:self.cardView.leadingAnchor constant:16.0],
        [self.lyricsView.trailingAnchor constraintEqualToAnchor:self.cardView.trailingAnchor constant:-12.0],
        [self.lyricsView.bottomAnchor constraintEqualToAnchor:self.cardView.bottomAnchor constant:-8.0],

        [self.spinner.centerXAnchor constraintEqualToAnchor:self.lyricsView.centerXAnchor],
        [self.spinner.centerYAnchor constraintEqualToAnchor:self.lyricsView.centerYAnchor],
    ]];

    [self loadLyrics];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (!self.fadeLayer) {
        self.fadeLayer = [CAGradientLayer layer];
        self.fadeLayer.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:1.0].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:1.0].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
        ];
        self.fadeLayer.locations = @[@0.0, @0.72, @1.0];
        self.fadeLayer.startPoint = CGPointMake(0.5, 0.0);
        self.fadeLayer.endPoint = CGPointMake(0.5, 1.0);
        self.lyricsView.layer.mask = self.fadeLayer;
    }
    self.fadeLayer.frame = self.lyricsView.bounds;
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.displayLink invalidate];
    self.displayLink = nil;
    [self.resumeTimer invalidate];
    self.resumeTimer = nil;
    [self.task cancel];
    self.task = nil;
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)showMessage:(NSString *)message {
    [self.spinner stopAnimating];
    [self.displayLink invalidate];
    self.displayLink = nil;
    self.synced = NO;
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.alignment = NSTextAlignmentCenter;
    self.lyricsView.attributedText = [[NSAttributedString alloc] initWithString:message attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: SCABLyricsNext(),
        NSParagraphStyleAttributeName: style,
    }];
    self.lyricsView.textContainerInset = UIEdgeInsetsMake(self.lyricsView.bounds.size.height * 0.32, 0.0, 24.0, 0.0);
}

- (double)scoreForRecord:(NSDictionary *)record {
    NSString *synced = [record[@"syncedLyrics"] isKindOfClass:[NSString class]] ? record[@"syncedLyrics"] : nil;
    NSString *plain = [record[@"plainLyrics"] isKindOfClass:[NSString class]] ? record[@"plainLyrics"] : nil;
    if (synced.length == 0 && plain.length == 0) return -1.0;

    double score = synced.length > 0 ? 10.0 : 0.0;

    // Duration close to the playing track is a strong sign of the right version.
    id value = record[@"duration"];
    if (self.trackDuration > 0.5 && [value isKindOfClass:[NSNumber class]]) {
        double diff = fabs([value doubleValue] - self.trackDuration);
        if (diff <= 1.0) score += 5.0;
        else if (diff <= 3.0) score += 4.0;
        else if (diff <= 6.0) score += 2.0;
        else if (diff > 15.0) score -= 4.0;
    }

    // The title must match. A wrong title (a remix, a cover, a different song)
    // is rejected so it cannot win on duration alone.
    NSString *wantedTitle = SCABTitleCore(self.trackTitle);
    id nameValue = record[@"trackName"];
    if (wantedTitle.length > 0 && [nameValue isKindOfClass:[NSString class]]) {
        NSString *foundTitle = SCABTitleCore((NSString *)nameValue);
        if (foundTitle.length > 0) {
            if ([foundTitle isEqualToString:wantedTitle]) score += 4.0;
            else if ([foundTitle containsString:wantedTitle] || [wantedTitle containsString:foundTitle]) score += 2.0;
            else score -= 20.0;
        }
    }

    NSString *wantedArtist = SCABArtistCore(self.artistName);
    id artistValue = record[@"artistName"];
    if (wantedArtist.length > 0 && [artistValue isKindOfClass:[NSString class]]) {
        NSString *foundArtist = SCABArtistCore((NSString *)artistValue);
        if (foundArtist.length > 0) {
            if ([foundArtist isEqualToString:wantedArtist]) score += 3.0;
            else if ([foundArtist containsString:wantedArtist] || [wantedArtist containsString:foundArtist]) score += 1.5;
            else score -= 1.0;
        }
    }
    return score;
}

- (NSDictionary *)bestRecordInArray:(NSArray *)array {
    NSDictionary *best = nil;
    double bestScore = 3.0;
    for (id item in array) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *record = (NSDictionary *)item;
        if ([record[@"instrumental"] boolValue]) continue;
        double score = [self scoreForRecord:record];
        if (score > bestScore) {
            bestScore = score;
            best = record;
        }
    }
    return best;
}

- (void)loadLyrics {
    [self.task cancel];
    self.requestAttempt += 1;
    NSInteger attempt = self.requestAttempt;

    if (attempt == 1) {
        self.synced = NO;
        [self.displayLink invalidate];
        self.displayLink = nil;
        self.lineTimes = nil;
        self.lineRanges = nil;
        self.lineTexts = nil;
        self.currentLine = -1;
        self.hasAnchor = NO;
        self.playerItemService = nil;
        self.seekHoldUntil = 0.0;
        self.lyricsView.textContainerInset = UIEdgeInsetsMake(10.0, 0.0, 140.0, 0.0);
        [self.spinner startAnimating];
        self.lyricsView.textColor = SCABLyricsNext();
        self.lyricsView.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightRegular];
        self.lyricsView.text = @"Searching lyrics...";
        // Local .lrc override first (Documents/SCABLyrics), then the online lookup.
        NSString *local = SCABLocalLyricsForTrack(self.trackTitle, self.artistName);
        if (local.length > 0) {
            [self showRecord:@{@"syncedLyrics": local, @"plainLyrics": local}];
            return;
        }
    }

    NSURLComponents *components = [NSURLComponents componentsWithString:@"https://lrclib.net/api/search"];
    if (attempt == 1) {
        components.queryItems = @[
            [NSURLQueryItem queryItemWithName:@"track_name" value:self.trackTitle ?: @""],
            [NSURLQueryItem queryItemWithName:@"artist_name" value:self.artistName ?: @""],
        ];
    } else {
        NSString *query = [NSString stringWithFormat:@"%@ %@", self.trackTitle ?: @"", self.artistName ?: @""];
        components.queryItems = @[[NSURLQueryItem queryItemWithName:@"q" value:query]];
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    [request setValue:@"SCAdBlock (SoundCloud tweak)" forHTTPHeaderField:@"User-Agent"];
    request.timeoutInterval = 15.0;

    __weak SCABLyricsViewController *weakSelf = self;
    self.task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSDictionary *best = nil;
            SCABLyricsViewController *strongSelf = weakSelf;
            if (strongSelf && [json isKindOfClass:[NSArray class]]) {
                best = [strongSelf bestRecordInArray:json];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                SCABLyricsViewController *lyrics = weakSelf;
                if (!lyrics || attempt != lyrics.requestAttempt) return;
                if (best) {
                    [lyrics showRecord:best];
                } else if (attempt == 1) {
                    [lyrics loadLyrics];
                } else {
                    [lyrics showMessage:@"Lyrics not available"];
                }
            });
        }];
    [self.task resume];
}

- (void)showRecord:(NSDictionary *)record {
    NSString *synced = [record[@"syncedLyrics"] isKindOfClass:[NSString class]] ? record[@"syncedLyrics"] : nil;
    NSString *plain = [record[@"plainLyrics"] isKindOfClass:[NSString class]] ? record[@"plainLyrics"] : nil;

    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    BOOL hasTimes = NO;

    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    double offsetSeconds = 0.0;
    if (synced.length > 0) {
        for (NSString *rawLine in [synced componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            NSString *rest = rawLine;
            NSMutableArray<NSNumber *> *lineTimes = [NSMutableArray array];
            while (rest.length > 0 && [rest hasPrefix:@"["]) {
                NSRange close = [rest rangeOfString:@"]"];
                if (close.location == NSNotFound) break;
                NSString *tag = [[rest substringWithRange:NSMakeRange(1, close.location - 1)]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                NSString *lowerTag = tag.lowercaseString;
                if ([lowerTag hasPrefix:@"offset:"]) {
                    // LRC offset tag, in milliseconds. Positive moves the lyrics later.
                    double value = [[lowerTag substringFromIndex:7] doubleValue];
                    if (!isnan(value)) offsetSeconds = value / 1000.0;
                } else {
                    double stamp = 0.0;
                    if (SCABParseTimestampTag(tag, &stamp)) [lineTimes addObject:@(stamp)];
                }
                rest = [rest substringFromIndex:NSMaxRange(close)];
            }
            rest = [rest stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (lineTimes.count == 0) continue;
            NSString *text = rest.length > 0 ? rest : @"♪";
            for (NSNumber *time in lineTimes) {
                [entries addObject:@{@"time": time, @"text": text}];
            }
        }
        [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"time"] compare:b[@"time"]];
        }];
        // Instrumental gaps of 5 seconds or more: the line stays for a while,
        // then an animated "..." line fills the gap.
        NSMutableArray<NSDictionary *> *withGaps = [NSMutableArray array];
        for (NSUInteger i = 0; i < entries.count; i++) {
            NSDictionary *entry = entries[i];
            NSString *entryText = entry[@"text"];
            double entryTime = [entry[@"time"] doubleValue] + offsetSeconds;
            if (entryTime < 0.0) entryTime = 0.0;
            [withGaps addObject:@{@"time": @(entryTime), @"text": entryText}];
            if (i + 1 < entries.count && ![entryText isEqualToString:@"♪"]) {
                double t1 = entryTime;
                double t2 = [entries[i + 1][@"time"] doubleValue] + offsetSeconds;
                if (t2 - t1 >= 5.0) {
                    double noteTime = t1 + MIN(2.5, (t2 - t1) * 0.5);
                    [withGaps addObject:@{@"time": @(noteTime), @"text": @"♪"}];
                }
            }
        }
        for (NSDictionary *entry in withGaps) {
            [times addObject:entry[@"time"]];
            [texts addObject:entry[@"text"]];
        }
        hasTimes = times.count > 0;
    }

    if (texts.count == 0 && plain.length > 0) {
        for (NSString *row in [plain componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            NSString *trimmed = [row stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length > 0) [texts addObject:trimmed];
        }
    }

    if (texts.count == 0) {
        [self showMessage:@"Lyrics not available"];
        return;
    }

    [self.spinner stopAnimating];
    self.lyricsView.textContainerInset = UIEdgeInsetsMake(10.0, 0.0, 140.0, 0.0);

    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 5.0;
    style.paragraphSpacing = 16.0;
    UIFont *font = SCABLyricsFont();
    NSDictionary *baseAttributes = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: SCABLyricsNext(),
        NSParagraphStyleAttributeName: style,
    };

    NSMutableString *fullText = [NSMutableString string];
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    for (NSUInteger i = 0; i < texts.count; i++) {
        if (i > 0) [fullText appendString:@"\n"];
        NSRange range = NSMakeRange(fullText.length, texts[i].length);
        [fullText appendString:texts[i]];
        [ranges addObject:[NSValue valueWithRange:range]];
    }

    self.lineTexts = texts;
    self.lineTimes = hasTimes ? times : nil;
    self.lineRanges = ranges;
    self.currentLine = -1;
    self.synced = hasTimes;
    self.hasAnchor = NO;
    self.userScrolling = NO;
    self.seekHoldUntil = 0.0;
    [self.resumeTimer invalidate];
    self.resumeTimer = nil;

    // Fade the new lyrics in.
    [UIView transitionWithView:self.lyricsView duration:0.25
                       options:UIViewAnimationOptionTransitionCrossDissolve
                    animations:^{
        self.lyricsView.attributedText = [[NSAttributedString alloc] initWithString:fullText attributes:baseAttributes];
    } completion:nil];

    // Plain lyrics have no times: show them without a highlight.
    if (hasTimes) {
        [self startDisplayLink];
        self.frameCount = 0;
        [self syncTick];
    }
}

- (void)startDisplayLink {
    [self.displayLink invalidate];
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(syncTick)];
    [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

#pragma mark Lyrics scrolling

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    self.userScrolling = YES;
    [self.resumeTimer invalidate];
    self.resumeTimer = nil;
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!decelerate) [self scheduleAutoScrollResume];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self scheduleAutoScrollResume];
}

- (void)scheduleAutoScrollResume {
    [self.resumeTimer invalidate];
    __weak SCABLyricsViewController *weakSelf = self;
    self.resumeTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:NO block:^(NSTimer *timer) {
        SCABLyricsViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.userScrolling = NO;
        [strongSelf highlightLine:strongSelf.currentLine scroll:YES force:YES];
    }];
}

- (NSInteger)lineIndexAtPoint:(CGPoint)point {
    NSTextStorage *storage = self.lyricsView.textStorage;
    if (!storage || storage.length == 0) return -1;

    // Find the lyric line whose drawn box contains the tap.
    NSLayoutManager *layoutManager = self.lyricsView.layoutManager;
    NSTextContainer *textContainer = self.lyricsView.textContainer;
    if (layoutManager && textContainer) {
        CGPoint local = point;
        local.x -= self.lyricsView.textContainerInset.left + textContainer.lineFragmentPadding;
        local.y -= self.lyricsView.textContainerInset.top;
        for (NSUInteger i = 0; i < self.lineRanges.count; i++) {
            NSRange range = [self.lineRanges[i] rangeValue];
            if (range.location + range.length > storage.length) continue;
            NSRange glyphRange = [layoutManager glyphRangeForCharacterRange:range actualCharacterRange:NULL];
            if (glyphRange.length == 0) continue;
            CGRect rect = [layoutManager boundingRectForGlyphRange:glyphRange inTextContainer:textContainer];
            if (local.y >= CGRectGetMinY(rect) - 10.0 && local.y <= CGRectGetMaxY(rect) + 10.0) {
                return (NSInteger)i;
            }
        }
    }

    // TextKit 2 fallback: map the point to the nearest character.
    UITextPosition *position = [self.lyricsView closestPositionToPoint:point];
    if (position) {
        NSInteger offset = [self.lyricsView offsetFromPosition:self.lyricsView.beginningOfDocument toPosition:position];
        for (NSUInteger i = 0; i < self.lineRanges.count; i++) {
            NSRange range = [self.lineRanges[i] rangeValue];
            if (offset >= (NSInteger)range.location && offset <= (NSInteger)(range.location + range.length)) {
                return (NSInteger)i;
            }
        }
    }
    return -1;
}

- (void)lyricsTapped:(UITapGestureRecognizer *)tap {
    if (!self.synced || self.lineTimes.count == 0 || self.lineRanges.count == 0) return;
    if (tap.state != UIGestureRecognizerStateEnded) return;

    CGPoint point = [tap locationInView:self.lyricsView];
    NSInteger tappedLine = [self lineIndexAtPoint:point];
    if (tappedLine < 0 || tappedLine >= (NSInteger)self.lineTimes.count) return;

    NSTimeInterval time = [self.lineTimes[tappedLine] doubleValue];
    SCABSeekToTime(time);

    // Move the highlight now. Hold it for a moment so the old playhead value
    // from the app does not pull it back before the seek lands.
    self.seekTargetTime = time;
    self.seekHoldUntil = CACurrentMediaTime() + 1.2;
    self.baseElapsed = time;
    self.baseTimestamp = CACurrentMediaTime();
    self.lastInfoElapsed = time;
    self.playbackRate = 1.0;
    self.hasAnchor = YES;
    [self highlightLine:tappedLine scroll:YES force:YES];
}

- (BOOL)isDotsLine:(NSInteger)index {
    // Instrumental gaps are a static music note now, not an animated three-dot line.
    return NO;
}

- (void)highlightLine:(NSInteger)index scroll:(BOOL)scroll {
    [self highlightLine:index scroll:scroll force:NO];
}

// Only the attributes of the changed lines are updated. The text itself is never
// replaced here, so the scroll position and the layout stay stable.
- (void)highlightLine:(NSInteger)index scroll:(BOOL)scroll force:(BOOL)force {
    if (index < 0 || index >= (NSInteger)self.lineRanges.count) return;
    NSInteger previous = self.currentLine;
    BOOL changed = (index != previous);
    self.currentLine = index;
    BOOL isDots = [self isDotsLine:index];
    if (!changed && !isDots && !force) return;

    NSTextStorage *storage = self.lyricsView.textStorage;
    if (!storage) return;

    UIFont *font = SCABLyricsFont();
    // Lines above the current one are dim teal, the current line is white, lines below are light blue.
    [storage beginEditing];
    for (NSUInteger i = 0; i < self.lineRanges.count; i++) {
        NSRange lineRange = [self.lineRanges[i] rangeValue];
        if (lineRange.location + lineRange.length > storage.length) continue;
        UIColor *color = (NSInteger)i < index ? SCABLyricsDim()
                        : (NSInteger)i == index ? [UIColor whiteColor] : SCABLyricsNext();
        [storage addAttributes:@{
            NSForegroundColorAttributeName: color,
            NSFontAttributeName: font,
        } range:lineRange];
    }
    [storage endEditing];

    if (isDots) [self updateDotsForLine:index];

    if (scroll && !self.userScrolling && (changed || force)) {
        [self scrollToRange:[self.lineRanges[index] rangeValue]];
    }
    (void)previous;
    (void)isDots;
}

// The "..." line keeps its three characters; only their brightness moves, in a
// smooth wave, one step per frame.
- (void)updateDotsForLine:(NSInteger)index {
    if (![self isDotsLine:index]) return;
    NSRange range = [self.lineRanges[index] rangeValue];
    NSTextStorage *storage = self.lyricsView.textStorage;
    if (!storage || range.location + 3 > storage.length) return;
    double phase = CACurrentMediaTime() * 2.4;
    [storage beginEditing];
    for (NSUInteger k = 0; k < 3; k++) {
        double wave = 0.5 + 0.5 * cos(phase - (double)k * 0.9);
        CGFloat alpha = 0.25 + 0.75 * wave * wave;
        [storage addAttribute:NSForegroundColorAttributeName
                        value:[UIColor colorWithWhite:1.0 alpha:alpha]
                        range:NSMakeRange(range.location + k, 1)];
    }
    [storage endEditing];
}

- (void)scrollToRange:(NSRange)range {
    NSTextStorage *storage = self.lyricsView.textStorage;
    if (!storage || range.location + range.length > storage.length) return;
    NSLayoutManager *layoutManager = self.lyricsView.layoutManager;
    NSTextContainer *textContainer = self.lyricsView.textContainer;
    if (!layoutManager || !textContainer) return;
    [self.lyricsView layoutIfNeeded];
    NSRange glyphRange = [layoutManager glyphRangeForCharacterRange:range actualCharacterRange:NULL];
    if (glyphRange.length == 0) return;
    CGRect rect = [layoutManager boundingRectForGlyphRange:glyphRange inTextContainer:textContainer];
    rect.origin.y += self.lyricsView.textContainerInset.top;
    CGFloat targetY = rect.origin.y - self.lyricsView.bounds.size.height * 0.35;
    CGFloat minY = -self.lyricsView.adjustedContentInset.top;
    CGFloat maxY = MAX(minY, self.lyricsView.contentSize.height - self.lyricsView.bounds.size.height + self.lyricsView.adjustedContentInset.bottom);
    targetY = MIN(MAX(minY, targetY), maxY);
    if (fabs(self.lyricsView.contentOffset.y - targetY) < 1.0) return;
    [UIView animateWithDuration:0.45 delay:0.0 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                     animations:^{
        [self.lyricsView setContentOffset:CGPointMake(0.0, targetY) animated:NO];
    } completion:nil];
}

- (void)syncTick {
    self.frameCount += 1;

    // Check for a new song about twice a second, and refresh the player service.
    if (self.frameCount % 30 == 0) {
        if (!self.playerItemService) self.playerItemService = SCABFindPlayerItemService();
        NSString *currentTitle = SCABNowPlayingTitle();
        if (currentTitle.length > 0 && ![currentTitle isEqualToString:self.trackTitle]) {
            self.trackTitle = currentTitle;
            self.artistName = SCABNowPlayingArtist() ?: @"";
            self.trackDuration = SCABNowPlayingDuration();
            self.artworkView.image = SCABNowPlayingArtworkImage(CGSizeMake(120.0, 120.0));
            self.titleLabel.text = self.trackTitle;
            self.artistLabel.text = self.artistName;
            [self loadLyrics];
            return;
        }
    }

    if (!self.synced || self.lineTimes.count == 0) return;

    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    id elapsedValue = info[MPNowPlayingInfoPropertyElapsedPlaybackTime];
    NSTimeInterval infoElapsed = [elapsedValue isKindOfClass:[NSNumber class]] ? [elapsedValue doubleValue] : 0.0;
    id rateValue = info[MPNowPlayingInfoPropertyPlaybackRate];
    double rate = [rateValue isKindOfClass:[NSNumber class]] ? [rateValue doubleValue] : 1.0;
    NSTimeInterval now = CACurrentMediaTime();

    // Ask the player itself whether the song is playing. This keeps the lyrics
    // still when the song is paused, even if the now playing info is out of date.
    id service = self.playerItemService;
    if (service && !SCABBoolProperty(service, @"isPlaying", YES)) rate = 0.0;

    if (!self.hasAnchor || fabs(infoElapsed - self.lastInfoElapsed) > 0.05 || fabs(rate - self.playbackRate) > 0.001) {
        self.baseElapsed = infoElapsed;
        self.baseTimestamp = now;
        self.lastInfoElapsed = infoElapsed;
        self.playbackRate = rate;
        self.hasAnchor = YES;
    }
    NSTimeInterval elapsed = self.baseElapsed + (now - self.baseTimestamp) * self.playbackRate;

    // Use the exact playhead from the player when it agrees with the estimate.
    // currentProgress may be 0..1 (a fraction) or seconds; try both.
    if (service) {
        double progress = SCABDoubleProperty(service, @"currentProgress");
        if (!isnan(progress) && progress >= 0.0) {
            double duration = SCABNowPlayingDuration();
            double asSeconds = progress;
            double asFraction = duration > 1.0 ? progress * duration : -1.0;
            if (fabs(asSeconds - elapsed) <= 1.5) {
                elapsed = asSeconds;
            } else if (asFraction >= 0.0 && fabs(asFraction - elapsed) <= 1.5) {
                elapsed = asFraction;
            }
        }
    }

    // Keep the tapped line highlighted for a moment, until the seek shows up
    // in the playhead.
    if (self.seekHoldUntil > 0.0) {
        if (now < self.seekHoldUntil && fabs(elapsed - self.seekTargetTime) > 1.5) return;
        self.seekHoldUntil = 0.0;
    }

    NSInteger index = 0;
    for (NSUInteger i = 0; i < self.lineTimes.count; i++) {
        if ([self.lineTimes[i] doubleValue] <= elapsed + 0.15) {
            index = (NSInteger)i;
        } else {
            break;
        }
    }
    [self highlightLine:index scroll:YES];
    if ([self isDotsLine:self.currentLine]) [self updateDotsForLine:self.currentLine];
}

@end

static void SCABPresentLyrics(void) {
    UIWindow *window = SCABKeyWindow();
    UIViewController *presenter = SCABTopmostViewController(window.rootViewController);
    if (!presenter) return;
    if ([presenter isKindOfClass:[SCABLyricsViewController class]]) return;

    NSString *title = SCABNowPlayingTitle();
    if (title.length == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"No song is playing"
                                                                       message:@"Start a song in SoundCloud, then tap Lyrics."
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
        return;
    }

    SCABLyricsViewController *lyrics = [[SCABLyricsViewController alloc] initWithTitle:title
                                                                                artist:SCABNowPlayingArtist() ?: @""
                                                                              duration:SCABNowPlayingDuration()];
    lyrics.modalPresentationStyle = UIModalPresentationPageSheet;
    [presenter presentViewController:lyrics animated:YES completion:nil];
}

#pragma mark - Menu manager

@interface SCABMenuManager : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIButton *messagesButton;
@property (nonatomic, weak) UIButton *lyricsButton;
@property (nonatomic, weak) UIButton *outputButton;
@property (nonatomic, weak) UIButton *queueButton;
@property (nonatomic, strong) UIStackView *playerButtonRow;
@property (nonatomic, assign) BOOL lyricsButtonPlayerMode;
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

    UIButton *button = SCABMakePillButton(@"Ven's Tweak", @"gearshape.fill");
    button.translatesAutoresizingMaskIntoConstraints = NO;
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
    SCABInstallPlayerCaptureHooks();

    BOOL messagesVisible = SCABIsMessagesScreenVisible(window);
    [self updateMessagesButtonForWindow:window visible:messagesVisible];
    [self updatePlayerGlassForWindow:window];
    [self updateLyricsButtonForWindow:window];
}

// SoundCloud's comment box (the "Comment..." bar with the emoji reactions) sits
// right where the three glass buttons go, so it is put away while they show.
static NSHashTable *SCABHiddenCommentBars(void) {
    static NSHashTable *bars;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        bars = [NSHashTable weakObjectsHashTable];
    });
    return bars;
}

static UIView *SCABCommentBarFallback(UIView *root) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (queue.count > 0 && visited < 1500) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if ([view isKindOfClass:[UITextField class]]) {
            NSString *placeholder = (((UITextField *)view).placeholder ?: @"").lowercaseString;
            if ([placeholder containsString:@"comment"]) {
                UIView *bar = view;
                for (int i = 0; i < 4 && bar.superview && bar.superview != root; i++) {
                    CGRect frame = [bar.superview convertRect:bar.superview.bounds toView:root];
                    if (frame.size.height > 100.0) break;
                    bar = bar.superview;
                }
                return bar;
            }
        }
        for (UIView *subview in view.subviews) [queue addObject:subview];
    }
    return nil;
}

static void SCABSetCommentBarHidden(UIView *playerView, BOOL hide) {
    if (!hide) {
        for (UIView *bar in SCABHiddenCommentBars().allObjects) {
            bar.alpha = 1.0;
            bar.userInteractionEnabled = YES;
            bar.accessibilityElementsHidden = NO;
        }
        return;
    }
    if (!playerView) return;

    NSMutableArray<UIView *> *targets = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:playerView];
    NSInteger visited = 0;
    while (queue.count > 0 && visited < 2000) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        NSString *name = NSStringFromClass([view class]);
        if ([name containsString:@"PlayerInputOverlay"] || [name containsString:@"CommentInput"]
            || [name containsString:@"CommentBar"]) {
            [targets addObject:view];
            continue;
        }
        for (UIView *subview in view.subviews) [queue addObject:subview];
    }
    if (targets.count == 0) {
        UIView *fallback = SCABCommentBarFallback(playerView);
        if (fallback) [targets addObject:fallback];
    }

    for (UIView *bar in targets) {
        if (bar.alpha > 0.0) {
            [SCABHiddenCommentBars() addObject:bar];
        }
        bar.alpha = 0.0;
        bar.userInteractionEnabled = NO;
        bar.accessibilityElementsHidden = YES;
    }
}

- (void)updateLyricsButtonForWindow:(UIWindow *)window {
    NSString *title = SCABNowPlayingTitle();
    UIViewController *playerController = SCABVisiblePlayerViewController();
    BOOL playerVisible = (playerController != nil) ||
        (title.length > 0 && SCABViewShowsTitleNearTop(window, window, title));
    BOOL show = SCABIsLyricsEnabled() && title.length > 0 && playerVisible;
    SCABSetCommentBarHidden(playerController.view, show);
    if (!show) {
        if (self.playerButtonRow) {
            [self.playerButtonRow removeFromSuperview];
            self.playerButtonRow = nil;
            self.lyricsButton = nil;
            self.outputButton = nil;
            self.queueButton = nil;
        }
        self.lyricsButtonPlayerMode = NO;
        return;
    }

    if (self.playerButtonRow && self.playerButtonRow.window == window && self.lyricsButtonPlayerMode) {
        [self updateLyricsButtonActive];
        return;
    }

    [self.playerButtonRow removeFromSuperview];

    // Three round glass buttons under the transport controls: Lyrics, Output, Queue.
    UIButton *lyrics = SCABMakeRoundGlassButton(@"quote.bubble", @"Lyrics");
    lyrics.accessibilityIdentifier = @"ven_lyrics_button";
    [lyrics addTarget:self action:@selector(lyricsTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *output = SCABMakeRoundGlassButton(@"airplayaudio", @"Output");
    output.accessibilityIdentifier = @"ven_output_button";
    [output addTarget:self action:@selector(outputTapped) forControlEvents:UIControlEventTouchUpInside];
    UIButton *queue = SCABMakeRoundGlassButton(@"list.bullet", @"Queue");
    queue.accessibilityIdentifier = @"ven_queue_button";
    [queue addTarget:self action:@selector(queueTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[lyrics, output, queue]];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 18.0;
    row.alignment = UIStackViewAlignmentCenter;
    row.accessibilityIdentifier = @"ven_player_row";
    [window addSubview:row];

    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray array];
    for (UIButton *button in @[lyrics, output, queue]) {
        [constraints addObjectsFromArray:@[
            [button.widthAnchor constraintEqualToConstant:50.0],
            [button.heightAnchor constraintEqualToConstant:50.0],
        ]];
    }
    [constraints addObjectsFromArray:@[
        [row.centerXAnchor constraintEqualToAnchor:window.centerXAnchor],
        [row.bottomAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.bottomAnchor constant:-78.0],
        [row.heightAnchor constraintEqualToConstant:50.0],
    ]];
    [NSLayoutConstraint activateConstraints:constraints];

    self.playerButtonRow = row;
    self.lyricsButton = lyrics;
    self.outputButton = output;
    self.queueButton = queue;
    self.lyricsButtonPlayerMode = YES;
    [self updateLyricsButtonActive];
}

- (void)updateLyricsButtonActive {
    UIButton *button = self.lyricsButton;
    if (!button) return;
    UIWindow *window = SCABKeyWindow();
    UIViewController *top = window ? SCABTopmostViewController(window.rootViewController) : nil;
    BOOL active = [top isKindOfClass:[SCABLyricsViewController class]];
    UIButtonConfiguration *configuration = button.configuration;
    configuration.image = [UIImage systemImageNamed:(active ? @"quote.bubble.fill" : @"quote.bubble")];
    button.configuration = configuration;
    button.accessibilityValue = active ? @"Open" : @"Closed";
}

- (BOOL)triggerPlayerControlWithKeywords:(NSArray<NSString *> *)keywords {
    UIViewController *player = SCABVisiblePlayerViewController();
    if (!player) return NO;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:player.view];
    NSInteger visited = 0;
    while (queue.count > 0 && visited < 1500) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (view.window && !view.hidden && [view isKindOfClass:[UIControl class]]) {
            NSMutableArray<NSString *> *texts = [NSMutableArray array];
            if (view.accessibilityLabel.length) [texts addObject:view.accessibilityLabel.lowercaseString];
            if (view.accessibilityIdentifier.length) [texts addObject:view.accessibilityIdentifier.lowercaseString];
            for (NSString *text in texts) {
                for (NSString *keyword in keywords) {
                    if ([text containsString:keyword]) {
                        [(UIControl *)view sendActionsForControlEvents:UIControlEventTouchUpInside];
                        return YES;
                    }
                }
            }
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return NO;
}

- (void)showPlayerInfo:(NSString *)title message:(NSString *)message {
    UIWindow *window = SCABKeyWindow();
    UIViewController *top = window ? SCABTopmostViewController(window.rootViewController) : nil;
    if (!top) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

- (void)outputTapped {
    if (![self triggerPlayerControlWithKeywords:@[@"cast", @"output", @"airplay", @"device"]] ) {
        [self showPlayerInfo:@"Output" message:@"Use the cast button on the player to pick a device."];
    }
}

- (void)queueTapped {
    if (![self triggerPlayerControlWithKeywords:@[@"queue", @"up next"]] ) {
        [self showPlayerInfo:@"Queue" message:@"Use the queue button at the bottom of the player."];
    }
}

- (void)updatePlayerGlassForWindow:(UIWindow *)window {
    UIViewController *playerController = SCABVisiblePlayerViewController();
    if (!playerController) return;
    UIView *view = playerController.view;
    if (!view || view.bounds.size.width < 1.0) return;

    BOOL on = SCABIsLiquidGlassEnabled();
    NSMutableArray<UIView *> *gradients = [NSMutableArray array];
    SCABCollectGradientViews(view, gradients);
    for (UIView *gradient in gradients) {
        CGRect frame = [gradient convertRect:gradient.bounds toView:view];
        BOOL large = frame.size.width >= view.bounds.size.width * 0.6 &&
                     frame.size.height >= view.bounds.size.height * 0.4;
        if (large) gradient.hidden = on;
    }

    UIVisualEffectView *pane = objc_getAssociatedObject(view, &SCABGlassPaneKey);
    if (!on) {
        if (pane) pane.hidden = YES;
        return;
    }

    view.backgroundColor = [UIColor clearColor];
    pane = SCABGlassPane(view);
    pane.hidden = NO;
    pane.frame = view.bounds;
    [view sendSubviewToBack:pane];
    SCABShapeGlass(pane, 0.0);
}

- (void)lyricsTapped {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self lyricsTapped]; });
        return;
    }
    UIWindow *window = SCABKeyWindow();
    UIViewController *top = window ? SCABTopmostViewController(window.rootViewController) : nil;
    if ([top isKindOfClass:[SCABLyricsViewController class]]) {
        [top dismissViewControllerAnimated:YES completion:^{
            [self updateLyricsButtonActive];
        }];
        return;
    }
    SCABPresentLyrics();
    [self updateLyricsButtonActive];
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
        SCABInstallPlayableDurationHooks();

        // --- liquid glass UI ---
        SCABSwizzle([UITabBar class],
                    @selector(layoutSubviews),
                    (IMP)SCABTabBarLayoutSubviews,
                    (IMP *)&SCABOrigTabBarLayoutSubviews);
        SCABSwizzle([UINavigationBar class],
                    @selector(layoutSubviews),
                    (IMP)SCABNavigationBarLayoutSubviews,
                    (IMP *)&SCABOrigNavigationBarLayoutSubviews);
        SCABInstallPlayerCaptureHooks();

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
