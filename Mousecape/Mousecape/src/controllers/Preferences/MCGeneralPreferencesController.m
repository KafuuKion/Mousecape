//
//  MCGeneralPreferencesController.m
//  Mousecape
//
//  Created by Alex Zielenski on 2/9/14.
//  Copyright (c) 2014 Alex Zielenski. All rights reserved.
//

#import "MCGeneralPreferencesController.h"
#import "scale.h"
#import <ServiceManagement/ServiceManagement.h>
#import <CoreServices/CoreServices.h>

NSString * const MCHideMainWindowAtLaunchKey = @"MCHideMainWindowAtLaunch";

@interface MCGeneralPreferencesController ()
@property (weak) IBOutlet NSButton *hideWindowButton;
@property (weak) IBOutlet NSButton *loginButton;
@end

@implementation MCGeneralPreferencesController
@dynamic cursorScale;

- (id)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    if ((self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil])) {

    }
    
    return self;
}

- (id)init {
    return [self initWithNibName:@"GeneralPreferences" bundle:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.hideWindowButton.state = [NSUserDefaults.standardUserDefaults boolForKey:MCHideMainWindowAtLaunchKey];
    [self refreshLoginItem:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshLoginItem:)
                                              name:NSApplicationDidBecomeActiveNotification object:NSApp];
}

- (void)viewWillAppear {
    [super viewWillAppear];
    [self refreshLoginItem:nil];
}

- (IBAction)toggleHideWindow:(NSButton *)sender {
    [NSUserDefaults.standardUserDefaults setBool:sender.state == NSControlStateValueOn
                                         forKey:MCHideMainWindowAtLaunchKey];
}

- (void)refreshLoginItem:(NSNotification *)notification {
    if (@available(macOS 13.0, *)) {
        SMAppServiceStatus status = SMAppService.mainAppService.status;
        self.loginButton.state = status == SMAppServiceStatusEnabled;
        self.loginButton.title = status == SMAppServiceStatusRequiresApproval
            ? NSLocalizedString(@"Open Mousecape at login (approval required…)", nil)
            : NSLocalizedString(@"Open Mousecape at login", nil);
    } else {
        [self updateLegacyLoginItem:nil];
    }
}

- (IBAction)toggleLogin:(NSButton *)sender {
    NSError *error = nil;
    BOOL enabled = sender.state == NSControlStateValueOn;
    if (@available(macOS 13.0, *)) {
        SMAppService *service = SMAppService.mainAppService;
        SMAppServiceStatus status = service.status;
        if (enabled && status != SMAppServiceStatusEnabled && status != SMAppServiceStatusRequiresApproval)
            [service registerAndReturnError:&error];
        else if (!enabled && status == SMAppServiceStatusEnabled)
            [service unregisterAndReturnError:&error];

        if (enabled && service.status == SMAppServiceStatusRequiresApproval) {
            [SMAppService openSystemSettingsLoginItems];
            error = nil;
        }
    } else {
        error = [self updateLegacyLoginItem:@(enabled)];
    }
    [self refreshLoginItem:nil];
    if (error) [self presentError:error modalForWindow:self.view.window delegate:nil didPresentSelector:NULL contextInfo:NULL];
}

// macOS 12 has no SMAppService for registering the main app itself.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (NSError *)updateLegacyLoginItem:(NSNumber *)enabled {
    LSSharedFileListRef list = LSSharedFileListCreate(NULL, kLSSharedFileListSessionLoginItems, NULL);
    if (!list) {
        self.loginButton.enabled = NO;
        return [NSError errorWithDomain:NSOSStatusErrorDomain code:unimpErr userInfo:nil];
    }
    self.loginButton.enabled = YES;
    NSURL *appURL = NSBundle.mainBundle.bundleURL.URLByResolvingSymlinksInPath;
    NSArray *items = CFBridgingRelease(LSSharedFileListCopySnapshot(list, NULL));
    BOOL found = NO;
    OSStatus result = noErr;
    for (id entry in items) {
        LSSharedFileListItemRef item = (__bridge LSSharedFileListItemRef)entry;
        NSURL *url = CFBridgingRelease(LSSharedFileListItemCopyResolvedURL(item,
            kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes, NULL));
        if (![url.URLByResolvingSymlinksInPath.path isEqualToString:appURL.path]) continue;
        found = YES;
        if (enabled && !enabled.boolValue) {
            result = LSSharedFileListItemRemove(list, item);
            if (result != noErr) break;
        }
    }
    if (!enabled) self.loginButton.state = found;
    if (enabled.boolValue && !found) {
        LSSharedFileListItemRef item = LSSharedFileListInsertItemURL(list, kLSSharedFileListItemLast,
            NULL, NULL, (__bridge CFURLRef)appURL, NULL, NULL);
        if (item) CFRelease(item);
        else result = permErr;
    }
    CFRelease(list);
    return result == noErr ? nil : [NSError errorWithDomain:NSOSStatusErrorDomain code:result userInfo:nil];
}
#pragma clang diagnostic pop

#pragma mark - Accessors
- (float)cursorScale {
    return cursorScale();
}

- (void)setCursorScale:(float)cursorScale {
    [self willChangeValueForKey:@"cursorScale"];
    setCursorScale(cursorScale);
    [[NSUserDefaults standardUserDefaults] setFloat:cursorScale forKey:MCPreferencesCursorScaleKey];
    [self didChangeValueForKey:@"cursorScale"];
}

#pragma mark -
#pragma mark MASPreferencesViewController

- (NSString *)identifier {
    return @"GeneralPreferences";
}

- (NSImage *)toolbarItemImage {
    return [NSImage imageNamed:NSImageNamePreferencesGeneral];
}

- (NSString *)toolbarItemLabel {
    return NSLocalizedString(@"General", @"Toolbar item name for the General preference pane");
}

@end
