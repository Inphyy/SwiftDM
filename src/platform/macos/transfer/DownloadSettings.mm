#import "DownloadSettings.h"

#import <CFNetwork/CFNetwork.h>
#import <Network/Network.h>
#import <Network/NSURLSession+Network.h>
#import <Security/Security.h>

#include <algorithm>

@interface SDMDownloadSettings ()
- (NSDictionary*)proxyPasswordQuery;
@end

@implementation SDMDownloadSettings

- (instancetype)initWithPreferences:(NSUserDefaults*)preferences {
    self = [super init];
    if (self) {
        NSDictionary* values = [preferences dictionaryForKey:@"DownloadSettings"];
        _segmentation = static_cast<swiftdm::SegmentationMode>(
            std::clamp<NSInteger>(values[@"mode"] ? [values[@"mode"] integerValue] : 2, 0, 2));
        _maximumConnections = std::clamp<NSInteger>(values[@"connections"] ? [values[@"connections"] integerValue] : 8,
                                                    1, 32);
        _perDownloadKBps = std::clamp<NSInteger>([values[@"taskLimit"] integerValue], 0, 10000000);
        _globalKBps = std::clamp<NSInteger>([values[@"globalLimit"] integerValue], 0, 10000000);
        _userAgent = [values[@"userAgent"] isKindOfClass:NSString.class] ? values[@"userAgent"] : @"";
        _categoryFolders = [values[@"categories"] boolValue];
        _showCompletion = [values[@"completion"] boolValue];
        _proxyMode = static_cast<SDMProxyMode>(std::clamp<NSInteger>([values[@"proxyMode"] integerValue], 0, 3));
        _proxyHost = [values[@"proxyHost"] isKindOfClass:NSString.class] ? values[@"proxyHost"] : @"";
        _proxyPort = std::clamp<NSInteger>([values[@"proxyPort"] integerValue], 0, 65535);
        _proxyUser = [values[@"proxyUser"] isKindOfClass:NSString.class] ? values[@"proxyUser"] : @"";
    }
    return self;
}

- (void)saveToPreferences:(NSUserDefaults*)preferences {
    [preferences setObject:@{
        @"mode": @(static_cast<NSInteger>(_segmentation)), @"connections": @(_maximumConnections),
        @"taskLimit": @(_perDownloadKBps), @"globalLimit": @(_globalKBps),
        @"userAgent": _userAgent, @"categories": @(_categoryFolders), @"completion": @(_showCompletion),
        @"proxyMode": @(_proxyMode), @"proxyHost": _proxyHost, @"proxyPort": @(_proxyPort), @"proxyUser": _proxyUser,
    } forKey:@"DownloadSettings"];
}

- (NSString*)proxyPassword {
    if (!_proxyUser.length || !_proxyHost.length) return @"";
    NSMutableDictionary* lookup = [[self proxyPasswordQuery] mutableCopy];
    lookup[(__bridge NSString*)kSecReturnData] = @YES;
    CFTypeRef result = nullptr;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)lookup, &result) != errSecSuccess) return @"";
    NSData* data = CFBridgingRelease(result);
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

- (BOOL)storeProxyPassword:(NSString*)password error:(NSError**)error {
    if (!_proxyUser.length || !_proxyHost.length) return YES;
    NSDictionary* query = [self proxyPasswordQuery];
    OSStatus result;
    if (!password.length) {
        result = SecItemDelete((__bridge CFDictionaryRef)query);
        if (result == errSecItemNotFound) return YES;
    } else {
        NSDictionary* update = @{(__bridge NSString*)kSecValueData: [password dataUsingEncoding:NSUTF8StringEncoding]};
        result = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
        if (result == errSecItemNotFound) {
            NSMutableDictionary* entry = [query mutableCopy];
            [entry addEntriesFromDictionary:update];
            result = SecItemAdd((__bridge CFDictionaryRef)entry, nullptr);
        }
    }
    if (result != errSecSuccess && error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:result userInfo:nil];
    return result == errSecSuccess;
}

- (BOOL)configureSession:(NSURLSessionConfiguration*)configuration {
    if (_userAgent.length) configuration.HTTPAdditionalHeaders = @{@"User-Agent": _userAgent};
    if (_proxyMode == SDMProxyDirect) {
        configuration.connectionProxyDictionary = @{
            (__bridge NSString*)kCFNetworkProxiesHTTPEnable: @NO, @"HTTPSEnable": @NO, @"SOCKSEnable": @NO,
            @"ProxyAutoConfigEnable": @NO, @"ProxyAutoDiscoveryEnable": @NO,
        };
    } else if (_proxyMode != SDMProxySystem) {
        if (!_proxyHost.length || !_proxyPort) return NO;
        if (@available(macOS 14.0, *)) {
            NSString* port = [NSString stringWithFormat:@"%lu", _proxyPort];
            nw_endpoint_t endpoint = nw_endpoint_create_host(_proxyHost.UTF8String, port.UTF8String);
            if (!endpoint) return NO;
            nw_proxy_config_t proxy = _proxyMode == SDMProxySOCKS5
                ? nw_proxy_config_create_socksv5(endpoint)
                : nw_proxy_config_create_http_connect(endpoint, nullptr);
            if (!proxy) return NO;
            if (_proxyUser.length) {
                nw_proxy_config_set_username_and_password(proxy, _proxyUser.UTF8String, self.proxyPassword.UTF8String);
            }
            configuration.proxyConfigurations = @[proxy];
        } else {
            NSString* prefix = _proxyMode == SDMProxySOCKS5 ? @"SOCKS" : @"HTTP";
            NSMutableDictionary* proxy = [@{
                [prefix stringByAppendingString:@"Enable"]: @YES,
                [prefix stringByAppendingString:@"Proxy"]: _proxyHost,
                [prefix stringByAppendingString:@"Port"]: @(_proxyPort),
            } mutableCopy];
            if (_proxyMode == SDMProxyHTTP) {
                [proxy addEntriesFromDictionary:@{@"HTTPSEnable": @YES, @"HTTPSProxy": _proxyHost, @"HTTPSPort": @(_proxyPort)}];
            }
            configuration.connectionProxyDictionary = proxy;
        }
    }
    return YES;
}

- (NSString*)categoryForFilename:(NSString*)filename {
    if (!_categoryFolders) return nil;
    NSString* suffix = filename.pathExtension.lowercaseString;
    if ([@[@"mp4", @"mov", @"mkv", @"webm", @"avi"] containsObject:suffix]) return @"视频";
    if ([@[@"mp3", @"aac", @"m4a", @"flac", @"wav"] containsObject:suffix]) return @"音频";
    if ([@[@"pdf", @"doc", @"docx", @"txt", @"xls", @"xlsx", @"pptx"] containsObject:suffix]) return @"文档";
    if ([@[@"zip", @"rar", @"7z", @"gz", @"tar"] containsObject:suffix]) return @"压缩包";
    if ([@[@"png", @"jpg", @"jpeg", @"gif", @"webp", @"heic"] containsObject:suffix]) return @"图片";
    if ([@[@"dmg", @"pkg"] containsObject:suffix]) return @"安装包";
    return @"其他";
}

- (NSDictionary*)proxyPasswordQuery {
    NSString* service = [NSString stringWithFormat:@"SwiftDM proxy %ld %@:%lu", (long)_proxyMode, _proxyHost, _proxyPort];
    return @{(__bridge NSString*)kSecClass: (__bridge NSString*)kSecClassGenericPassword,
             (__bridge NSString*)kSecAttrService: service, (__bridge NSString*)kSecAttrAccount: _proxyUser};
}

@end
