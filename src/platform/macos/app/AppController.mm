#import "AppController.h"

#import "DownloadQueue.h"
#import "DownloadSettingsPanel.h"
#import "DownloadTransfer.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>

using swiftdm::DownloadProgress;
using swiftdm::DownloadState;

@interface SDMToolbarButtonCell : NSButtonCell
@end

@implementation SDMToolbarButtonCell

- (void)drawInteriorWithFrame:(NSRect)frame inView:(NSView*)controlView {
    constexpr CGFloat iconSize = 24;
    constexpr CGFloat spacing = 6;
    // AppKit paints the title above the visual center of its line box.
    constexpr CGFloat visualCenterOffset = 3.5;
    NSImage* symbol = self.image;
    NSAttributedString* title = self.attributedTitle;
    const CGFloat titleHeight = std::ceil(title.size.height);
    const CGFloat iconSpace = symbol ? iconSize + spacing : 0;
    const BOOL flipped = controlView.isFlipped;
    const CGFloat visualCenter = NSMidY(frame) + (flipped ? visualCenterOffset : -visualCenterOffset);
    const CGFloat titleY = visualCenter - titleHeight / 2 + (flipped ? iconSpace : -iconSpace) / 2;

    if (symbol) {
        const NSSize naturalSize = symbol.size;
        const CGFloat scale = iconSize / std::max(naturalSize.width, naturalSize.height);
        const CGFloat width = naturalSize.width * scale;
        const CGFloat height = naturalSize.height * scale;
        const CGFloat iconY = titleY + (flipped ? -spacing - iconSize / 2 : titleHeight + spacing + iconSize / 2);
        [self drawImage:symbol
                 withFrame:NSMakeRect(NSMidX(frame) - width / 2, iconY - height / 2, width, height)
                    inView:controlView];
    }
    [self drawTitle:title withFrame:NSMakeRect(NSMinX(frame), titleY, NSWidth(frame), titleHeight) inView:controlView];
}

@end

@interface SDMProgressCell : NSTableCellView
- (instancetype)initWithFrame:(NSRect)frame;
- (void)displayProgress:(DownloadProgress)progress text:(NSString*)text;
@end

@implementation SDMProgressCell {
    NSProgressIndicator* _indicator;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _indicator = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
        _indicator.translatesAutoresizingMaskIntoConstraints = NO;
        _indicator.indeterminate = NO;
        _indicator.style = NSProgressIndicatorStyleBar;
        _indicator.controlSize = NSControlSizeSmall;
        _indicator.maxValue = 1;
        [self addSubview:_indicator];

        NSTextField* label = [NSTextField labelWithString:@""];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.alignment = NSTextAlignmentRight;
        label.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
        [label setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [self addSubview:label];
        self.textField = label;
        [NSLayoutConstraint activateConstraints:@[
            [_indicator.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:3],
            [_indicator.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_indicator.trailingAnchor constraintEqualToAnchor:label.leadingAnchor constant:-8],
            [label.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-4],
            [label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}

- (void)displayProgress:(DownloadProgress)progress text:(NSString*)text {
    _indicator.hidden = !progress.total.has_value();
    if (progress.total) {
        _indicator.doubleValue = *progress.total > 0 ? static_cast<double>(progress.received) / *progress.total
                                                      : (progress.state == DownloadState::Completed ? 1 : 0);
    }
    self.textField.stringValue = text;
}

@end

@interface SDMDownloadTableView : NSTableView
@end

@implementation SDMDownloadTableView

- (NSMenu*)menuForEvent:(NSEvent*)event {
    const NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (row < 0) return nil;
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(row)] byExtendingSelection:NO];
    return self.menu;
}

@end

typedef NS_ENUM(NSInteger, SDMFilter) {
    SDMFilterAll,
    SDMFilterIncomplete,
    SDMFilterComplete,
};

struct SDMMenuCommand {
    NSString* __unsafe_unretained title;
    SEL action;
    NSString* __unsafe_unretained key = @"";
    bool usesResponderChain = false;
};

@interface SDMAppController () <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate,
                              NSUserInterfaceValidations, NSTextFieldDelegate>

- (NSString*)applicationDisplayName;
- (void)appendCommands:(const SDMMenuCommand*)commands count:(NSUInteger)count toMenu:(NSMenu*)menu;
- (void)createStatusItem;
- (void)createShortcutMenu;
- (void)createWindow;
- (void)showMainWindow:(id)sender;
- (NSView*)createToolbar;
- (NSButton*)toolbarButton:(NSString*)title symbol:(NSString*)symbol action:(SEL)action hint:(NSString*)hint;
- (NSView*)createSidebar;
- (NSScrollView*)createTable;
- (void)selectFilter:(NSButton*)sender;
- (void)reloadRowsSelecting:(SDMDownloadItem*)selected;
- (void)queueChanged:(SDMDownloadItem*)item reload:(BOOL)reload;
- (SDMDownloadItem*)selectedItem;
- (void)refreshStatus;
- (void)newDownload:(id)sender;
- (void)paste:(id)sender;
- (void)promptForURL:(NSString*)initialText;
- (NSURL*)enteredURL;
- (NSString*)enteredHash;
- (void)enqueueDownloadForURL:(NSURL*)url hash:(NSString*)hash;
- (void)pauseDownload:(id)sender;
- (void)resumeDownload:(id)sender;
- (void)cancelDownload:(id)sender;
- (void)removeRecord:(id)sender;
- (void)showInFinder:(id)sender;
- (void)openFile:(id)sender;
- (void)showSettings:(id)sender;
- (void)replaceDownloadURL:(id)sender;
- (void)setDownloadLimit:(id)sender;
- (void)showCompletionIfAvailable;
- (void)showAbout:(id)sender;
- (void)quit:(id)sender;
- (void)showError:(NSString*)message;
- (NSString*)formatBytes:(std::uint64_t)bytes;
- (NSString*)formatRate:(double)bytesPerSecond;
- (NSString*)formatTimeRemaining:(std::optional<double>)seconds;
- (NSString*)textForState:(DownloadState)state;
- (NSImage*)iconForFilename:(NSString*)filename;

@end

@implementation SDMAppController {
    NSWindow* _window;
    NSStatusItem* _statusItem;
    NSTableView* _table;
    NSTextField* _status;
    NSTextField* _totalSpeed;
    NSTextField* _emptyMessage;
    NSArray<NSButton*>* _filterButtons;
    NSArray<NSButton*>* _toolbarButtons;
    NSTextField* _urlField;
    NSTextField* _hashField;
    NSButton* _continueButton;
    SDMDownloadSettingsPanel* _settingsPanel;
    NSMutableArray<SDMDownloadItem*>* _completedDownloads;
    SDMDownloadQueue* _queue;
    NSArray<SDMDownloadItem*>* _rows;
    NSDateFormatter* _attemptFormatter;
    SDMFilter _filter;
    BOOL _waitingToQuit;
}

- (NSString*)applicationDisplayName {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: @"Swift Download Manager";
}

- (void)appendCommands:(const SDMMenuCommand*)commands count:(NSUInteger)count toMenu:(NSMenu*)menu {
    for (NSUInteger index = 0; index < count; ++index) {
        const auto& command = commands[index];
        NSMenuItem* item = [menu addItemWithTitle:command.title action:command.action keyEquivalent:command.key];
        if (!command.usesResponderChain) item.target = self;
    }
}

- (void)createStatusItem {
    _statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSStatusBarButton* button = _statusItem.button;
    button.image = [NSImage imageNamed:@"SwiftDMStatus"];
    button.target = self;
    button.action = @selector(showMainWindow:);
    NSString* label = [@"打开 " stringByAppendingString:[self applicationDisplayName]];
    button.toolTip = label;
    [button setAccessibilityLabel:label];
}

- (void)createShortcutMenu {
    // Accessory apps still use the main menu to dispatch keyboard equivalents.
    NSString* name = [self applicationDisplayName];
    NSMenu* shortcuts = [[NSMenu alloc] initWithTitle:name];
    const SDMMenuCommand commands[] = {
        {@"新建下载…", @selector(newDownload:), @"n"},
        {@"设置…", @selector(showSettings:), @","},
        {@"完全退出", @selector(quit:), @"q"},
        {@"隐藏", @selector(hide:), @"h", true},
        {@"关闭窗口", @selector(performClose:), @"w", true},
        {@"剪切", @selector(cut:), @"x", true},
        {@"复制", @selector(copy:), @"c", true},
        {@"粘贴", @selector(paste:), @"v", true},
        {@"全选", @selector(selectAll:), @"a", true},
    };
    [self appendCommands:commands count:std::size(commands) toMenu:shortcuts];
    NSMenu* main = [[NSMenu alloc] init];
    [main addItemWithTitle:name action:nil keyEquivalent:@""].submenu = shortcuts;
    NSApp.mainMenu = main;
}

- (void)createWindow {
    NSWindowStyleMask style =
        NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1080, 570)
                                          styleMask:style backing:NSBackingStoreBuffered defer:NO];
    _window.title = [self applicationDisplayName];
    _window.contentMinSize = NSMakeSize(900, 320);
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    [_window center];

    NSView* toolbar = [self createToolbar];
    NSView* sidebar = [self createSidebar];
    NSScrollView* scroll = [self createTable];
    NSBox* toolbarLine = [[NSBox alloc] initWithFrame:NSZeroRect];
    NSBox* footerLine = [[NSBox alloc] initWithFrame:NSZeroRect];
    toolbarLine.boxType = NSBoxSeparator;
    footerLine.boxType = NSBoxSeparator;
    NSBox* sidebarLine = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, 1, 100)];
    sidebarLine.boxType = NSBoxSeparator;
    _emptyMessage = [NSTextField labelWithString:@""];
    _emptyMessage.textColor = NSColor.secondaryLabelColor;
    _status = [NSTextField labelWithString:@""];
    _status.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _status.textColor = NSColor.secondaryLabelColor;
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    _totalSpeed = [NSTextField labelWithString:@""];
    _totalSpeed.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
    _totalSpeed.textColor = NSColor.secondaryLabelColor;
    [_totalSpeed setContentHuggingPriority:NSLayoutPriorityRequired
                           forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_totalSpeed setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSView* content = _window.contentView;
    for (NSView* view in @[ toolbar, toolbarLine, sidebar, sidebarLine, scroll, _emptyMessage, footerLine, _status,
                            _totalSpeed ]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:view];
    }

    [NSLayoutConstraint activateConstraints:@[
        [toolbar.topAnchor constraintEqualToAnchor:content.topAnchor constant:5],
        [toolbar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [toolbar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [toolbar.heightAnchor constraintEqualToConstant:60],
        [toolbarLine.topAnchor constraintEqualToAnchor:toolbar.bottomAnchor constant:5],
        [toolbarLine.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [toolbarLine.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [toolbarLine.heightAnchor constraintEqualToConstant:1],
        [sidebar.topAnchor constraintEqualToAnchor:toolbarLine.bottomAnchor],
        [sidebar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [sidebar.bottomAnchor constraintEqualToAnchor:footerLine.topAnchor],
        [sidebar.widthAnchor constraintEqualToConstant:152],
        [sidebarLine.leadingAnchor constraintEqualToAnchor:sidebar.trailingAnchor],
        [sidebarLine.topAnchor constraintEqualToAnchor:sidebar.topAnchor],
        [sidebarLine.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor],
        [sidebarLine.widthAnchor constraintEqualToConstant:1],
        [scroll.leadingAnchor constraintEqualToAnchor:sidebarLine.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:toolbarLine.bottomAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:footerLine.topAnchor],
        [_emptyMessage.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
        [_emptyMessage.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
        [footerLine.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [footerLine.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [footerLine.heightAnchor constraintEqualToConstant:1],
        [footerLine.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-27],
        [_status.topAnchor constraintEqualToAnchor:footerLine.bottomAnchor constant:6],
        [_status.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [_status.trailingAnchor constraintEqualToAnchor:_totalSpeed.leadingAnchor constant:-16],
        [_totalSpeed.centerYAnchor constraintEqualToAnchor:_status.centerYAnchor],
        [_totalSpeed.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
    ]];
}

- (void)showMainWindow:(id)sender {
    if (!_window) return;
    if (NSApp.hidden) [NSApp unhideWithoutActivation];
    if (_window.miniaturized) [_window deminiaturize:sender];
    [_window makeKeyAndOrderFront:sender];
    if (!NSApp.active) {
        if (@available(macOS 14.0, *)) {
            [NSApp activate];
        } else {
            [NSApp activateIgnoringOtherApps:YES];
        }
    }
}

- (NSView*)createToolbar {
    NSButton* browser = [self toolbarButton:@"浏览器" symbol:@"globe" action:nil hint:@"浏览器接管将在后续版本提供"];
    browser.enabled = NO;
    _toolbarButtons = @[
        [self toolbarButton:@"新建下载" symbol:@"link.badge.plus" action:@selector(newDownload:) hint:@"新建下载（⌘N）"],
        [self toolbarButton:@"暂停" symbol:@"pause" action:@selector(pauseDownload:) hint:@"暂停所选下载"],
        [self toolbarButton:@"继续" symbol:@"play" action:@selector(resumeDownload:) hint:@"继续或重试所选下载"],
        [self toolbarButton:@"取消" symbol:@"stop" action:@selector(cancelDownload:) hint:@"取消所选下载"],
        [self toolbarButton:@"打开目录" symbol:@"folder" action:@selector(showInFinder:) hint:@"在 Finder 中显示保存位置"],
        [self toolbarButton:@"移除记录" symbol:@"text.badge.minus" action:@selector(removeRecord:) hint:@"移除所选下载记录"],
        [self toolbarButton:@"设置" symbol:@"gearshape" action:@selector(showSettings:) hint:@"下载设置（⌘,）"],
        browser,
        [self toolbarButton:@"关于" symbol:@"info.circle" action:@selector(showAbout:) hint:@"关于 Swift Download Manager"],
        [self toolbarButton:@"完全退出" symbol:@"rectangle.portrait.and.arrow.right"
                     action:@selector(quit:) hint:@"关闭 Swift Download Manager（⌘Q）"],
    ];
    NSMutableArray<NSView*>* views = [_toolbarButtons mutableCopy];
    NSView* gap = [[NSView alloc] init];
    [gap setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [views insertObject:gap atIndex:6];
    NSStackView* toolbar = [NSStackView stackViewWithViews:views];
    toolbar.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    toolbar.alignment = NSLayoutAttributeCenterY;
    toolbar.spacing = 5;
    for (NSView* view in views) {
        [toolbar setVisibilityPriority:NSStackViewVisibilityPriorityMustHold forView:view];
    }
    return toolbar;
}

- (NSButton*)toolbarButton:(NSString*)title symbol:(NSString*)symbol action:(SEL)action hint:(NSString*)hint {
    NSButton* button = [[NSButton alloc] initWithFrame:NSZeroRect];
    button.cell = [[SDMToolbarButtonCell alloc] initTextCell:title];
    [button setButtonType:NSButtonTypeMomentaryPushIn];
    button.target = action ? self : nil;
    button.action = action;
    if (@available(macOS 11.0, *)) {
        NSImage* image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:title];
        if (!image) {
            NSDictionary<NSString*, NSString*>* alternates = @{
                @"link.badge.plus": @"link",
                @"text.badge.minus": @"minus.circle",
                @"rectangle.portrait.and.arrow.right": @"escape",
            };
            NSString* alternate = alternates[symbol];
            if (alternate) {
                image = [NSImage imageWithSystemSymbolName:alternate accessibilityDescription:title];
            }
        }
        image = [image imageWithSymbolConfiguration:
            [NSImageSymbolConfiguration configurationWithPointSize:23
                                                           weight:NSFontWeightRegular
                                                            scale:NSImageSymbolScaleMedium]];
        [image setTemplate:YES];
        button.image = image;
    }
    button.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    button.alignment = NSTextAlignmentCenter;
    button.imagePosition = NSImageAbove;
    button.imageScaling = NSImageScaleProportionallyDown;
    button.bordered = NO;
    button.toolTip = hint;
    [button setAccessibilityLabel:title];
    [button.widthAnchor constraintEqualToConstant:74].active = YES;
    [button.heightAnchor constraintEqualToConstant:60].active = YES;
    return button;
}

- (NSView*)createSidebar {
    NSVisualEffectView* sidebar = [[NSVisualEffectView alloc] init];
    sidebar.material = NSVisualEffectMaterialSidebar;
    sidebar.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    NSMutableArray<NSButton*>* buttons = [NSMutableArray array];
    NSArray<NSString*>* symbols = @[ @"tray.and.arrow.down", @"clock", @"checkmark.circle" ];
    for (NSInteger index = SDMFilterAll; index <= SDMFilterComplete; ++index) {
        NSButton* button = [NSButton buttonWithTitle:@"" target:self action:@selector(selectFilter:)];
        button.tag = index;
        [button setButtonType:NSButtonTypePushOnPushOff];
        button.bordered = NO;
        button.wantsLayer = YES;
        button.layer.cornerRadius = 7;
        button.alignment = NSTextAlignmentLeft;
        button.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
        if (@available(macOS 11.0, *)) {
            button.image = [NSImage imageWithSystemSymbolName:symbols[index] accessibilityDescription:nil];
            button.imagePosition = NSImageLeft;
        }
        [button.heightAnchor constraintEqualToConstant:29].active = YES;
        [buttons addObject:button];
    }
    _filterButtons = buttons;
    NSStackView* stack = [NSStackView stackViewWithViews:buttons];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 5;
    [sidebar addSubview:stack];
    for (NSButton* button in buttons) {
        [button.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
    }
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:sidebar.topAnchor constant:14],
        [stack.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:10],
        [stack.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-10],
    ]];
    return sidebar;
}

- (NSScrollView*)createTable {
    NSScrollView* scroll = [[NSScrollView alloc] init];
    scroll.hasVerticalScroller = YES;
    scroll.hasHorizontalScroller = YES;
    scroll.autohidesScrollers = YES;
    _table = [[SDMDownloadTableView alloc] init];
    _table.delegate = self;
    _table.dataSource = self;
    _table.target = self;
    _table.doubleAction = @selector(openFile:);
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.allowsColumnReordering = NO;
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    _table.rowHeight = 31;
    [_table setAccessibilityLabel:@"下载任务"];
    NSMenu* menu = [[NSMenu alloc] init];
    const SDMMenuCommand commands[] = {
        {@"打开文件", @selector(openFile:)},
        {@"更新下载链接…", @selector(replaceDownloadURL:)},
        {@"单任务限速…", @selector(setDownloadLimit:)},
    };
    [self appendCommands:commands count:std::size(commands) toMenu:menu];
    _table.menu = menu;
    NSArray<NSString*>* titles = @[ @"文件名", @"大小", @"进度", @"状态", @"速度", @"剩余时间", @"最后尝试" ];
    const std::array<CGFloat, 7> widths = {245, 78, 112, 90, 92, 83, 124};
    for (NSUInteger index = 0; index < titles.count; ++index) {
        NSTableColumn* column = [[NSTableColumn alloc] initWithIdentifier:[NSString stringWithFormat:@"%lu", index]];
        column.title = titles[index];
        column.width = widths[index];
        column.minWidth = index == 0 ? 125 : 65;
        column.resizingMask = NSTableColumnUserResizingMask;
        if (index == 0) {
            column.resizingMask |= NSTableColumnAutoresizingMask;
            column.sortDescriptorPrototype = [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES];
        } else if (index == 6) {
            column.sortDescriptorPrototype = [NSSortDescriptor sortDescriptorWithKey:@"lastAttempt" ascending:NO];
        }
        [_table addTableColumn:column];
    }
    scroll.documentView = _table;
    _table.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"lastAttempt" ascending:NO] ];
    return scroll;
}

- (void)selectFilter:(NSButton*)sender {
    _filter = static_cast<SDMFilter>(sender.tag);
    [self reloadRowsSelecting:[self selectedItem]];
}

- (void)reloadRowsSelecting:(SDMDownloadItem*)selected {
    NSMutableArray<SDMDownloadItem*>* visible = [NSMutableArray array];
    for (SDMDownloadItem* item in _queue.items) {
        BOOL complete = item.progress.state == DownloadState::Completed;
        if (_filter == SDMFilterAll || (_filter == SDMFilterComplete) == complete) {
            [visible addObject:item];
        }
    }
    NSArray<NSSortDescriptor*>* order = _table.sortDescriptors;
    [visible sortUsingComparator:^NSComparisonResult(SDMDownloadItem* first, SDMDownloadItem* second) {
      for (NSSortDescriptor* sort in order) {
          NSComparisonResult result = [sort.key isEqualToString:@"name"]
              ? [first.destination.lastPathComponent localizedStandardCompare:second.destination.lastPathComponent]
              : [(first.lastAttempt ?: NSDate.distantPast) compare:(second.lastAttempt ?: NSDate.distantPast)];
          if (result != NSOrderedSame) {
              return sort.ascending ? result : static_cast<NSComparisonResult>(-result);
          }
      }
      return [first.identifier.UUIDString compare:second.identifier.UUIDString];
    }];
    _rows = visible;
    [_table reloadData];
    NSUInteger index = selected ? [_rows indexOfObjectIdenticalTo:selected] : NSNotFound;
    [_table selectRowIndexes:(index == NSNotFound ? NSIndexSet.indexSet : [NSIndexSet indexSetWithIndex:index])
        byExtendingSelection:NO];
    NSArray<NSString*>* emptyMessages = @[ @"暂无下载，点击“新建下载”添加链接", @"暂无未完成的下载", @"暂无已完成的下载" ];
    _emptyMessage.stringValue = emptyMessages[_filter];
    _emptyMessage.hidden = _rows.count > 0;
    [self refreshStatus];
}

- (void)queueChanged:(SDMDownloadItem*)item reload:(BOOL)reload {
    if (reload) {
        [self reloadRowsSelecting:[self selectedItem]];
        return;
    }
    NSUInteger index = item ? [_rows indexOfObjectIdenticalTo:item] : NSNotFound;
    if (index != NSNotFound && NSLocationInRange(index, [_table rowsInRect:_table.visibleRect])) {
        [_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:index]
                          columnIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, _table.numberOfColumns - 1)]];
    }
    [self refreshStatus];
}

- (SDMDownloadItem*)selectedItem {
    NSInteger index = _table ? _table.selectedRow : -1;
    return index >= 0 && static_cast<NSUInteger>(index) < _rows.count ? _rows[index] : nil;
}

- (void)refreshStatus {
    for (NSButton* button in _toolbarButtons) {
        button.enabled = button.action && [self validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)button];
    }
    NSUInteger complete = 0;
    NSArray<SDMDownloadItem*>* items = _queue.items;
    for (SDMDownloadItem* item in items) {
        complete += item.progress.state == DownloadState::Completed;
    }
    NSArray<NSString*>* names = @[ @"全部下载", @"未完成", @"已完成" ];
    const std::array<NSUInteger, 3> counts = {items.count, items.count - complete, complete};
    for (NSUInteger index = 0; index < _filterButtons.count; ++index) {
        NSButton* button = _filterButtons[index];
        button.title = [NSString stringWithFormat:@" %@  %lu", names[index], counts[index]];
        [button setAccessibilityLabel:[NSString stringWithFormat:@"%@，%lu 项", names[index], counts[index]]];
        button.state = index == _filter ? NSControlStateValueOn : NSControlStateValueOff;
        button.layer.backgroundColor = index == _filter ? [NSColor.controlAccentColor colorWithAlphaComponent:0.19].CGColor
                                                         : NSColor.clearColor.CGColor;
    }
    SDMDownloadItem* item = [self selectedItem];
    NSString* detail = item.changing ? @"正在处理…" : (item.detail ?: _queue.lastError);
    NSString* text = [NSString stringWithFormat:@"%lu 个活动任务", _queue.activeCount];
    _status.stringValue = detail.length ? [text stringByAppendingFormat:@"   ·   %@", detail] : text;
    _status.toolTip = detail;
    _totalSpeed.stringValue = [@"总速度 " stringByAppendingString:[self formatRate:_queue.totalSpeed]];
}

- (void)newDownload:(id)sender {
    NSString* pasted = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    NSString* trimmed = [pasted stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [self promptForURL:[SDMDownloadTransfer isDownloadURL:[NSURL URLWithString:trimmed ?: @""]] ? trimmed : @""];
}

- (void)paste:(id)sender {
    [self promptForURL:[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] ?: @""];
}

- (void)promptForURL:(NSString*)initialText {
    if (_window.attachedSheet || _waitingToQuit) {
        return;
    }
    [self showMainWindow:nil];
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"新建下载";
    _continueButton = [alert addButtonWithTitle:@"开始下载"];
    [alert addButtonWithTitle:@"取消"];
    NSView* fields = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 398, 108)];
    NSTextField* urlLabel = [NSTextField labelWithString:@"下载链接"];
    urlLabel.frame = NSMakeRect(0, 87, 398, 18);
    [fields addSubview:urlLabel];
    _urlField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 61, 398, 23)];
    _urlField.delegate = self;
    _urlField.placeholderString = @"https://example.com/file";
    _urlField.stringValue = initialText;
    [_urlField setAccessibilityLabel:@"下载链接"];
    [fields addSubview:_urlField];

    NSTextField* hashLabel = [NSTextField labelWithString:@"SHA-256（可选）"];
    hashLabel.frame = NSMakeRect(0, 29, 398, 18);
    [fields addSubview:hashLabel];
    _hashField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 3, 398, 23)];
    _hashField.placeholderString = @"64 位十六进制校验值";
    _hashField.delegate = self;
    [_hashField setAccessibilityLabel:@"SHA-256（可选）"];
    [fields addSubview:_hashField];
    _urlField.nextKeyView = _hashField;
    alert.accessoryView = fields;
    alert.window.initialFirstResponder = _urlField;
    _continueButton.enabled = [self enteredURL] != nil && [self enteredHash] != nil;
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      NSURL* url = [self enteredURL];
      NSString* hash = [self enteredHash];
      self->_urlField = nil;
      self->_hashField = nil;
      self->_continueButton = nil;
      if (response == NSAlertFirstButtonReturn && url && hash) {
          [self enqueueDownloadForURL:url hash:hash.length ? hash : nil];
      }
    }];
}

- (NSURL*)enteredURL {
    NSString* trimmed = [_urlField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURL* url = [NSURL URLWithString:trimmed ?: @""];
    return [SDMDownloadTransfer isDownloadURL:url] ? url : nil;
}

- (NSString*)enteredHash {
    NSString* hash = [_hashField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSCharacterSet* valid = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
    if (hash.length && (hash.length != 64 || [hash rangeOfCharacterFromSet:valid.invertedSet].location != NSNotFound)) {
        return nil;
    }
    return hash.lowercaseString;
}

- (void)enqueueDownloadForURL:(NSURL*)url hash:(NSString*)hash {
    SDMDownloadItem* item = [_queue addSource:url expectedSHA256:hash];
    if (!item) {
        [self showError:_queue.lastError ?: @"无法新建下载。"];
        return;
    }
    if (_filter == SDMFilterComplete) {
        _filter = SDMFilterAll;
    }
    [self reloadRowsSelecting:item];
    if (_table.selectedRow >= 0) {
        [_table scrollRowToVisible:_table.selectedRow];
    }
}

- (void)pauseDownload:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (item.canPause) {
        [_queue pauseItem:item];
    }
}

- (void)resumeDownload:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (item.canResume) {
        [_queue resumeItem:item];
    }
}

- (void)cancelDownload:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (!item.canCancel || _window.attachedSheet) {
        return;
    }
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"取消下载？";
    alert.informativeText = @"取消会清理临时文件。重新下载时将从头开始。";
    [alert addButtonWithTitle:@"返回"];
    [alert addButtonWithTitle:@"取消下载"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response == NSAlertSecondButtonReturn) {
          [self->_queue cancelItem:item];
      }
    }];
}

- (void)removeRecord:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (!item.canRemove || _window.attachedSheet) {
        return;
    }
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"移除下载记录？";
    alert.informativeText = item.progress.state == DownloadState::Completed ? @"已下载的文件会保留在保存目录。"
                                                                            : @"此任务的临时文件会一并清理。";
    [alert addButtonWithTitle:@"返回"];
    [alert addButtonWithTitle:@"移除记录"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response == NSAlertSecondButtonReturn) {
          [self->_queue removeItem:item];
      }
    }];
}

- (void)showInFinder:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (!item) {
        return;
    }
    if (item.progress.state == DownloadState::Completed &&
        [NSFileManager.defaultManager fileExistsAtPath:item.destination.path]) {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ item.destination ]];
    } else if (![NSWorkspace.sharedWorkspace openURL:item.destination.URLByDeletingLastPathComponent]) {
        [self showError:@"无法打开保存目录。"];
    }
}

- (void)openFile:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (item && item.progress.state == DownloadState::Completed && ![NSWorkspace.sharedWorkspace openURL:item.destination]) {
        [self showError:@"无法打开文件。文件可能已被移动或删除。"];
    }
}

- (void)showSettings:(id)sender {
    if (_window.attachedSheet || _waitingToQuit) return;
    [self showMainWindow:sender];
    _settingsPanel = [[SDMDownloadSettingsPanel alloc] initWithQueue:_queue];
    [_settingsPanel presentForWindow:_window];
}

- (void)replaceDownloadURL:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (!item.canResume || _window.attachedSheet) return;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"更新下载链接";
    alert.informativeText = item.expectedSHA256.length
        ? @"继续使用原来的 SHA-256 校验值核对下载结果。"
        : @"如果新链接指向不同地址，会从头下载。";
    NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 405, 24)];
    field.stringValue = item.source.absoluteString;
    [field setAccessibilityLabel:@"新的下载链接"];
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [alert addButtonWithTitle:@"更新并继续"];
    [alert addButtonWithTitle:@"取消"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response != NSAlertFirstButtonReturn) return;
      NSString* value = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      NSURL* url = [NSURL URLWithString:value];
      if (![self->_queue replaceSource:url forItem:item]) {
          [self showError:@"请填写有效的 HTTP 或 HTTPS 链接，并确认下载记录可写。"];
      }
    }];
}

- (void)setDownloadLimit:(id)sender {
    SDMDownloadItem* item = [self selectedItem];
    if (!item || _window.attachedSheet || item.progress.state == DownloadState::Completed) return;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"单任务限速";
    alert.informativeText = @"单位为 KB/s。留空使用默认值，0 表示不限速。";
    NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 205, 24)];
    field.stringValue = item.rateLimit.stringValue ?: @"";
    [field setAccessibilityLabel:@"单任务限速"];
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response != NSAlertFirstButtonReturn) return;
      NSString* value = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
      const BOOL digits = [value rangeOfCharacterFromSet:
          [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location == NSNotFound;
      if (!digits || value.length > 9 || value.integerValue > 10000000 ||
          ![self->_queue setRateLimit:value.length ? @(value.integerValue) : nil forItem:item]) {
          [self showError:@"请输入 0 到 10,000,000 之间的整数，或留空使用默认设置。"];
      }
    }];
}

- (void)showCompletionIfAvailable {
    if (_window.attachedSheet || _waitingToQuit || !_completedDownloads.count) return;
    SDMDownloadItem* item = _completedDownloads.firstObject;
    [_completedDownloads removeObjectAtIndex:0];
    [_window makeKeyAndOrderFront:nil];
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"下载完成";
    alert.informativeText = item.destination.lastPathComponent;
    [alert addButtonWithTitle:@"好"];
    [alert addButtonWithTitle:@"在 Finder 中显示"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response == NSAlertSecondButtonReturn) {
          [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[item.destination]];
      }
    }];
}

- (void)showAbout:(id)sender {
    [NSApp orderFrontStandardAboutPanelWithOptions:@{NSAboutPanelOptionApplicationName: [self applicationDisplayName]}];
}

- (void)quit:(id)sender {
    [NSApp terminate:sender];
}

- (void)showError:(NSString*)message {
    if (_window.attachedSheet) {
        return;
    }
    NSAlert* alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = message;
    [alert addButtonWithTitle:@"好"];
    [alert beginSheetModalForWindow:_window completionHandler:nil];
}

- (NSString*)formatBytes:(std::uint64_t)bytes {
    if (bytes > static_cast<std::uint64_t>(std::numeric_limits<long long>::max())) {
        return [NSString stringWithFormat:@"%.2f EB", static_cast<double>(bytes) / 1e18];
    }
    return [NSByteCountFormatter stringFromByteCount:static_cast<long long>(bytes)
                                         countStyle:NSByteCountFormatterCountStyleFile];
}

- (NSString*)formatRate:(double)bytesPerSecond {
    if (bytesPerSecond < 1) {
        return @"—";
    }
    constexpr double maxDisplayedRate = 1e18;
    return [[self formatBytes:static_cast<std::uint64_t>(std::min(bytesPerSecond, maxDisplayedRate))]
        stringByAppendingString:@"/s"];
}

- (NSString*)formatTimeRemaining:(std::optional<double>)seconds {
    if (!seconds) {
        return @"—";
    }
    constexpr auto maxDisplayedSeconds = 24 * 60 * 60;
    if (*seconds >= maxDisplayedSeconds) {
        return @"超过一天";
    }
    const auto rounded = static_cast<NSInteger>(std::ceil(*seconds));
    if (rounded >= 60) {
        return [NSString stringWithFormat:@"%ld:%02ld", rounded / 60, rounded % 60];
    }
    return [NSString stringWithFormat:@"%ld 秒", rounded];
}

- (NSString*)textForState:(DownloadState)state {
    switch (state) {
        case DownloadState::Ready:
        case DownloadState::Queued:
            return @"排队中";
        case DownloadState::Connecting:
            return @"连接中";
        case DownloadState::Downloading:
            return @"下载中";
        case DownloadState::Verifying:
            return @"校验中";
        case DownloadState::Paused:
            return @"已暂停";
        case DownloadState::RetryWaiting:
            return @"等待重试";
        case DownloadState::Completed:
            return @"已完成";
        case DownloadState::Failed:
            return @"失败";
        case DownloadState::Cancelled:
            return @"已取消";
    }
    return @"—";
}

- (NSImage*)iconForFilename:(NSString*)filename {
    if (@available(macOS 11.0, *)) {
        NSString* ext = filename.pathExtension.lowercaseString;
        NSDictionary<NSString*, NSString*>* types = @{
            @"pdf": @"doc.richtext", @"txt": @"doc.text", @"docx": @"doc.text", @"zip": @"doc.zipper",
            @"7z": @"doc.zipper", @"mp4": @"play.rectangle", @"mov": @"play.rectangle", @"mp3": @"music.note",
            @"png": @"photo", @"jpg": @"photo", @"csv": @"tablecells", @"xlsx": @"tablecells", @"dmg": @"externaldrive",
        };
        return [NSImage imageWithSystemSymbolName:types[ext] ?: @"doc" accessibilityDescription:nil];
    }
    return nil;
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    _queue = [[SDMDownloadQueue alloc] init];
    _completedDownloads = [NSMutableArray array];
    _attemptFormatter = [[NSDateFormatter alloc] init];
    _attemptFormatter.dateStyle = NSDateFormatterShortStyle;
    _attemptFormatter.timeStyle = NSDateFormatterShortStyle;
    [self createWindow];
    [self createStatusItem];
    [self createShortcutMenu];
    __weak SDMAppController* controller = self;
    _queue.observer = ^(SDMDownloadItem* item, BOOL reload) {
      [controller queueChanged:item reload:reload];
    };
    [self reloadRowsSelecting:nil];
    _queue.completionObserver = ^(SDMDownloadItem* item) {
      SDMAppController* app = controller;
      if (app) {
          [app->_completedDownloads addObject:item];
          [app showCompletionIfAvailable];
      }
    };
    [_window makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication*)application hasVisibleWindows:(BOOL)hasVisibleWindows {
    [self showMainWindow:nil];
    return NO;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)application {
    if (_waitingToQuit) {
        return NSTerminateLater;
    }
    if (!_queue.activeCount) {
        [_queue prepareToQuit:^{}];
        return NSTerminateNow;
    }
    if (_window.attachedSheet) {
        return NSTerminateCancel;
    }

    _waitingToQuit = YES;
    [self showMainWindow:nil];
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"暂停下载并完全退出？";
    alert.informativeText = @"重新打开应用后，可以从列表继续。服务器支持安全续传时，会接着已保存的进度下载。";
    [alert addButtonWithTitle:@"继续下载"];
    [alert addButtonWithTitle:@"完全退出"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response == NSAlertSecondButtonReturn) {
          [self refreshStatus];
          [self->_queue prepareToQuit:^{ [application replyToApplicationShouldTerminate:YES]; }];
      } else {
          self->_waitingToQuit = NO;
          [application replyToApplicationShouldTerminate:NO];
          [self refreshStatus];
      }
    }];
    return NSTerminateLater;
}

- (void)windowDidEndSheet:(NSNotification*)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self showCompletionIfAvailable];
    });
}

- (void)windowDidDeminiaturize:(NSNotification*)notification {
    [self reloadRowsSelecting:[self selectedItem]];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)command {
    if (_waitingToQuit || _window.attachedSheet) {
        return NO;
    }
    SEL action = command.action;
    SDMDownloadItem* item = [self selectedItem];
    if (action == @selector(pauseDownload:)) {
        return item.canPause;
    }
    if (action == @selector(resumeDownload:)) {
        return item.canResume;
    }
    if (action == @selector(cancelDownload:)) {
        return item.canCancel;
    }
    if (action == @selector(replaceDownloadURL:)) {
        return item.canResume;
    }
    if (action == @selector(setDownloadLimit:)) {
        return item && item.progress.state != DownloadState::Completed;
    }
    if (action == @selector(removeRecord:)) {
        return item.canRemove;
    }
    if (action == @selector(showInFinder:)) {
        return item != nil;
    }
    if (action == @selector(openFile:)) {
        return item && item.progress.state == DownloadState::Completed;
    }
    return YES;
}

- (void)controlTextDidChange:(NSNotification*)notification {
    _continueButton.enabled = [self enteredURL] != nil && [self enteredHash] != nil;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
    return static_cast<NSInteger>(_rows.count);
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification {
    [self refreshStatus];
}

- (void)tableView:(NSTableView*)tableView sortDescriptorsDidChange:(NSArray<NSSortDescriptor*>*)oldDescriptors {
    [self reloadRowsSelecting:[self selectedItem]];
}

- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)column row:(NSInteger)row {
    SDMDownloadItem* item = _rows[row];
    DownloadProgress progress = item.progress;
    NSInteger index = column.identifier.integerValue;
    if (index == 2) {
        SDMProgressCell* cell = [tableView makeViewWithIdentifier:column.identifier owner:self];
        if (!cell) {
            cell = [[SDMProgressCell alloc] initWithFrame:NSZeroRect];
            cell.identifier = column.identifier;
        }
        NSString* text = @"—";
        if (progress.state == DownloadState::Completed) {
            text = @"100%";
        } else if (progress.total && *progress.total) {
            text = [NSString stringWithFormat:@"%.0f%%", 100.0 * progress.received / *progress.total];
        } else if (progress.received) {
            text = [self formatBytes:progress.received];
        }
        [cell displayProgress:progress text:text];
        return cell;
    }

    NSTableCellView* cell = [tableView makeViewWithIdentifier:column.identifier owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
        cell.identifier = column.identifier;
        NSTextField* label = [NSTextField labelWithString:@""];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        if (index == 1 || index == 4 || index == 5) {
            label.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
        }
        cell.textField = label;
        [cell addSubview:label];
        NSLayoutXAxisAnchor* labelLeading = cell.leadingAnchor;
        if (index == 0) {
            NSImageView* image = [[NSImageView alloc] init];
            image.translatesAutoresizingMaskIntoConstraints = NO;
            image.contentTintColor = NSColor.secondaryLabelColor;
            cell.imageView = image;
            [cell addSubview:image];
            [NSLayoutConstraint activateConstraints:@[
                [image.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:6],
                [image.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
                [image.widthAnchor constraintEqualToConstant:17],
                [image.heightAnchor constraintEqualToConstant:17],
            ]];
            labelLeading = image.trailingAnchor;
        }
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:labelLeading constant:4],
            [label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
            [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }

    NSArray<NSString*>* values = @[
        item.destination.lastPathComponent,
        progress.total ? [self formatBytes:*progress.total] : @"—",
        @"",
        item.changing ? @"处理中…" : [self textForState:progress.state],
        [self formatRate:progress.bytesPerSecond],
        [self formatTimeRemaining:progress.secondsRemaining],
        item.lastAttempt ? [_attemptFormatter stringFromDate:item.lastAttempt] : @"—",
    ];
    cell.textField.stringValue = values[index];
    if (index == 0) {
        cell.imageView.image = [self iconForFilename:item.destination.lastPathComponent];
    }
    cell.toolTip = index == 0 ? item.destination.path : index == 3 ? item.detail : nil;
    return cell;
}

@end
