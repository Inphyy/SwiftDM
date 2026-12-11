#pragma once

#import <Foundation/Foundation.h>

#include "DownloadTask.hpp"
#include "DownloadBandwidth.hpp"

#include <memory>

@class SDMDownloadSettings;

NS_ASSUME_NONNULL_BEGIN

typedef void (^SDMDownloadObserver)(swiftdm::DownloadProgress progress, NSString* _Nullable detail);

@interface SDMDownloadTransfer : NSObject

@property(nonatomic, readonly) BOOL canRetry;
@property(nonatomic, readonly) NSTimeInterval retryAfter;

+ (BOOL)isDownloadURL:(NSURL* _Nullable)url;
+ (NSDictionary* _Nullable)checkpointAtURL:(NSURL* _Nullable)url;
+ (BOOL)hasPublishedFileForCheckpoint:(NSDictionary*)checkpoint destination:(NSURL*)destination;
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithURL:(NSURL*)url
                destination:(NSURL*)destination
                   observer:(SDMDownloadObserver)observer;
- (instancetype)initWithURL:(NSURL*)url
                destination:(NSURL*)destination
              temporaryName:(NSString*)temporaryName
                 checkpoint:(NSURL* _Nullable)checkpoint
             expectedSHA256:(NSString* _Nullable)expectedSHA256
                   observer:(SDMDownloadObserver)observer NS_DESIGNATED_INITIALIZER;
- (void)configureWithSettings:(SDMDownloadSettings*)settings
              sharedBandwidth:(std::shared_ptr<swiftdm::DownloadBandwidth>)sharedBandwidth;
- (void)setRateLimitBytesPerSecond:(std::uint64_t)bytesPerSecond;
- (void)setSourceWasUpdated:(BOOL)updated;
- (void)start;
- (void)pause;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
