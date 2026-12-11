#import "DownloadSettingsPanel.h"

#import "DownloadQueue.h"

#import <ServiceManagement/ServiceManagement.h>

@interface SDMDownloadSettingsPanel ()
- (NSView*)generalView;
- (NSView*)proxyView;
- (void)addLabel:(NSString*)label at:(CGFloat)y to:(NSView*)view;
- (NSTextField*)addField:(NSString*)label at:(CGFloat)y width:(CGFloat)width to:(NSView*)view;
- (NSPopUpButton*)addChoices:(NSArray<NSString*>*)titles label:(NSString*)label at:(CGFloat)y to:(NSView*)view;
- (NSButton*)addCheck:(NSString*)title on:(BOOL)on at:(CGFloat)y to:(NSView*)view;
- (void)chooseDirectory:(id)sender;
- (void)resetAgent:(id)sender;
- (void)updateProxyFields:(id)sender;
- (std::optional<NSUInteger>)numberIn:(NSTextField*)field maximum:(NSUInteger)maximum;
- (void)showValidation:(NSString*)message;
- (void)save:(id)sender;
- (void)closeSheet:(id)sender;
@end

@implementation SDMDownloadSettingsPanel {
    SDMDownloadQueue* _queue;
    SDMDownloadSettings* _draft;
    NSURL* _directory;
    __weak NSWindow* _owner;
    NSTextField* _directoryLabel;
    NSPopUpButton* _mode;
    NSPopUpButton* _connections;
    NSPopUpButton* _parallel;
    NSPopUpButton* _retries;
    NSTextField* _taskRate;
    NSTextField* _globalRate;
    NSTextField* _agent;
    NSButton* _categories;
    NSButton* _completion;
    NSButton* _login;
    NSPopUpButton* _proxyMode;
    NSTextField* _host;
    NSTextField* _port;
    NSTextField* _user;
    NSSecureTextField* _password;
    NSButton* _clearPassword;
}

- (instancetype)initWithQueue:(SDMDownloadQueue*)queue {
    NSPanel* sheet = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 558, 500)
                                              styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
    self = [super initWithWindow:sheet];
    if (!self) return nil;
    _queue = queue;
    _draft = [_queue editableSettings];
    _directory = _queue.saveDirectory;
    sheet.title = @"下载设置";
    NSTabView* tabs = [[NSTabView alloc] initWithFrame:NSMakeRect(16, 62, 526, 420)];
    NSTabViewItem* general = [[NSTabViewItem alloc] initWithIdentifier:@"general"];
    general.label = @"下载";
    general.view = [self generalView];
    [tabs addTabViewItem:general];
    NSTabViewItem* proxy = [[NSTabViewItem alloc] initWithIdentifier:@"proxy"];
    proxy.label = @"代理";
    proxy.view = [self proxyView];
    [tabs addTabViewItem:proxy];
    [sheet.contentView addSubview:tabs];

    NSButton* cancel = [NSButton buttonWithTitle:@"取消" target:self action:@selector(closeSheet:)];
    cancel.frame = NSMakeRect(352, 17, 86, 32);
    cancel.keyEquivalent = @"\e";
    [sheet.contentView addSubview:cancel];
    NSButton* save = [NSButton buttonWithTitle:@"保存" target:self action:@selector(save:)];
    save.frame = NSMakeRect(444, 17, 88, 32);
    save.keyEquivalent = @"\r";
    [sheet.contentView addSubview:save];
    return self;
}

- (void)presentForWindow:(NSWindow*)window {
    if (window.attachedSheet) return;
    _owner = window;
    [window beginSheet:self.window completionHandler:nil];
}

- (NSView*)generalView {
    NSView* view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 498, 380)];
    _mode = [self addChoices:@[@"单路", @"固定并发", @"自适应"] label:@"单文件下载模式" at:348 to:view];
    [_mode selectItemAtIndex:static_cast<NSInteger>(_draft.segmentation)];
    NSMutableArray<NSString*>* connections = [NSMutableArray array];
    for (NSUInteger value = 1; value <= 32; ++value) {
        [connections addObject:[NSString stringWithFormat:@"%lu", value]];
    }
    _connections = [self addChoices:connections label:@"单文件连接上限" at:316 to:view];
    [_connections selectItemAtIndex:_draft.maximumConnections - 1];
    _parallel = [self addChoices:[connections subarrayWithRange:NSMakeRange(0, 8)]
                           label:@"同时下载任务" at:284 to:view];
    [_parallel selectItemAtIndex:_queue.parallelDownloads - 1];
    _retries = [self addChoices:@[@"0", @"1", @"2", @"3", @"4", @"5"] label:@"自动重试次数" at:252 to:view];
    [_retries selectItemAtIndex:_queue.automaticRetries];
    _taskRate = [self addField:@"单任务限速（KB/s）" at:220 width:96 to:view];
    _taskRate.integerValue = _draft.perDownloadKBps;
    _globalRate = [self addField:@"全局限速（KB/s）" at:188 width:96 to:view];
    _globalRate.integerValue = _draft.globalKBps;
    NSTextField* unlimited = [NSTextField labelWithString:@"0 或留空为不限速"];
    unlimited.textColor = NSColor.secondaryLabelColor;
    unlimited.frame = NSMakeRect(274, 188, 172, 20);
    [view addSubview:unlimited];
    _agent = [self addField:@"默认 User-Agent" at:151 width:240 to:view];
    _agent.stringValue = _draft.userAgent;
    _agent.placeholderString = @"使用系统默认值";
    NSButton* reset = [NSButton buttonWithTitle:@"重置" target:self action:@selector(resetAgent:)];
    reset.frame = NSMakeRect(416, 146, 62, 30);
    [view addSubview:reset];

    [self addLabel:@"下载目录" at:117 to:view];
    _directoryLabel = [NSTextField labelWithString:_directory.path ?: @""];
    _directoryLabel.toolTip = _directory.path;
    _directoryLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _directoryLabel.frame = NSMakeRect(165, 117, 246, 20);
    [view addSubview:_directoryLabel];
    NSButton* choose = [NSButton buttonWithTitle:@"选取…" target:self action:@selector(chooseDirectory:)];
    choose.frame = NSMakeRect(415, 110, 66, 31);
    [view addSubview:choose];

    _categories = [self addCheck:@"按文件类型创建分类目录" on:_draft.categoryFolders at:83 to:view];
    _completion = [self addCheck:@"下载完成时显示提示" on:_draft.showCompletion at:54 to:view];
    _login = [self addCheck:@"登录 macOS 时启动" on:NO at:25 to:view];
    if (@available(macOS 13.0, *)) {
        const auto status = SMAppService.mainAppService.status;
        _login.state = (status == SMAppServiceStatusEnabled || status == SMAppServiceStatusRequiresApproval)
            ? NSControlStateValueOn : NSControlStateValueOff;
    } else {
        _login.enabled = NO;
        _login.toolTip = @"需要 macOS 13 或更新版本";
    }
    return view;
}

- (NSView*)proxyView {
    NSView* view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 498, 380)];
    _proxyMode = [self addChoices:@[@"跟随系统", @"直接连接", @"HTTP 代理", @"SOCKS5 代理"]
                           label:@"连接方式" at:348 to:view];
    [_proxyMode selectItemAtIndex:_draft.proxyMode];
    _proxyMode.target = self;
    _proxyMode.action = @selector(updateProxyFields:);
    _host = [self addField:@"代理服务器" at:307 width:270 to:view];
    _host.placeholderString = @"主机名或 IP 地址";
    _host.stringValue = _draft.proxyHost;
    _port = [self addField:@"端口" at:268 width:96 to:view];
    _port.stringValue = _draft.proxyPort ? [NSString stringWithFormat:@"%lu", _draft.proxyPort] : @"";
    _user = [self addField:@"用户名（可选）" at:229 width:270 to:view];
    _user.stringValue = _draft.proxyUser;
    [self addLabel:@"密码" at:190 to:view];
    _password = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(165, 190, 270, 23)];
    _password.placeholderString = @"留空保留已保存的密码";
    [_password setAccessibilityLabel:@"代理密码"];
    [view addSubview:_password];
    _clearPassword = [self addCheck:@"清除这个代理保存的密码" on:NO at:148 to:view];
    [self updateProxyFields:nil];
    return view;
}

- (void)addLabel:(NSString*)label at:(CGFloat)y to:(NSView*)view {
    NSTextField* text = [NSTextField labelWithString:label];
    text.frame = NSMakeRect(22, y + 2, 138, 20);
    [view addSubview:text];
}

- (NSTextField*)addField:(NSString*)label at:(CGFloat)y width:(CGFloat)width to:(NSView*)view {
    [self addLabel:label at:y to:view];
    NSTextField* field = [[NSTextField alloc] initWithFrame:NSMakeRect(165, y, width, 23)];
    [field setAccessibilityLabel:label];
    [view addSubview:field];
    return field;
}

- (NSPopUpButton*)addChoices:(NSArray<NSString*>*)titles label:(NSString*)label at:(CGFloat)y to:(NSView*)view {
    [self addLabel:label at:y to:view];
    NSPopUpButton* popup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(165, y - 3, 146, 26) pullsDown:NO];
    [popup addItemsWithTitles:titles];
    [popup setAccessibilityLabel:label];
    [view addSubview:popup];
    return popup;
}

- (NSButton*)addCheck:(NSString*)title on:(BOOL)on at:(CGFloat)y to:(NSView*)view {
    NSButton* box = [NSButton checkboxWithTitle:title target:nil action:nil];
    box.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    box.frame = NSMakeRect(22, y, 410, 22);
    [view addSubview:box];
    return box;
}

- (void)chooseDirectory:(id)sender {
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.directoryURL = _directory;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
      if (response == NSModalResponseOK && panel.URL) {
          self->_directory = panel.URL;
          self->_directoryLabel.stringValue = panel.URL.path;
          self->_directoryLabel.toolTip = panel.URL.path;
      }
    }];
}

- (void)resetAgent:(id)sender {
    _agent.stringValue = @"";
}

- (void)updateProxyFields:(id)sender {
    const BOOL manual = _proxyMode.indexOfSelectedItem >= SDMProxyHTTP;
    for (NSControl* field in @[_host, _port, _user, _password, _clearPassword]) field.enabled = manual;
}

- (std::optional<NSUInteger>)numberIn:(NSTextField*)field maximum:(NSUInteger)maximum {
    NSString* value = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!value.length) return 0;
    if ([value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location
        != NSNotFound || value.length > 9 || static_cast<NSUInteger>(value.integerValue) > maximum) return std::nullopt;
    return static_cast<NSUInteger>(value.integerValue);
}

- (void)showValidation:(NSString*)message {
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = message;
    [alert addButtonWithTitle:@"好"];
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}

- (void)save:(id)sender {
    const auto taskRate = [self numberIn:_taskRate maximum:10000000];
    const auto globalRate = [self numberIn:_globalRate maximum:10000000];
    const auto port = [self numberIn:_port maximum:65535];
    if (!taskRate || !globalRate) {
        [self showValidation:@"限速必须是 0 到 10,000,000 的整数。"];
        return;
    }
    const auto mode = static_cast<SDMProxyMode>(_proxyMode.indexOfSelectedItem);
    NSString* host = [_host.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString* user = [_user.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString* agent = [_agent.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    const BOOL validHost = host.length &&
        [host rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#@ " ]].location == NSNotFound &&
        [host rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
    if (mode >= SDMProxyHTTP && (!validHost || !port || !*port)) {
        [self showValidation:@"请输入代理主机名或 IP 地址，以及 1 到 65535 的端口。"];
        return;
    }
    if ([agent rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound || agent.length > 1024) {
        [self showValidation:@"User-Agent 必须为不含控制字符的单行文本。"];
        return;
    }
    if ((mode >= SDMProxyHTTP && _password.stringValue.length) && !user.length) {
        [self showValidation:@"使用代理密码时需要填写用户名。"];
        return;
    }
    if (@available(macOS 13.0, *)) {
        SMAppService* service = SMAppService.mainAppService;
        const auto status = service.status;
        const BOOL registered = status == SMAppServiceStatusEnabled || status == SMAppServiceStatusRequiresApproval;
        if (registered != (_login.state == NSControlStateValueOn)) {
            NSError* error;
            const BOOL changed = registered ? [service unregisterAndReturnError:&error] : [service registerAndReturnError:&error];
            if (!changed) {
                [self showValidation:error.localizedDescription ?: @"无法更新系统登录项。"];
                return;
            }
        }
    }
    _draft.proxyMode = mode;
    _draft.proxyHost = host;
    _draft.proxyPort = port.value_or(0);
    _draft.proxyUser = user;
    if (mode >= SDMProxyHTTP && (_password.stringValue.length || _clearPassword.state == NSControlStateValueOn)) {
        NSError* error;
        if (![_draft storeProxyPassword:_clearPassword.state == NSControlStateValueOn ? @"" : _password.stringValue
                                   error:&error]) {
            [self showValidation:error.localizedDescription ?: @"无法写入钥匙串。"];
            return;
        }
    }
    _draft.segmentation = static_cast<swiftdm::SegmentationMode>(_mode.indexOfSelectedItem);
    _draft.maximumConnections = _connections.indexOfSelectedItem + 1;
    _draft.perDownloadKBps = *taskRate;
    _draft.globalKBps = *globalRate;
    _draft.userAgent = agent;
    _draft.categoryFolders = _categories.state == NSControlStateValueOn;
    _draft.showCompletion = _completion.state == NSControlStateValueOn;
    [_queue applyDownloadSettings:_draft];
    [_queue applySaveDirectory:_directory parallelDownloads:_parallel.indexOfSelectedItem + 1
                       retries:_retries.indexOfSelectedItem];
    [self closeSheet:nil];
}

- (void)closeSheet:(id)sender {
    [_owner endSheet:self.window];
}

@end
