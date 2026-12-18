#import <AppKit/AppKit.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static NSString *studio(void) {
    return [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"chronos/bin/chronos-studio"];
}

@interface StudioApp : NSObject <NSApplicationDelegate>
@property NSTask *task;
@property BOOL quitting;
@end

@implementation StudioApp
- (void)showFailure:(NSString *)detail {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Chronos Studio could not start";
    alert.informativeText = detail;
    [alert runModal];
    [NSApp terminate:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notice {
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [bar addItem:appItem];
    NSMenu *menu = [NSMenu new];
    [menu addItemWithTitle:@"Quit Chronos Studio" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = menu;
    NSApp.mainMenu = bar;

    self.task = [NSTask new];
    self.task.executableURL = [NSURL fileURLWithPath:studio()];
    self.task.arguments = @[];
    // Never activate a server or an opener from Finder's inherited environment.
    self.task.environment = @{@"HOME": NSHomeDirectory(), @"TMPDIR": NSTemporaryDirectory()};
    NSPipe *errors = [NSPipe pipe];
    self.task.standardError = errors;
    __block NSMutableData *tail = [NSMutableData new];
    NSFileHandle *log = errors.fileHandleForReading;
    log.readabilityHandler = ^(NSFileHandle *file) {
        NSData *bytes = file.availableData;
        if (bytes.length == 0) { file.readabilityHandler = nil; return; }
        dispatch_async(dispatch_get_main_queue(), ^{
            [tail appendData:bytes];
            if (tail.length > 2048)
                [tail replaceBytesInRange:NSMakeRange(0, tail.length - 2048) withBytes:NULL length:0];
        });
    };
    __weak StudioApp *app = self;
    self.task.terminationHandler = ^(NSTask *task) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (app.quitting) { [NSApp replyToApplicationShouldTerminate:YES]; return; }
            if (task.terminationStatus == 0) { [NSApp terminate:nil]; return; }
            NSString *message = [[NSString alloc] initWithData:tail encoding:NSUTF8StringEncoding];
            NSString *detail = @"Check for another local app using port 41763. If that is not the issue, use a complete Apple silicon build.";
            if ([message containsString:@"studio data"]) detail = @"Check access to your private Chronos DSP folder in Library/Application Support.";
            if ([message containsString:@"default browser"]) detail = @"Set a default browser in System Settings and open Chronos Studio again.";
            [app showFailure:detail];
        });
    };
    NSError *error = nil;
    if (![self.task launchAndReturnError:&error])
        [self showFailure:@"The bundled private launcher is missing. Replace the application with a complete build."];
    (void)notice;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;
    if (!self.task.running) return NSTerminateNow;
    self.quitting = YES;
    [self.task terminate];
    return NSTerminateLater;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "--check") == 0) {
            if (argc != 2 && (argc != 4 || strcmp(argv[2], "--port") != 0)) {
                fprintf(stderr, "Usage: ChronosStudio --check [--port PORT]\n");
                return 2;
            }
            execv(studio().fileSystemRepresentation, (char *const *)argv);
            perror("Chronos Studio: bundled launcher");
            return 1;
        }
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) StudioApp *delegate = [StudioApp new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
