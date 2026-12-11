#import "AppController.h"

#import "DownloadTransfer.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>

using swiftdm::DownloadProgress;
using swiftdm::DownloadState;

@interface SDMDownloadRow : NSObject
@property(nonatomic, strong) NSURL* destination;
@property(nonatomic) DownloadProgress progress;
@property(nonatomic, copy) NSString* detail;
@end

@implementation SDMDownloadRow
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

@interface SDMAppController () <NSTableViewDataSource, NSTableViewDelegate, NSToolbarDelegate, NSWindowDelegate,
                              NSUserInterfaceValidations, NSTextFieldDelegate, NSOpenSavePanelDelegate>

- (void)createMainMenu;
- (void)createWindow;
- (void)newDownload:(id)sender;
- (void)paste:(id)sender;
- (void)promptForURL:(NSString*)initialText;
- (void)chooseDestinationForURL:(NSURL*)url;
- (NSString*)suggestedFilenameForURL:(NSURL*)url;
- (void)startDownload:(NSURL*)url destination:(NSURL*)destination;
- (void)updateRow:(SDMDownloadRow*)row withProgress:(DownloadProgress)progress detail:(NSString*)detail;
- (void)cancelDownload:(id)sender;
- (void)showInFinder:(id)sender;
- (SDMDownloadRow*)selectedRow;
- (void)refreshStatus;
- (NSString*)formatBytes:(std::uint64_t)bytes;
- (NSString*)formatRate:(double)bytesPerSecond;
- (NSString*)formatTimeRemaining:(std::optional<double>)seconds;
- (NSString*)textForState:(DownloadState)state;

@end

@implementation SDMAppController {
    NSWindow* _window;
    NSTableView* _table;
    NSTextField* _status;
    NSTextField* _emptyMessage;
    NSToolbarItem* _newItem;
    NSToolbarItem* _cancelItem;
    NSToolbarItem* _finderItem;
    NSTextField* _urlField;
    NSButton* _continueButton;
    NSMutableArray<SDMDownloadRow*>* _rows;
    SDMDownloadRow* _activeRow;
    SDMDownloadTransfer* _transfer;
    BOOL _cancelRequested;
    BOOL _waitingToQuit;
}

- (void)createMainMenu {
    NSMenu* menu = [[NSMenu alloc] init];
    NSMenuItem* appSlot = [[NSMenuItem alloc] init];
    [menu addItem:appSlot];
    NSMenu* appMenu = [[NSMenu alloc] initWithTitle:@"SwiftDM"];
    [appMenu addItemWithTitle:@"关于 SwiftDM" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"隐藏 SwiftDM" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu addItemWithTitle:@"退出 SwiftDM" action:@selector(terminate:) keyEquivalent:@"q"];
    appSlot.submenu = appMenu;

    NSMenuItem* fileSlot = [[NSMenuItem alloc] init];
    [menu addItem:fileSlot];
    NSMenu* fileMenu = [[NSMenu alloc] initWithTitle:@"文件"];
    [fileMenu addItemWithTitle:@"新建下载…" action:@selector(newDownload:) keyEquivalent:@"n"].target = self;
    [fileMenu addItemWithTitle:@"取消下载" action:@selector(cancelDownload:) keyEquivalent:@""].target = self;
    [fileMenu addItemWithTitle:@"在 Finder 中显示" action:@selector(showInFinder:) keyEquivalent:@""].target = self;
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    fileSlot.submenu = fileMenu;

    NSMenuItem* editSlot = [[NSMenuItem alloc] init];
    [menu addItem:editSlot];
    NSMenu* editMenu = [[NSMenu alloc] initWithTitle:@"编辑"];
    [editMenu addItemWithTitle:@"剪切" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"粘贴" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"];
    editSlot.submenu = editMenu;
    NSApp.mainMenu = menu;
}

- (void)createWindow {
    const NSWindowStyleMask style =
        NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 445)
                                          styleMask:style
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"SwiftDM";
    _window.minSize = NSMakeSize(665, 300);
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    [_window center];

    NSToolbar* toolbar = [[NSToolbar alloc] initWithIdentifier:@"SwiftDM"];
    toolbar.delegate = self;
    toolbar.displayMode = NSToolbarDisplayModeIconAndLabel;
    _window.toolbar = toolbar;
    if (@available(macOS 11.0, *)) {
        _window.toolbarStyle = NSWindowToolbarStyleExpanded;
    }

    NSView* content = _window.contentView;
    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.hasVerticalScroller = YES;
    _table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _table.delegate = self;
    _table.dataSource = self;
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.allowsColumnReordering = NO;
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    _table.rowHeight = 29;
    [_table setAccessibilityLabel:@"下载任务"];

    const std::array<NSString*, 6> titles = {@"文件名", @"大小", @"进度", @"速度", @"剩余时间", @"状态"};
    const std::array<CGFloat, 6> widths = {239, 85, 140, 96, 88, 105};
    for (std::size_t index = 0; index < titles.size(); ++index) {
        NSTableColumn* column =
            [[NSTableColumn alloc] initWithIdentifier:[NSString stringWithFormat:@"%zu", index]];
        column.title = titles[index];
        column.width = widths[index];
        column.minWidth = index == 0 ? 100 : 65;
        column.resizingMask = NSTableColumnUserResizingMask;
        if (index == 0) {
            column.resizingMask |= NSTableColumnAutoresizingMask;
        }
        [_table addTableColumn:column];
    }
    scroll.documentView = _table;
    [content addSubview:scroll];

    _emptyMessage = [NSTextField labelWithString:@"按 ⌘N 新建下载"];
    _emptyMessage.textColor = NSColor.secondaryLabelColor;
    _emptyMessage.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:_emptyMessage];

    NSBox* divider = [[NSBox alloc] initWithFrame:NSZeroRect];
    divider.boxType = NSBoxSeparator;
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:divider];

    _status = [NSTextField labelWithString:@""];
    _status.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _status.textColor = NSColor.secondaryLabelColor;
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    _status.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:_status];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:content.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:divider.topAnchor],
        [_emptyMessage.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
        [_emptyMessage.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
        [divider.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [divider.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [_status.topAnchor constraintEqualToAnchor:divider.bottomAnchor constant:7],
        [_status.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [_status.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [_status.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-7],
    ]];
    [self refreshStatus];
    [_window makeFirstResponder:_table];
}

- (void)newDownload:(id)sender {
    [self promptForURL:@""];
}

- (void)paste:(id)sender {
    NSString* pasted = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    [self promptForURL:pasted ?: @""];
}

- (void)promptForURL:(NSString*)initialText {
    if (_transfer || _window.attachedSheet) {
        return;
    }
    [_window makeKeyAndOrderFront:nil];
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = @"新建下载";
    [alert addButtonWithTitle:@"选择保存位置…"];
    [alert addButtonWithTitle:@"取消"];
    _urlField = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 390, 24)];
    _urlField.delegate = self;
    _urlField.placeholderString = @"https://example.com/file";
    _urlField.stringValue = initialText;
    [_urlField setAccessibilityLabel:@"下载链接"];
    alert.accessoryView = _urlField;
    _continueButton = alert.buttons.firstObject;
    NSString* trimmed = [initialText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _continueButton.enabled = [SDMDownloadTransfer isDownloadURL:[NSURL URLWithString:trimmed]];
    alert.window.initialFirstResponder = _urlField;

    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      NSString* text = [self->_urlField.stringValue
          stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      self->_urlField = nil;
      self->_continueButton = nil;
      NSURL* url = [NSURL URLWithString:text];
      if (response == NSAlertFirstButtonReturn && [SDMDownloadTransfer isDownloadURL:url]) {
          [self chooseDestinationForURL:url];
      }
    }];
}

- (void)chooseDestinationForURL:(NSURL*)url {
    NSSavePanel* panel = [NSSavePanel savePanel];
    panel.delegate = self;
    panel.title = @"选择保存位置";
    panel.prompt = @"下载";
    panel.nameFieldStringValue = [self suggestedFilenameForURL:url];
    panel.canCreateDirectories = YES;
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
      if (response == NSModalResponseOK && panel.URL) {
          [self startDownload:url destination:panel.URL];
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

- (void)startDownload:(NSURL*)url destination:(NSURL*)destination {
    SDMDownloadRow* row = [[SDMDownloadRow alloc] init];
    row.destination = destination;
    row.progress = {DownloadState::Connecting, 0, std::nullopt, 0, std::nullopt};
    _activeRow = row;
    [_rows addObject:row];
    const auto rowIndex = _rows.count - 1;
    [_table insertRowsAtIndexes:[NSIndexSet indexSetWithIndex:rowIndex] withAnimation:NSTableViewAnimationEffectNone];
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:rowIndex] byExtendingSelection:NO];
    [_table scrollRowToVisible:rowIndex];
    _emptyMessage.hidden = YES;

    __weak SDMAppController* controller = self;
    _transfer = [[SDMDownloadTransfer alloc] initWithURL:url
                                           destination:destination
                                              observer:^(DownloadProgress progress, NSString* detail) {
                                                [controller updateRow:row withProgress:progress detail:detail];
                                              }];
    [self refreshStatus];
    [_transfer start];
}

- (void)updateRow:(SDMDownloadRow*)row withProgress:(DownloadProgress)progress detail:(NSString*)detail {
    row.progress = progress;
    row.detail = detail;
    const BOOL active = progress.state == DownloadState::Connecting || progress.state == DownloadState::Downloading;
    if (!active) {
        _activeRow = nil;
        _transfer = nil;
        _cancelRequested = NO;
        if (_waitingToQuit) {
            [NSApp replyToApplicationShouldTerminate:YES];
            return;
        }
    }
    if (!_window.miniaturized && _window.visible) {
        const auto rowIndex = [_rows indexOfObjectIdenticalTo:row];
        if (NSLocationInRange(rowIndex, [_table rowsInRect:_table.visibleRect])) {
            const auto columns = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, _table.numberOfColumns - 1)];
            [_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:rowIndex] columnIndexes:columns];
        }
        [self refreshStatus];
    }
}

- (void)cancelDownload:(id)sender {
    if (_transfer && !_cancelRequested) {
        _cancelRequested = YES;
        [self refreshStatus];
        [_transfer cancel];
    }
}

- (void)showInFinder:(id)sender {
    SDMDownloadRow* row = [self selectedRow];
    if (!row) {
        return;
    }
    if (row.progress.state == DownloadState::Completed) {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ row.destination ]];
    } else {
        [NSWorkspace.sharedWorkspace openURL:row.destination.URLByDeletingLastPathComponent];
    }
}

- (SDMDownloadRow*)selectedRow {
    const auto index = _table ? _table.selectedRow : -1;
    return index >= 0 && static_cast<NSUInteger>(index) < _rows.count ? _rows[index] : nil;
}

- (void)refreshStatus {
    SDMDownloadRow* row = [self selectedRow];
    _newItem.enabled = [self validateUserInterfaceItem:_newItem];
    _cancelItem.enabled = [self validateUserInterfaceItem:_cancelItem];
    _finderItem.enabled = [self validateUserInterfaceItem:_finderItem];

    const NSUInteger count = _transfer ? 1 : 0;
    NSString* speed = [self formatRate:_activeRow ? _activeRow.progress.bytesPerSecond : 0];
    NSString* detail = _cancelRequested ? @"正在取消…" : row.detail;
    _status.stringValue = detail.length > 0
                              ? [NSString stringWithFormat:@"%lu 个活动任务  ·  %@  ·  %@", count, speed, detail]
                              : [NSString stringWithFormat:@"%lu 个活动任务  ·  %@", count, speed];
    _status.toolTip = detail;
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
            return @"就绪";
        case DownloadState::Connecting:
            return @"连接中";
        case DownloadState::Downloading:
            return @"下载中";
        case DownloadState::Completed:
            return @"已完成";
        case DownloadState::Failed:
            return @"失败";
        case DownloadState::Cancelled:
            return @"已取消";
    }
    return @"—";
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    _rows = [NSMutableArray array];
    [self createMainMenu];
    [self createWindow];
    [_window makeKeyAndOrderFront:nil];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication*)application hasVisibleWindows:(BOOL)hasVisibleWindows {
    [_window makeKeyAndOrderFront:nil];
    [_table reloadData];
    [self refreshStatus];
    return YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)application {
    if (!_transfer) {
        return NSTerminateNow;
    }
    _waitingToQuit = YES;
    [self cancelDownload:nil];
    return NSTerminateLater;
}

- (void)windowDidDeminiaturize:(NSNotification*)notification {
    [_table reloadData];
    [self refreshStatus];
}

- (NSArray<NSToolbarItemIdentifier>*)toolbarAllowedItemIdentifiers:(NSToolbar*)toolbar {
    return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (NSArray<NSToolbarItemIdentifier>*)toolbarDefaultItemIdentifiers:(NSToolbar*)toolbar {
    return @[ @"New", @"Cancel", @"Finder" ];
}

- (NSToolbarItem*)toolbar:(NSToolbar*)toolbar
    itemForItemIdentifier:(NSToolbarItemIdentifier)identifier
willBeInsertedIntoToolbar:(BOOL)flag {
    NSToolbarItem* item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
    NSString* symbol;
    if ([identifier isEqualToString:@"New"]) {
        item.label = @"新建";
        item.toolTip = @"新建下载（⌘N）";
        item.action = @selector(newDownload:);
        symbol = @"plus";
        _newItem = item;
    } else if ([identifier isEqualToString:@"Cancel"]) {
        item.label = @"取消";
        item.toolTip = @"取消所选下载";
        item.action = @selector(cancelDownload:);
        symbol = @"xmark";
        _cancelItem = item;
    } else {
        item.label = @"打开目录";
        item.toolTip = @"在 Finder 中显示保存位置";
        item.action = @selector(showInFinder:);
        symbol = @"folder";
        _finderItem = item;
    }
    item.target = self;
    if (@available(macOS 11.0, *)) {
        item.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:item.label];
    }
    return item;
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    const SEL action = item.action;
    if (action == @selector(newDownload:) || action == @selector(paste:)) {
        return !_transfer && !_window.attachedSheet;
    }
    if (action == @selector(cancelDownload:)) {
        return _transfer && !_cancelRequested && [self selectedRow] == _activeRow;
    }
    if (action == @selector(showInFinder:)) {
        return [self selectedRow] != nil;
    }
    return YES;
}

- (void)controlTextDidChange:(NSNotification*)notification {
    NSString* text = [_urlField.stringValue
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _continueButton.enabled = [SDMDownloadTransfer isDownloadURL:[NSURL URLWithString:text]];
}

- (BOOL)panel:(id)sender validateURL:(NSURL*)url error:(NSError**)error {
    if ([NSFileManager.defaultManager fileExistsAtPath:url.path]) {
        if (error) {
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileWriteFileExistsError
                                     userInfo:@{NSLocalizedDescriptionKey: @"此位置已有同名文件，请使用其他文件名。"}];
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

- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)column row:(NSInteger)index {
    SDMDownloadRow* row = _rows[index];
    const auto progress = row.progress;
    NSString* identifier = column.identifier;
    const auto columnIndex = identifier.integerValue;
    if (columnIndex == 2) {
        SDMProgressCell* cell = [tableView makeViewWithIdentifier:identifier owner:self];
        if (!cell) {
            cell = [[SDMProgressCell alloc] initWithFrame:NSZeroRect];
            cell.identifier = identifier;
        }
        NSString* text;
        if (progress.total) {
            const double ratio = *progress.total > 0 ? static_cast<double>(progress.received) / *progress.total
                                                     : (progress.state == DownloadState::Completed ? 1 : 0);
            text = [NSString stringWithFormat:@"%.0f%%", ratio * 100];
        } else {
            text = [self formatBytes:progress.received];
        }
        [cell displayProgress:progress text:text];
        return cell;
    }

    NSTableCellView* cell = [tableView makeViewWithIdentifier:identifier owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
        cell.identifier = identifier;
        NSTextField* label = [NSTextField labelWithString:@""];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        if (columnIndex >= 1 && columnIndex <= 4) {
            label.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
        }
        [cell addSubview:label];
        cell.textField = label;
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
            [label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
            [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    NSString* value;
    switch (columnIndex) {
        case 0:
            value = row.destination.lastPathComponent;
            break;
        case 1:
            value = progress.total ? [self formatBytes:*progress.total] : @"—";
            break;
        case 3:
            value = [self formatRate:progress.bytesPerSecond];
            break;
        case 4:
            value = [self formatTimeRemaining:progress.secondsRemaining];
            break;
        default:
            value = [self textForState:progress.state];
            break;
    }
    cell.textField.stringValue = value;
    cell.toolTip = columnIndex == 5 && row.detail ? row.detail : value;
    return cell;
}

@end
