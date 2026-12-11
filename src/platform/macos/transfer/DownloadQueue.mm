#import "DownloadQueue.h"

#import "DownloadTransfer.h"

#include <algorithm>
#include <cerrno>
#include <sys/stat.h>

using swiftdm::DownloadProgress;
using swiftdm::DownloadState;

@interface SDMDownloadItem ()
@property(nonatomic) NSUInteger retriesUsed;
@property(nonatomic) NSUInteger revision;
@property(nonatomic, readwrite) NSURL* source;
@property(nonatomic, readwrite, nullable) NSNumber* rateLimit;
@property(nonatomic) BOOL sourceWasUpdated;
@end

@implementation SDMDownloadItem

- (instancetype)initWithSource:(NSURL*)source destination:(NSURL*)destination expectedSHA256:(NSString*)expectedSHA256 {
    self = [super init];
    if (self) {
        _identifier = NSUUID.UUID;
        _source = [source copy];
        _destination = [destination copy];
        _expectedSHA256 = [expectedSHA256 copy];
        _progress = {DownloadState::Queued, 0, std::nullopt, 0, std::nullopt};
    }
    return self;
}

- (instancetype)initWithPropertyList:(NSDictionary*)values {
    if (![values[@"version"] isEqual:@1] || ![values[@"id"] isKindOfClass:NSString.class] ||
        ![values[@"source"] isKindOfClass:NSString.class] || ![values[@"destination"] isKindOfClass:NSString.class] ||
        ![values[@"state"] isKindOfClass:NSNumber.class] || ![values[@"received"] isKindOfClass:NSNumber.class] ||
        [values[@"received"] longLongValue] < 0 || ![values[@"destination"] hasPrefix:@"/"]) {
        return nil;
    }
    NSUUID* identifier = [[NSUUID alloc] initWithUUIDString:values[@"id"]];
    NSURL* source = [NSURL URLWithString:values[@"source"]];
    const NSInteger state = [values[@"state"] integerValue];
    if (!identifier || ![SDMDownloadTransfer isDownloadURL:source] ||
        state < static_cast<NSInteger>(DownloadState::Ready) ||
        state > static_cast<NSInteger>(DownloadState::Verifying)) {
        return nil;
    }
    self = [self initWithSource:source
                    destination:[NSURL fileURLWithPath:values[@"destination"] isDirectory:NO]
                 expectedSHA256:[values[@"sha256"] isKindOfClass:NSString.class] ? values[@"sha256"] : nil];
    if (self) {
        _identifier = identifier;
        _lastAttempt = [values[@"lastAttempt"] isKindOfClass:NSDate.class] ? values[@"lastAttempt"] : nil;
        _detail = [values[@"detail"] isKindOfClass:NSString.class] ? values[@"detail"] : nil;
        _rateLimit = [values[@"rateLimit"] isKindOfClass:NSNumber.class] ? values[@"rateLimit"] : nil;
        _sourceWasUpdated = [values[@"sourceWasUpdated"] boolValue];
        _progress.state = static_cast<DownloadState>(state);
        _progress.received = [values[@"received"] unsignedLongLongValue];
        if ([values[@"total"] isKindOfClass:NSNumber.class] && [values[@"total"] longLongValue] >= 0 &&
            [values[@"total"] unsignedLongLongValue] >= _progress.received) {
            _progress.total = [values[@"total"] unsignedLongLongValue];
        }
    }
    return self;
}

- (NSDictionary*)propertyList {
    NSMutableDictionary* values = [@{
        @"version": @1, @"id": _identifier.UUIDString, @"source": _source.absoluteString,
        @"destination": _destination.path, @"state": @(static_cast<int>(_progress.state)),
        @"received": @(_progress.received),
    } mutableCopy];
    if (_progress.total) values[@"total"] = @(*_progress.total);
    if (_lastAttempt) values[@"lastAttempt"] = _lastAttempt;
    if (_detail) values[@"detail"] = _detail;
    if (_expectedSHA256.length) values[@"sha256"] = _expectedSHA256;
    if (_rateLimit) values[@"rateLimit"] = _rateLimit;
    if (_sourceWasUpdated) values[@"sourceWasUpdated"] = @YES;
    return values;
}

- (NSString*)temporaryName {
    return [NSString stringWithFormat:@".SwiftDM-%@.part", _identifier.UUIDString];
}

- (BOOL)isActive {
    return _progress.state == DownloadState::Connecting || _progress.state == DownloadState::Downloading ||
           _progress.state == DownloadState::Verifying;
}

- (BOOL)canPause {
    return !_changing && (_progress.state == DownloadState::Connecting || _progress.state == DownloadState::Downloading ||
                          _progress.state == DownloadState::Queued || _progress.state == DownloadState::RetryWaiting);
}

- (BOOL)canResume {
    return !_changing && (_progress.state == DownloadState::Paused || _progress.state == DownloadState::Failed ||
                          _progress.state == DownloadState::Cancelled);
}

- (BOOL)canCancel {
    return !_changing && (_progress.state == DownloadState::Connecting || _progress.state == DownloadState::Downloading ||
                          _progress.state == DownloadState::Queued || _progress.state == DownloadState::RetryWaiting ||
                          _progress.state == DownloadState::Paused || _progress.state == DownloadState::Failed);
}

- (BOOL)canRemove {
    return !_changing && (_progress.state == DownloadState::Failed || _progress.state == DownloadState::Paused ||
                          _progress.state == DownloadState::Cancelled || _progress.state == DownloadState::Completed);
}

@end

@interface SDMDownloadQueue ()

- (NSString*)suggestedFilenameForURL:(NSURL*)url;
- (NSURL*)historyURLForItem:(SDMDownloadItem*)item;
- (NSURL*)checkpointURLForItem:(SDMDownloadItem*)item;
- (void)loadHistory;
- (BOOL)persistItem:(SDMDownloadItem*)item;
- (BOOL)removeFileAtURL:(NSURL*)url;
- (BOOL)removePartialFilesForItem:(SDMDownloadItem*)item;
- (void)changeItem:(SDMDownloadItem*)item toState:(DownloadState)state detail:(NSString*)detail;
- (void)startWaitingItems;
- (void)startItem:(SDMDownloadItem*)item;
- (void)updateItem:(SDMDownloadItem*)item withProgress:(DownloadProgress)progress detail:(NSString*)detail;
- (void)scheduleRetryForItem:(SDMDownloadItem*)item after:(NSTimeInterval)retryAfter;
- (void)notifyChangeForItem:(SDMDownloadItem*)item reload:(BOOL)reload;
- (void)finishQuittingIfIdle;

@end

@implementation SDMDownloadQueue {
    NSURL* _directory;
    NSUserDefaults* _preferences;
    NSMutableArray<SDMDownloadItem*>* _items;
    NSMutableDictionary<NSUUID*, SDMDownloadTransfer*>* _transfers;
    std::shared_ptr<swiftdm::DownloadBandwidth> _sharedBandwidth;
    BOOL _quitting;
    void (^_quitCompletion)(void);
}

- (instancetype)init {
    NSURL* support = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
                                                         inDomain:NSUserDomainMask
                                                appropriateForURL:nil
                                                           create:YES
                                                            error:nil];
    NSURL* directory = [support URLByAppendingPathComponent:@"SwiftDM/Downloads" isDirectory:YES];
    return [self initWithDirectory:directory preferences:NSUserDefaults.standardUserDefaults];
}

- (instancetype)initWithDirectory:(NSURL*)directory preferences:(NSUserDefaults*)preferences {
    self = [super init];
    if (self) {
        _directory = directory;
        _preferences = preferences;
        _items = [NSMutableArray array];
        _transfers = [NSMutableDictionary dictionary];
        _settings = [[SDMDownloadSettings alloc] initWithPreferences:_preferences];
        _sharedBandwidth = std::make_shared<swiftdm::DownloadBandwidth>();
        _sharedBandwidth->setRate(_settings.globalKBps * 1000);
        NSString* path = [_preferences stringForKey:@"DownloadDirectory"];
        _saveDirectory = path.length ? [NSURL fileURLWithPath:path isDirectory:YES]
                                     : [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory
                                                                            inDomains:NSUserDomainMask].firstObject;
        NSNumber* parallel = [_preferences objectForKey:@"ParallelDownloads"];
        NSNumber* retries = [_preferences objectForKey:@"AutomaticRetries"];
        _parallelDownloads = static_cast<NSUInteger>(std::clamp<NSInteger>(parallel ? parallel.integerValue : 2, 1, 8));
        _automaticRetries = static_cast<NSUInteger>(std::clamp<NSInteger>(retries ? retries.integerValue : 2, 0, 5));
        if (!_directory || ![NSFileManager.defaultManager createDirectoryAtURL:_directory
                                                 withIntermediateDirectories:YES
                                                                  attributes:@{NSFilePosixPermissions: @0700}
                                                                       error:nil]) {
            _lastError = @"无法打开任务数据目录。请检查权限和可用空间。";
        } else {
            [self loadHistory];
        }
    }
    return self;
}

- (NSArray<SDMDownloadItem*>*)items {
    return _items;
}

- (NSUInteger)activeCount {
    return _transfers.count;
}

- (double)totalSpeed {
    double rate = 0;
    for (SDMDownloadItem* item in _items) {
        if (item.isActive) rate += item.progress.bytesPerSecond;
    }
    return rate;
}

- (SDMDownloadSettings*)editableSettings {
    return [[SDMDownloadSettings alloc] initWithPreferences:_preferences];
}

- (void)applyDownloadSettings:(SDMDownloadSettings*)settings {
    _settings = settings;
    [_settings saveToPreferences:_preferences];
    _sharedBandwidth->setRate(settings.globalKBps * 1000);
    for (SDMDownloadItem* item in _items) {
        const auto rate = item.rateLimit ? item.rateLimit.unsignedIntegerValue : settings.perDownloadKBps;
        [_transfers[item.identifier] setRateLimitBytesPerSecond:rate * 1000];
    }
}

- (void)applySaveDirectory:(NSURL*)directory parallelDownloads:(NSUInteger)parallel retries:(NSUInteger)retries {
    _saveDirectory = directory;
    _parallelDownloads = std::clamp<NSUInteger>(parallel, 1, 8);
    _automaticRetries = std::min<NSUInteger>(retries, 5);
    [_preferences setObject:directory.path forKey:@"DownloadDirectory"];
    [_preferences setInteger:_parallelDownloads forKey:@"ParallelDownloads"];
    [_preferences setInteger:_automaticRetries forKey:@"AutomaticRetries"];
    [self startWaitingItems];
    [self notifyChangeForItem:nil reload:NO];
}

- (BOOL)containsPendingDestination:(NSURL*)destination {
    NSURL* directory = destination.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath;
    NSString* name = destination.lastPathComponent;
    NSNumber* caseSensitive = nil;
    [directory getResourceValue:&caseSensitive forKey:NSURLVolumeSupportsCaseSensitiveNamesKey error:nil];
    const NSStringCompareOptions options = caseSensitive && !caseSensitive.boolValue ? NSCaseInsensitiveSearch : 0;
    for (SDMDownloadItem* item in _items) {
        if (item.progress.state != DownloadState::Completed && item.progress.state != DownloadState::Cancelled &&
            [name compare:item.destination.lastPathComponent options:options] == NSOrderedSame &&
            [item.destination.URLByDeletingLastPathComponent.URLByResolvingSymlinksInPath isEqual:directory]) {
            return YES;
        }
    }
    return NO;
}

- (SDMDownloadItem*)addSource:(NSURL*)source expectedSHA256:(NSString*)expectedSHA256 {
    if (_quitting || ![SDMDownloadTransfer isDownloadURL:source]) {
        _lastError = @"无法新建下载。";
        return nil;
    }
    NSURL* directory = self.saveDirectory;
    if (!directory.isFileURL) {
        _lastError = @"请在设置中选择默认下载目录。";
        return nil;
    }
    NSString* filename = [self suggestedFilenameForURL:source];
    NSString* category = [_settings categoryForFilename:filename];
    if (category) {
        directory = [directory URLByAppendingPathComponent:category isDirectory:YES];
    }
    NSError* error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES
                                                attributes:nil error:&error]) {
        _lastError = [NSString stringWithFormat:@"无法打开下载目录。%@", error.localizedDescription ?: @""];
        return nil;
    }

    NSString* extension = filename.pathExtension;
    NSString* stem = filename.stringByDeletingPathExtension;
    NSString* candidate = filename;
    for (NSUInteger suffix = 1;; ++suffix) {
        NSURL* destination = [directory URLByAppendingPathComponent:candidate isDirectory:NO];
        struct stat entry;
        if (lstat(destination.fileSystemRepresentation, &entry) == -1) {
            if (errno != ENOENT) {
                _lastError = @"无法检查保存位置。请在设置中确认下载目录及其访问权限。";
                return nil;
            }
            if (![self containsPendingDestination:destination]) {
                return [self addSource:source destination:destination expectedSHA256:expectedSHA256];
            }
        }
        candidate = [NSString stringWithFormat:@"%@ (%lu)", stem, (unsigned long)suffix];
        if (extension.length) {
            candidate = [candidate stringByAppendingPathExtension:extension];
        }
    }
}

- (SDMDownloadItem*)addSource:(NSURL*)source destination:(NSURL*)destination expectedSHA256:(NSString*)expectedSHA256 {
    if (_quitting || ![SDMDownloadTransfer isDownloadURL:source] || !destination.isFileURL ||
        [self containsPendingDestination:destination]) {
        return nil;
    }
    SDMDownloadItem* item = [[SDMDownloadItem alloc] initWithSource:source
                                                       destination:destination
                                                    expectedSHA256:expectedSHA256];
    if (![self persistItem:item]) {
        [self notifyChangeForItem:nil reload:NO];
        return nil;
    }
    [_items addObject:item];
    [self notifyChangeForItem:item reload:YES];
    [self startWaitingItems];
    return item;
}

- (void)pauseItem:(SDMDownloadItem*)item {
    if (!item.canPause) return;
    ++item.revision;
    SDMDownloadTransfer* transfer = _transfers[item.identifier];
    if (transfer) {
        item.changing = YES;
        [self notifyChangeForItem:item reload:NO];
        [transfer pause];
    } else {
        [self changeItem:item toState:DownloadState::Paused detail:nil];
    }
}

- (void)resumeItem:(SDMDownloadItem*)item {
    if (_quitting || !item.canResume) return;
    if ((item.progress.state == DownloadState::Cancelled && [self containsPendingDestination:item.destination]) ||
        [NSFileManager.defaultManager fileExistsAtPath:item.destination.path]) {
        item.detail = @"此保存位置已被占用。请移走同名文件后重试，或重新新建下载。";
        [self notifyChangeForItem:item reload:NO];
        return;
    }
    item.retriesUsed = 0;
    ++item.revision;
    [self changeItem:item toState:DownloadState::Queued detail:nil];
    [self startWaitingItems];
}

- (BOOL)replaceSource:(NSURL*)source forItem:(SDMDownloadItem*)item {
    if (_quitting || !item.canResume || ![SDMDownloadTransfer isDownloadURL:source]) return NO;
    NSURL* previous = item.source;
    const BOOL previouslyUpdated = item.sourceWasUpdated;
    item.source = source;
    item.sourceWasUpdated = previouslyUpdated || ![source isEqual:previous];
    if (![self persistItem:item]) {
        item.source = previous;
        item.sourceWasUpdated = previouslyUpdated;
        return NO;
    }
    [self resumeItem:item];
    return YES;
}

- (BOOL)setRateLimit:(NSNumber*)limit forItem:(SDMDownloadItem*)item {
    if (limit && (limit.longLongValue < 0 || limit.unsignedLongLongValue > 10000000)) return NO;
    NSNumber* previous = item.rateLimit;
    item.rateLimit = limit;
    if (![self persistItem:item]) {
        item.rateLimit = previous;
        return NO;
    }
    const NSUInteger rate = limit ? limit.unsignedIntegerValue : _settings.perDownloadKBps;
    [_transfers[item.identifier] setRateLimitBytesPerSecond:rate * 1000];
    return YES;
}

- (void)cancelItem:(SDMDownloadItem*)item {
    if (!item.canCancel) return;
    ++item.revision;
    SDMDownloadTransfer* transfer = _transfers[item.identifier];
    if (transfer) {
        item.changing = YES;
        [self notifyChangeForItem:item reload:NO];
        [transfer cancel];
    } else if ([self removePartialFilesForItem:item]) {
        item.progress = {DownloadState::Cancelled, 0, std::nullopt, 0, std::nullopt};
        [self changeItem:item toState:DownloadState::Cancelled detail:nil];
    } else {
        [self changeItem:item toState:DownloadState::Failed detail:@"无法清理临时文件，请检查保存位置。"];
    }
}

- (void)removeItem:(SDMDownloadItem*)item {
    if (!item.canRemove) return;
    if ((item.progress.state == DownloadState::Completed || [self removePartialFilesForItem:item]) &&
        [self removeFileAtURL:[self historyURLForItem:item]]) {
        [_items removeObjectIdenticalTo:item];
        [self notifyChangeForItem:nil reload:YES];
    } else {
        _lastError = @"无法移除此条记录。请检查保存位置和应用数据目录。";
        [self notifyChangeForItem:item reload:NO];
    }
}

- (void)prepareToQuit:(void (^)(void))completion {
    _quitting = YES;
    _quitCompletion = [completion copy];
    for (SDMDownloadItem* item in _items) {
        [self pauseItem:item];
    }
    [self finishQuittingIfIdle];
}

- (NSString*)suggestedFilenameForURL:(NSURL*)url {
    NSString* path = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES].percentEncodedPath;
    if (!path.length || [path hasSuffix:@"/"]) {
        return @"download";
    }
    NSMutableCharacterSet* invalid = [NSCharacterSet.controlCharacterSet mutableCopy];
    [invalid addCharactersInString:@"/:\\"];
    NSString* name = path.lastPathComponent.stringByRemovingPercentEncoding;
    name = [[name componentsSeparatedByCharactersInSet:invalid] componentsJoinedByString:@"_"];
    NSCharacterSet* outerCharacters = [NSCharacterSet characterSetWithCharactersInString:@". "];
    name = [name stringByTrimmingCharactersInSet:outerCharacters];
    constexpr auto suggestedNameLimit = 180;
    if ([name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > suggestedNameLimit) {
        NSMutableString* shortened = [NSMutableString string];
        __block NSUInteger bytes = 0;
        [name enumerateSubstringsInRange:NSMakeRange(0, name.length)
                                options:NSStringEnumerationByComposedCharacterSequences
                             usingBlock:^(NSString* part, NSRange range, NSRange enclosing, BOOL* stop) {
                               bytes += [part lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
                               if (bytes > suggestedNameLimit) {
                                   *stop = YES;
                               } else {
                                   [shortened appendString:part];
                               }
                             }];
        name = [shortened stringByTrimmingCharactersInSet:outerCharacters];
    }
    return name.length ? name : @"download";
}

- (NSURL*)historyURLForItem:(SDMDownloadItem*)item {
    return [[_directory URLByAppendingPathComponent:item.identifier.UUIDString] URLByAppendingPathExtension:@"plist"];
}

- (NSURL*)checkpointURLForItem:(SDMDownloadItem*)item {
    return [[_directory URLByAppendingPathComponent:item.identifier.UUIDString] URLByAppendingPathExtension:@"checkpoint"];
}

- (void)loadHistory {
    NSArray<NSURL*>* files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:_directory
                                                       includingPropertiesForKeys:nil options:0 error:nil];
    for (NSURL* file in files) {
        if (![file.pathExtension isEqualToString:@"plist"]) continue;
        NSDictionary* values = [NSDictionary dictionaryWithContentsOfURL:file error:nil];
        SDMDownloadItem* item = [[SDMDownloadItem alloc] initWithPropertyList:values];
        if (!item || ![file.lastPathComponent isEqualToString:[self historyURLForItem:item].lastPathComponent]) {
            _lastError = @"有任务记录无法读取。其余记录已载入。";
            continue;
        }
        if (item.progress.state != DownloadState::Completed && item.progress.state != DownloadState::Cancelled) {
            NSDictionary* checkpoint = [SDMDownloadTransfer checkpointAtURL:[self checkpointURLForItem:item]];
            auto progress = item.progress;
            progress.received = [checkpoint[@"bytes"] unsignedLongLongValue];
            progress.total = checkpoint[@"total"] ? std::optional<std::uint64_t>{[checkpoint[@"total"] unsignedLongLongValue]}
                                                   : std::nullopt;
            if ([SDMDownloadTransfer hasPublishedFileForCheckpoint:checkpoint destination:item.destination]) {
                progress.state = DownloadState::Completed;
                progress.total = progress.received;
                item.detail = nil;
            } else if (progress.state != DownloadState::Failed && progress.state != DownloadState::Paused) {
                progress.state = DownloadState::Paused;
                item.detail = @"上次退出前未完成。可选择继续。";
            }
            item.progress = progress;
            if (progress.state == DownloadState::Completed && [self persistItem:item]) {
                [self removeFileAtURL:[self checkpointURLForItem:item]];
            }
        }
        [_items addObject:item];
    }
    [_items sortUsingComparator:^NSComparisonResult(SDMDownloadItem* first, SDMDownloadItem* second) {
      return [(first.lastAttempt ?: NSDate.distantPast) compare:(second.lastAttempt ?: NSDate.distantPast)];
    }];
}

- (BOOL)persistItem:(SDMDownloadItem*)item {
    NSData* data = [NSPropertyListSerialization dataWithPropertyList:item.propertyList
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:nil];
    if (!_directory || ![data writeToURL:[self historyURLForItem:item] options:NSDataWritingAtomic error:nil]) {
        _lastError = @"任务记录保存失败。请检查可用空间和权限。";
        return NO;
    }
    return YES;
}

- (BOOL)removeFileAtURL:(NSURL*)url {
    if (!url) return NO;
    NSError* error;
    return [NSFileManager.defaultManager removeItemAtURL:url error:&error] ||
           ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileNoSuchFileError);
}

- (BOOL)removePartialFilesForItem:(SDMDownloadItem*)item {
    NSURL* part = [item.destination.URLByDeletingLastPathComponent URLByAppendingPathComponent:item.temporaryName];
    return [self removeFileAtURL:part] && [self removeFileAtURL:[self checkpointURLForItem:item]];
}

- (void)changeItem:(SDMDownloadItem*)item toState:(DownloadState)state detail:(NSString*)detail {
    auto progress = item.progress;
    progress.state = state;
    progress.bytesPerSecond = 0;
    progress.secondsRemaining.reset();
    item.progress = progress;
    item.detail = detail;
    item.changing = NO;
    [self persistItem:item];
    [self notifyChangeForItem:item reload:YES];
}

- (void)startWaitingItems {
    if (_quitting || _transfers.count >= _parallelDownloads) return;
    for (SDMDownloadItem* item in _items) {
        if (item.progress.state == DownloadState::Queued) {
            [self startItem:item];
            if (_transfers.count >= _parallelDownloads) break;
        }
    }
}

- (void)startItem:(SDMDownloadItem*)item {
    item.lastAttempt = NSDate.date;
    item.detail = nil;
    auto progress = item.progress;
    progress.state = DownloadState::Connecting;
    item.progress = progress;
    if (![self persistItem:item]) {
        [self changeItem:item toState:DownloadState::Failed detail:_lastError];
        return;
    }
    __weak SDMDownloadQueue* weakQueue = self;
    __weak SDMDownloadItem* weakItem = item;
    SDMDownloadTransfer* transfer = [[SDMDownloadTransfer alloc]
        initWithURL:item.source destination:item.destination temporaryName:item.temporaryName
        checkpoint:[self checkpointURLForItem:item] expectedSHA256:item.expectedSHA256
        observer:^(DownloadProgress update, NSString* detail) {
          SDMDownloadItem* liveItem = weakItem;
          if (liveItem) [weakQueue updateItem:liveItem withProgress:update detail:detail];
        }];
    [transfer configureWithSettings:_settings sharedBandwidth:_sharedBandwidth];
    if (item.rateLimit) [transfer setRateLimitBytesPerSecond:item.rateLimit.unsignedIntegerValue * 1000];
    [transfer setSourceWasUpdated:item.sourceWasUpdated];
    _transfers[item.identifier] = transfer;
    [self notifyChangeForItem:item reload:YES];
    [transfer start];
}

- (void)updateItem:(SDMDownloadItem*)item withProgress:(DownloadProgress)progress detail:(NSString*)detail {
    SDMDownloadTransfer* transfer = _transfers[item.identifier];
    if (!transfer) return;
    const auto previousState = item.progress.state;
    item.progress = progress;
    item.detail = detail;
    if (item.isActive) {
        [self notifyChangeForItem:item reload:previousState != progress.state];
        return;
    }
    [_transfers removeObjectForKey:item.identifier];
    const BOOL wasChanging = item.changing;
    item.changing = NO;
    if (progress.state == DownloadState::Failed && transfer.canRetry && !_quitting && !wasChanging &&
        item.retriesUsed < _automaticRetries) {
        [self scheduleRetryForItem:item after:transfer.retryAfter];
    } else {
        const BOOL saved = [self persistItem:item];
        if (saved && progress.state == DownloadState::Completed) {
            [self removeFileAtURL:[self checkpointURLForItem:item]];
        }
        [self notifyChangeForItem:item reload:YES];
        if (progress.state == DownloadState::Completed && _settings.showCompletion && self.completionObserver) {
            self.completionObserver(item);
        }
    }
    [self startWaitingItems];
    [self finishQuittingIfIdle];
}

- (void)scheduleRetryForItem:(SDMDownloadItem*)item after:(NSTimeInterval)retryAfter {
    const auto exponentialDelay = static_cast<NSTimeInterval>(1u << item.retriesUsed);
    const auto delay = std::clamp(std::max(exponentialDelay, retryAfter), 1.0, 86400.0);
    ++item.retriesUsed;
    const auto revision = ++item.revision;
    NSString* detail = [NSString stringWithFormat:@"%.0f 秒后重试（%lu/%lu）。", delay, item.retriesUsed, _automaticRetries];
    [self changeItem:item toState:DownloadState::RetryWaiting detail:detail];
    __weak SDMDownloadQueue* weakQueue = self;
    __weak SDMDownloadItem* weakItem = item;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      SDMDownloadQueue* queue = weakQueue;
      SDMDownloadItem* retry = weakItem;
      if (!queue || !retry || queue->_quitting || retry.revision != revision ||
          retry.progress.state != DownloadState::RetryWaiting) return;
      [queue changeItem:retry toState:DownloadState::Queued detail:nil];
      [queue startWaitingItems];
    });
}

- (void)notifyChangeForItem:(SDMDownloadItem*)item reload:(BOOL)reload {
    if (self.observer) self.observer(item, reload);
}

- (void)finishQuittingIfIdle {
    if (_quitting && !_transfers.count && _quitCompletion) {
        void (^completion)(void) = _quitCompletion;
        _quitCompletion = nil;
        completion();
    }
}

@end
