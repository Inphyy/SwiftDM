#pragma once

#import <Foundation/Foundation.h>

#include "DownloadTask.hpp"

NS_ASSUME_NONNULL_BEGIN

typedef void (^SDMDownloadObserver)(swiftdm::DownloadProgress progress, NSString* _Nullable detail);

@interface SDMDownloadTransfer : NSObject

+ (BOOL)isDownloadURL:(NSURL* _Nullable)url;
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)initWithURL:(NSURL*)url
                destination:(NSURL*)destination
                   observer:(SDMDownloadObserver)observer NS_DESIGNATED_INITIALIZER;
- (void)start;
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
