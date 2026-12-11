#import <AppKit/AppKit.h>

#import "AppController.h"

int main() {
    @autoreleasepool {
        NSApplication* application = NSApplication.sharedApplication;
        [application setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) SDMAppController* controller = [[SDMAppController alloc] init];
        application.delegate = controller;
        [application run];
    }
    return 0;
}
