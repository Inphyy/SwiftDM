#pragma once

#import <Foundation/Foundation.h>

#include "SegmentScheduler.hpp"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SDMProxyMode) {
    SDMProxySystem,
    SDMProxyDirect,
    SDMProxyHTTP,
    SDMProxySOCKS5,
};

@interface SDMDownloadSettings : NSObject

@property(nonatomic) swiftdm::SegmentationMode segmentation;
@property(nonatomic) NSUInteger maximumConnections;
@property(nonatomic) NSUInteger perDownloadKBps;
@property(nonatomic) NSUInteger globalKBps;
@property(nonatomic, copy) NSString* userAgent;
@property(nonatomic) BOOL categoryFolders;
@property(nonatomic) BOOL showCompletion;
@property(nonatomic) SDMProxyMode proxyMode;
@property(nonatomic, copy) NSString* proxyHost;
@property(nonatomic) NSUInteger proxyPort;
@property(nonatomic, copy) NSString* proxyUser;

- (instancetype)initWithPreferences:(NSUserDefaults*)preferences;
- (void)saveToPreferences:(NSUserDefaults*)preferences;
- (NSString*)proxyPassword;
- (BOOL)storeProxyPassword:(NSString*)password error:(NSError* _Nullable*)error;
- (BOOL)configureSession:(NSURLSessionConfiguration*)configuration;
- (NSString* _Nullable)categoryForFilename:(NSString*)filename;

@end

NS_ASSUME_NONNULL_END
