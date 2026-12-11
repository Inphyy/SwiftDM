#pragma once

#import <AppKit/AppKit.h>

@class SDMDownloadQueue;

@interface SDMDownloadSettingsPanel : NSWindowController

- (instancetype)initWithQueue:(SDMDownloadQueue*)queue;
- (void)presentForWindow:(NSWindow*)window;

@end
