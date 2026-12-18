#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// SCAdBlock - blocks ads in the SoundCloud iOS app.
//
// Two layers:
// 1. SoundCloud's own checks for "may I request ads?" return NO, so audio ads,
//    video ads and banner slots are never requested.
// 2. A NSURLProtocol is added to every NSURLSession. Requests to SoundCloud's ad
//    endpoints and to ad network hosts fail at once.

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
    if ([classes containsObject:[SCAdBlockProtocol class]]) return classes;
    return [@[[SCAdBlockProtocol class]] arrayByAddingObjectsFromArray:classes];
}

#pragma mark - Force a BOOL method to return NO

static void SCABForceBoolMethodToNO(const char *className, const char *selectorName) {
    Class cls = objc_getClass(className);
    if (!cls) return;

    Method method = class_getInstanceMethod(cls, sel_registerName(selectorName));
    if (!method) return;

    IMP replacement = imp_implementationWithBlock(^BOOL(id _self) {
        return NO;
    });
    method_setImplementation(method, replacement);
}

#pragma mark - Start

__attribute__((constructor)) static void SCAdBlockInit(void) {
    @autoreleasepool {
        [NSURLProtocol registerClass:[SCAdBlockProtocol class]];

        Class configClass = objc_getClass("NSURLSessionConfiguration");
        if (configClass) {
            Method method = class_getInstanceMethod(configClass, @selector(protocolClasses));
            if (method) {
                SCABOriginalProtocolClasses =
                    (NSArray *(*)(id, SEL))method_setImplementation(method, (IMP)SCABProtocolClasses);
            }
        }

        // Asked before any ad is requested: audio ads, video ads, interstitials, banners.
        SCABForceBoolMethodToNO("_TtC10SoundCloud19AdsRequestPermitter", "shouldRequestAds");

        // Banner slots on track, playlist, profile and search pages.
        SCABForceBoolMethodToNO("_TtC3Ads30DisplayAdBannerFeatureProvider", "canRequestAdBanner");
    }
}
