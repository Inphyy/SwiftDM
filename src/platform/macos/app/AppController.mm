#import "AppController.h"

#import "DownloadQueue.h"
#import "DownloadTransfer.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>

using swiftdm::DownloadProgress;
using swiftdm::DownloadState;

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

typedef NS_ENUM(NSInteger, SDMFilter) {
    SDMFilterAll,
    SDMFilterIncomplete,
    SDMFilterComplete,
};

@interface SDMAppController () <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate,
                              NSUserInterfaceValidations, NSTextFieldDelegate, NSOpenSavePanelDelegate>

- (NSString*)applicationDisplayName;
- (void)createMainMenu;
- (void)createWindow;
- (NSView*)createToolbar;
- (NSButton*)toolbarButton:(NSString*)title icon:(NSString*)icon action:(SEL)action hint:(NSString*)hint;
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
- (void)chooseDestinationForURL:(NSURL*)url hash:(NSString*)hash;
- (NSString*)suggestedFilenameForURL:(NSURL*)url;
- (void)pauseDownload:(id)sender;
- (void)resumeDownload:(id)sender;
- (void)cancelDownload:(id)sender;
- (void)removeRecord:(id)sender;
- (void)showInFinder:(id)sender;
- (void)openFile:(id)sender;
- (void)showSettings:(id)sender;
- (void)chooseSettingsDirectory:(id)sender;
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
    NSTableView* _table;
    NSTextField* _status;
    NSTextField* _totalSpeed;
    NSTextField* _emptyMessage;
    NSArray<NSButton*>* _filterButtons;
    NSArray<NSButton*>* _toolbarButtons;
    NSTextField* _urlField;
    NSTextField* _hashField;
    NSButton* _continueButton;
    NSAlert* _settingsAlert;
    NSTextField* _settingsPath;
    NSURL* _settingsDirectory;
    SDMDownloadQueue* _queue;
    NSArray<SDMDownloadItem*>* _rows;
    NSDateFormatter* _attemptFormatter;
    SDMFilter _filter;
    BOOL _waitingToQuit;
}

- (NSString*)applicationDisplayName {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: @"Swift Download Manager";
}

- (void)createMainMenu {
    NSString* name = [self applicationDisplayName];
    NSMenu* main = [[NSMenu alloc] init];
    NSMenu* app = [[NSMenu alloc] initWithTitle:name];
    [main addItemWithTitle:name action:nil keyEquivalent:@""].submenu = app;
    [app addItemWithTitle:[@"关于 " stringByAppendingString:name]
                   action:@selector(showAbout:) keyEquivalent:@""].target = self;
    [app addItemWithTitle:@"设置…" action:@selector(showSettings:) keyEquivalent:@","].target = self;
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:[@"隐藏 " stringByAppendingString:name] action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:[@"完全退出 " stringByAppendingString:name]
                   action:@selector(quit:) keyEquivalent:@"q"].target = self;

    NSMenu* downloads = [[NSMenu alloc] initWithTitle:@"下载"];
    [main addItemWithTitle:downloads.title action:nil keyEquivalent:@""].submenu = downloads;
    [downloads addItemWithTitle:@"新建下载…" action:@selector(newDownload:) keyEquivalent:@"n"].target = self;
    [downloads addItemWithTitle:@"暂停" action:@selector(pauseDownload:) keyEquivalent:@""].target = self;
    [downloads addItemWithTitle:@"继续或重试" action:@selector(resumeDownload:) keyEquivalent:@""].target = self;
    [downloads addItemWithTitle:@"取消…" action:@selector(cancelDownload:) keyEquivalent:@""].target = self;
    [downloads addItem:NSMenuItem.separatorItem];
    [downloads addItemWithTitle:@"打开文件" action:@selector(openFile:) keyEquivalent:@""].target = self;
    [downloads addItemWithTitle:@"打开目录" action:@selector(showInFinder:) keyEquivalent:@""].target = self;
    [downloads addItemWithTitle:@"移除记录…" action:@selector(removeRecord:) keyEquivalent:@""].target = self;
    [downloads addItem:NSMenuItem.separatorItem];
    [downloads addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu* edit = [[NSMenu alloc] initWithTitle:@"编辑"];
    [main addItemWithTitle:edit.title action:nil keyEquivalent:@""].submenu = edit;
    [edit addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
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
        [toolbar.heightAnchor constraintEqualToConstant:68],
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

- (NSView*)createToolbar {
    NSButton* browser = [self toolbarButton:@"浏览器" icon:@"browser" action:nil hint:@"浏览器接管将在后续版本提供"];
    browser.enabled = NO;
    _toolbarButtons = @[
        [self toolbarButton:@"新建下载" icon:@"new-download" action:@selector(newDownload:) hint:@"新建下载（⌘N）"],
        [self toolbarButton:@"暂停" icon:@"pause" action:@selector(pauseDownload:) hint:@"暂停所选下载"],
        [self toolbarButton:@"继续" icon:@"resume" action:@selector(resumeDownload:) hint:@"继续或重试所选下载"],
        [self toolbarButton:@"取消" icon:@"cancel" action:@selector(cancelDownload:) hint:@"取消所选下载"],
        [self toolbarButton:@"打开目录" icon:@"open-folder" action:@selector(showInFinder:) hint:@"在 Finder 中显示保存位置"],
        [self toolbarButton:@"移除记录" icon:@"remove-record" action:@selector(removeRecord:) hint:@"移除所选下载记录"],
        [self toolbarButton:@"设置" icon:@"settings" action:@selector(showSettings:) hint:@"下载设置（⌘,）"],
        browser,
        [self toolbarButton:@"关于" icon:@"about" action:@selector(showAbout:) hint:@"关于 Swift Download Manager"],
        [self toolbarButton:@"完全退出" icon:@"quit" action:@selector(quit:) hint:@"关闭 Swift Download Manager（⌘Q）"],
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

- (NSButton*)toolbarButton:(NSString*)title icon:(NSString*)icon action:(SEL)action hint:(NSString*)hint {
    NSButton* button = [NSButton buttonWithTitle:title target:action ? self : nil action:action];
    NSURL* artwork = [NSBundle.mainBundle URLForResource:icon withExtension:@"png" subdirectory:@"Toolbar"];
    if (artwork) {
        NSImage* image = [[NSImage alloc] initWithContentsOfURL:artwork];
        image.size = NSMakeSize(34, 34);
        button.image = image;
    }
    button.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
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
    _table = [[NSTableView alloc] init];
    _table.delegate = self;
    _table.dataSource = self;
    _table.target = self;
    _table.doubleAction = @selector(openFile:);
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.allowsColumnReordering = NO;
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    _table.rowHeight = 31;
    [_table setAccessibilityLabel:@"下载任务"];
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
    [_window makeKeyAndOrderFront:nil];
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"新建下载";
    _continueButton = [alert addButtonWithTitle:@"选择保存位置…"];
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
          [self chooseDestinationForURL:url hash:hash.length ? hash : nil];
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

- (void)chooseDestinationForURL:(NSURL*)url hash:(NSString*)hash {
    NSSavePanel* panel = [NSSavePanel savePanel];
    panel.delegate = self;
    panel.title = @"选择保存位置";
    panel.prompt = @"下载";
    panel.nameFieldStringValue = [self suggestedFilenameForURL:url];
    panel.directoryURL = _queue.saveDirectory;
    panel.canCreateDirectories = YES;
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response != NSModalResponseOK || !panel.URL) {
          return;
      }
      SDMDownloadItem* item = [self->_queue addSource:url destination:panel.URL expectedSHA256:hash];
      if (!item) {
          [self showError:self->_queue.lastError ?: @"无法新建下载。"];
          return;
      }
      if (self->_filter == SDMFilterComplete) {
          self->_filter = SDMFilterAll;
      }
      [self reloadRowsSelecting:item];
      if (self->_table.selectedRow >= 0) {
          [self->_table scrollRowToVisible:self->_table.selectedRow];
      }
    }];
}

- (NSString*)suggestedFilenameForURL:(NSURL*)url {
    NSString* path = url.path;
    if (path.length == 0 || [path hasSuffix:@"/"]) {
        return @"download";
    }
    NSMutableCharacterSet* invalid = [NSCharacterSet.controlCharacterSet mutableCopy];
    [invalid addCharactersInString:@"/:\\"];
    NSString* name = [[url.lastPathComponent componentsSeparatedByCharactersInSet:invalid] componentsJoinedByString:@"_"];
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@". "]];
    constexpr auto suggestedNameLimit = 180;
    if ([name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > suggestedNameLimit) {
        NSMutableString* shortened = [NSMutableString string];
        [name enumerateSubstringsInRange:NSMakeRange(0, name.length)
                                options:NSStringEnumerationByComposedCharacterSequences
                             usingBlock:^(NSString* part, NSRange range, NSRange enclosing, BOOL* stop) {
                               if ([shortened lengthOfBytesUsingEncoding:NSUTF8StringEncoding] +
                                       [part lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > suggestedNameLimit) {
                                   *stop = YES;
                               } else {
                                   [shortened appendString:part];
                               }
                             }];
        name = shortened;
    }
    return name.length > 0 ? name : @"download";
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
    if (_window.attachedSheet || _waitingToQuit) {
        return;
    }
    _settingsAlert = [[NSAlert alloc] init];
    _settingsAlert.messageText = @"下载设置";
    [_settingsAlert addButtonWithTitle:@"保存"];
    [_settingsAlert addButtonWithTitle:@"取消"];
    _settingsDirectory = _queue.saveDirectory;
    NSView* fields = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 390, 101)];
    NSTextField* directoryLabel = [NSTextField labelWithString:@"默认保存目录"];
    directoryLabel.frame = NSMakeRect(0, 79, 380, 18);
    [fields addSubview:directoryLabel];
    _settingsPath = [NSTextField labelWithString:_settingsDirectory.path];
    _settingsPath.frame = NSMakeRect(0, 56, 306, 18);
    _settingsPath.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _settingsPath.toolTip = _settingsDirectory.path;
    [fields addSubview:_settingsPath];
    NSButton* choose = [NSButton buttonWithTitle:@"选取…" target:self action:@selector(chooseSettingsDirectory:)];
    choose.frame = NSMakeRect(309, 51, 80, 28);
    [fields addSubview:choose];

    NSArray<NSString*>* labels = @[ @"同时下载任务", @"自动重试次数" ];
    NSMutableArray<NSPopUpButton*>* choices = [NSMutableArray array];
    for (NSUInteger row = 0; row < labels.count; ++row) {
        CGFloat y = 27 - 27 * row;
        NSTextField* label = [NSTextField labelWithString:labels[row]];
        label.frame = NSMakeRect(0, y + 2, 145, 18);
        [fields addSubview:label];
        NSPopUpButton* choice = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(146, y, 85, 24) pullsDown:NO];
        [choice setAccessibilityLabel:labels[row]];
        NSUInteger begin = row == 0 ? 1 : 0;
        NSUInteger end = row == 0 ? 8 : 5;
        for (NSUInteger value = begin; value <= end; ++value) {
            [choice addItemWithTitle:[NSString stringWithFormat:@"%lu", value]];
        }
        [choice selectItemAtIndex:row == 0 ? _queue.parallelDownloads - 1 : _queue.automaticRetries];
        [choices addObject:choice];
        [fields addSubview:choice];
    }

    _settingsAlert.accessoryView = fields;
    [_settingsAlert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response == NSAlertFirstButtonReturn) {
          [self->_queue applySaveDirectory:self->_settingsDirectory
                         parallelDownloads:choices[0].indexOfSelectedItem + 1
                                   retries:choices[1].indexOfSelectedItem];
      }
      self->_settingsDirectory = nil;
      self->_settingsAlert = nil;
      self->_settingsPath = nil;
    }];
}

- (void)chooseSettingsDirectory:(id)sender {
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.directoryURL = _settingsDirectory;
    panel.prompt = @"选取";
    [panel beginSheetModalForWindow:_settingsAlert.window completionHandler:^(NSModalResponse response) {
      if (response == NSModalResponseOK && panel.URL) {
          self->_settingsDirectory = panel.URL;
          self->_settingsPath.stringValue = panel.URL.path;
          self->_settingsPath.toolTip = panel.URL.path;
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
    _attemptFormatter = [[NSDateFormatter alloc] init];
    _attemptFormatter.dateStyle = NSDateFormatterShortStyle;
    _attemptFormatter.timeStyle = NSDateFormatterShortStyle;
    [self createMainMenu];
    [self createWindow];
    __weak SDMAppController* controller = self;
    _queue.observer = ^(SDMDownloadItem* item, BOOL reload) {
      [controller queueChanged:item reload:reload];
    };
    [self reloadRowsSelecting:nil];
    [_window makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication*)application hasVisibleWindows:(BOOL)hasVisibleWindows {
    [_window makeKeyAndOrderFront:nil];
    [self reloadRowsSelecting:[self selectedItem]];
    return YES;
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
    [_window makeKeyAndOrderFront:nil];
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

- (BOOL)panel:(id)sender validateURL:(NSURL*)url error:(NSError**)error {
    BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:url.path];
    BOOL pending = [_queue containsPendingDestination:url];
    if (exists || pending) {
        if (error) {
            NSString* message = exists ? @"此位置已有同名文件，请使用其他文件名。"
                                       : @"已有下载任务使用此保存位置，请使用其他文件名。";
            *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteFileExistsError
                                     userInfo:@{NSLocalizedDescriptionKey: message}];
        }
        return NO;
    }
    return YES;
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
