#pragma once

#import <Foundation/Foundation.h>

#include "DownloadTask.hpp"
#import "DownloadSettings.h"

NS_ASSUME_NONNULL_BEGIN

@interface SDMDownloadItem : NSObject

@property(nonatomic, readonly) NSUUID* identifier;
@property(nonatomic, readonly) NSURL* source;
@property(nonatomic, readonly) NSURL* destination;
@property(nonatomic, readonly, nullable) NSString* expectedSHA256;
@property(nonatomic, nullable) NSDate* lastAttempt;
@property(nonatomic, copy, nullable) NSString* detail;
@property(nonatomic) swiftdm::DownloadProgress progress;
@property(nonatomic) BOOL changing;
@property(nonatomic, readonly, nullable) NSNumber* rateLimit;

- (instancetype)initWithSource:(NSURL*)source
                   destination:(NSURL*)destination
                expectedSHA256:(NSString* _Nullable)expectedSHA256;
- (instancetype _Nullable)initWithPropertyList:(NSDictionary*)values;
- (NSDictionary*)propertyList;
- (NSString*)temporaryName;
- (BOOL)isActive;
- (BOOL)canPause;
- (BOOL)canResume;
- (BOOL)canCancel;
- (BOOL)canRemove;

@end

typedef void (^SDMDownloadQueueObserver)(SDMDownloadItem* _Nullable item, BOOL reload);

@interface SDMDownloadQueue : NSObject

@property(nonatomic, copy, nullable) SDMDownloadQueueObserver observer;
@property(nonatomic, copy, nullable) void (^completionObserver)(SDMDownloadItem* item);
@property(nonatomic, readonly) NSArray<SDMDownloadItem*>* items;
@property(nonatomic, readonly) NSUInteger activeCount;
@property(nonatomic, readonly) double totalSpeed;
@property(nonatomic, readonly, nullable) NSString* lastError;
@property(nonatomic, readonly) NSURL* saveDirectory;
@property(nonatomic, readonly) NSUInteger parallelDownloads;
@property(nonatomic, readonly) NSUInteger automaticRetries;
@property(nonatomic, readonly) SDMDownloadSettings* settings;

- (instancetype)init;
- (instancetype)initWithDirectory:(NSURL*)directory preferences:(NSUserDefaults*)preferences;
- (SDMDownloadSettings*)editableSettings;
- (void)applyDownloadSettings:(SDMDownloadSettings*)settings;
- (void)applySaveDirectory:(NSURL*)directory parallelDownloads:(NSUInteger)parallel retries:(NSUInteger)retries;
- (BOOL)containsPendingDestination:(NSURL*)destination;
- (SDMDownloadItem* _Nullable)addSource:(NSURL*)source expectedSHA256:(NSString* _Nullable)expectedSHA256;
- (SDMDownloadItem* _Nullable)addSource:(NSURL*)source
                           destination:(NSURL*)destination
                        expectedSHA256:(NSString* _Nullable)expectedSHA256;
- (void)pauseItem:(SDMDownloadItem*)item;
- (void)resumeItem:(SDMDownloadItem*)item;
- (BOOL)replaceSource:(NSURL*)source forItem:(SDMDownloadItem*)item;
- (BOOL)setRateLimit:(NSNumber* _Nullable)limit forItem:(SDMDownloadItem*)item;
- (void)cancelItem:(SDMDownloadItem*)item;
- (void)removeItem:(SDMDownloadItem*)item;
- (void)prepareToQuit:(void (^)(void))completion;

@end

NS_ASSUME_NONNULL_END
