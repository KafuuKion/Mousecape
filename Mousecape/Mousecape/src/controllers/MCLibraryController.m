//
//  MCLibraryController.m
//  Mousecape
//
//  Created by Alex Zielenski on 2/2/14.
//  Copyright (c) 2014 Alex Zielenski. All rights reserved.
//

#import "MCLibraryController.h"
#import "NSOrderedSet+AZSortedInsert.h"
#import "apply.h"
#import "restore.h"
#import "create.h"

static NSString *const MCSuppressIgnoredCursorsNoticeKey = @"MCSuppressIgnoredCursorsNotice";

@interface MCLibraryController ()
@property (nonatomic, readwrite, strong) NSUndoManager *undoManager;
@property (nonatomic, retain) NSMutableSet *capes;
@property (readwrite, copy) NSURL *libraryURL;
@property (readwrite, weak) MCCursorLibrary *appliedCape;
- (void)loadLibrary;
@end

@implementation MCLibraryController

- (NSURL *)URLForCape:(MCCursorLibrary *)cape {
    NSString *identifier = cape.identifier;
    if (!self.libraryURL.isFileURL || ![identifier isKindOfClass:NSString.class] ||
        !identifier.length || [identifier hasPrefix:@"."] || [identifier containsString:@"/"] ||
        [identifier containsString:@":"] || [identifier containsString:@"\\"] ||
        [identifier rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
        return nil;
    for (MCCursorLibrary *other in self.capes) {
        if (other != cape && [other.identifier caseInsensitiveCompare:identifier] == NSOrderedSame)
            return nil;
    }
    return [self.libraryURL URLByAppendingPathComponent:[identifier stringByAppendingString:@".cape"] isDirectory:NO];
}

- (instancetype)initWithURL:(NSURL *)url {
    if ((self = [self init])) {
        self.libraryURL = url;
        self.undoManager = [[NSUndoManager alloc] init];

        [self loadLibrary];
    }
    
    return self;
}

- (void)loadLibrary {
    [self.undoManager disableUndoRegistration];
    
    self.capes = [NSMutableSet set];
    NSString *capesPath = self.libraryURL.path;
    NSArray  *contents  = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:capesPath error:NULL];
    NSString *applied   = [NSUserDefaults.standardUserDefaults stringForKey:MCPreferencesAppliedCursorKey];

    for (NSString *filename in contents) {
        // Ignore hidden files like .DS_Store
        if ([filename hasPrefix:@"."])
            continue;

        NSURL *fileURL = [NSURL fileURLWithPathComponents:@[ capesPath, filename ]];
        if (![filename.pathExtension.lowercaseString isEqualToString:@"cape"] ||
            ![[[NSFileManager defaultManager] attributesOfItemAtPath:fileURL.path error:NULL].fileType isEqual:NSFileTypeRegular])
            continue;
        MCCursorLibrary *library = [MCCursorLibrary cursorLibraryWithContentsOfURL:fileURL];
        if (![self URLForCape:library])
            continue;
        
        if ([library.identifier isEqualToString:applied]) {
            self.appliedCape = library;
        }
        
        [self addCape:library];
    }
    
    [self.undoManager enableUndoRegistration];
}

- (void)importCapeAtURL:(NSURL *)url {
    [self importCape:[MCCursorLibrary cursorLibraryWithContentsOfURL:url]];
}

- (void)importCape:(MCCursorLibrary *)lib {
    if (!lib || lib.library) return;
    NSString *original = lib.identifier;
    if ([self capesWithIdentifier:original].count) {
        [lib.undoManager disableUndoRegistration];
        lib.identifier = [original stringByAppendingFormat:@".%@", UUID()];
        [lib.undoManager enableUndoRegistration];
    }

    NSError *error = nil;
    if (![self installImportedCape:lib replacingCape:nil deferSave:NO error:&error]) {
        [lib.undoManager disableUndoRegistration];
        lib.identifier = original;
        [lib.undoManager enableUndoRegistration];
        [NSApp presentError:error];
    }
}

- (BOOL)installImportedCape:(MCCursorLibrary *)candidate
              replacingCape:(MCCursorLibrary *)target
                  deferSave:(BOOL)deferSave
                      error:(NSError **)error {
    MCCursorLibrary *cape = target ?: candidate;
    NSURL *url = [self URLForCape:cape];
    NSString *reason = nil;
    if (!candidate || candidate.library || (deferSave && !target) ||
        (target && (target.library != self || [self.capes member:target] != target)))
        reason = NSLocalizedString(@"Invalid import source or target.", nil);
    else if (!deferSave && target.isDirty)
        reason = NSLocalizedString(@"Save or discard changes to the cape before importing.", nil);
    else if (!url)
        reason = NSLocalizedString(@"The cape identifier is invalid or already in use.", nil);

    NSError *failure = reason ? [NSError errorWithDomain:MCErrorDomain code:MCErrorInvalidCapeCode
                                              userInfo:@{NSLocalizedDescriptionKey: reason}]
                              : [cape installContentsOfCape:candidate atURL:url newFile:!target deferSave:deferSave];
    if (failure) {
        if (error) *error = failure;
        return NO;
    }
    if (!target) [self addCape:candidate];
    return YES;
}

- (void)addCape:(MCCursorLibrary *)cape {
    if (!cape || cape.library || ![self URLForCape:cape])
        return;

    NSSet *change = [NSSet setWithObject:cape];
    [self willChangeValueForKey:@"capes" withSetMutation:NSKeyValueUnionSetMutation usingObjects:change];

    cape.library = self;
    [self.capes addObject:cape];

    [[self.undoManager prepareWithInvocationTarget:self] removeCape:cape];
    if (!self.undoManager.isUndoing) {
        [self.undoManager setActionName:[@"Add " stringByAppendingString:cape.name]];
    }
    
    [self didChangeValueForKey:@"capes" withSetMutation:NSKeyValueUnionSetMutation usingObjects:change];

    [cape.undoManager removeAllActions];
}


- (void)removeCape:(MCCursorLibrary *)cape {
    if (cape.library != self || ![cape matchesSavedFile]) return;
    NSError *error = nil;
    NSURL *destinationURL = nil;
    if (![NSFileManager.defaultManager trashItemAtURL:cape.fileURL resultingItemURL:&destinationURL error:&error]) {
        [NSApp presentError:error];
        return;
    }
    NSSet *change = [NSSet setWithObject:cape];

    [self willChangeValueForKey:@"capes" withSetMutation:NSKeyValueMinusSetMutation usingObjects:change];
    if (cape == self.appliedCape)
        [self restoreCape];

    if (cape.library == self)
        cape.library = nil;
    
    [self.capes removeObject:cape];
    
    [[self.undoManager prepareWithInvocationTarget:self] importCapeAtURL:destinationURL];
    if (!self.undoManager.isUndoing) {
        [self.undoManager setActionName:[@"Remove " stringByAppendingString:cape.name]];
    }
    
    [self didChangeValueForKey:@"capes" withSetMutation:NSKeyValueMinusSetMutation usingObjects:change];
}

- (void)applyCape:(MCCursorLibrary *)cape {
    NSMutableArray *ignored = [NSMutableArray array];
    if (applyCapeAtPathReportingIgnored(cape.fileURL.path, ignored)) {
        self.appliedCape = cape;
        [self showIgnoredCursorsNotice:ignored forCape:cape];
    }
}

- (void)reapplyCape:(MCCursorLibrary *)cape {
    if (applyCapeAtPath(cape.fileURL.path)) {
        self.appliedCape = cape;
    }
}

// If the system kept its own image for a cursor, say so rather than let the cape look like it didn't apply
- (void)showIgnoredCursorsNotice:(NSArray *)identifiers forCape:(MCCursorLibrary *)cape {
    if (identifiers.count == 0 || [[NSUserDefaults standardUserDefaults] boolForKey:MCSuppressIgnoredCursorsNoticeKey])
        return;

    NSMutableArray *names = [NSMutableArray array];
    for (NSString *identifier in identifiers) {
        [names addObject:nameForCursorIdentifier(identifier)];
    }
    [names sortUsingSelector:@selector(compare:)];

    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = NSLocalizedString(@"Some cursors weren't replaced", @"Ignored cursors notice title");
    alert.informativeText = [NSString stringWithFormat:NSLocalizedString(@"This version of macOS doesn't let apps replace these cursors: %@. The rest of “%@” was applied.", @"Ignored cursors notice description"),
                             [names componentsJoinedByString:@", "], cape.name];
    alert.showsSuppressionButton = YES;
    [alert addButtonWithTitle:NSLocalizedString(@"OK", @"Ignored cursors notice dismiss button")];

    void (^handler)(NSModalResponse) = ^(NSModalResponse response) {
        if (alert.suppressionButton.state == NSControlStateValueOn)
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:MCSuppressIgnoredCursorsNoticeKey];
    };

    NSWindow *window = NSApp.mainWindow ?: NSApp.keyWindow;
    if (window) {
        [alert beginSheetModalForWindow:window completionHandler:handler];
    } else {
        handler([alert runModal]);
    }
}

- (void)restoreCape {
    resetAllCursors();
    self.appliedCape = nil;
}

- (NSSet *)capesWithIdentifier:(NSString *)identifier {
    NSPredicate *pred = [NSPredicate predicateWithFormat:@"identifier == %@", identifier];
    return [self.capes filteredSetUsingPredicate:pred];
}

- (BOOL)dumpCursorsWithProgressBlock:(BOOL (^)(NSUInteger current, NSUInteger total))block {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat: @"%@ (%f).cape",
                       NSLocalizedString(@"Mousecape Dump", @"Mousecape dump cursor file name"),
                       NSDate.date.timeIntervalSince1970]];
    if (dumpCursorsToFile(path, block)) {
        __weak MCLibraryController *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf importCapeAtURL:[NSURL fileURLWithPath:path]];
        });
        return YES;
    }

    return NO;
}

@end
