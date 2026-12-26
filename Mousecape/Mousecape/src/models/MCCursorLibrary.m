//
//  MCCursorLibrary.m
//  Mousecape
//
//  Created by Alex Zielenski on 2/1/14.
//  Copyright (c) 2014 Alex Zielenski. All rights reserved.
//

#import "MCLibraryController.h"
#include <stdio.h>

NSString *const MCLibraryWillSaveNotificationName = @"MCLibraryWillSave";
NSString *const MCLibraryDidSaveNotificationName = @"MCLibraryDidSave";

@interface MCCursorLibrary ()
@property (nonatomic, strong) NSUndoManager *undoManager;
@property (nonatomic, readwrite, strong) NSMutableSet *cursors;
@property (nonatomic, assign) NSUInteger changeCount;
@property (nonatomic, assign) NSUInteger lastChangeCount;
@property (nonatomic) NSUInteger nextRevision;
@property (nonatomic, copy) NSData *savedData;
@property (nonatomic, copy) NSURL *savedURL;

- (BOOL)_readFromDictionary:(NSDictionary *)dictionary;
- (void)addCursorsFromDictionary:(NSDictionary *)cursorDicts ofVersion:(CGFloat)doubleVersion;

- (void)startObservingProperties;
- (void)stopObservingProperties;

- (void)startObservingCursor:(MCCursor *)cursor;
- (void)stopObservingCursor:(MCCursor *)cursor;

+ (NSDictionary<NSString *, NSString *> *)cursorUndoProperties;
+ (NSDictionary<NSString *, NSString *> *)undoProperties;
@end

@implementation MCCursorLibrary
@dynamic dirty;

+ (NSDictionary<NSString *, NSString *> *)undoProperties {
    return @{
        @"identifier": NSLocalizedString(@"identifier", @"Undo change cape identifier suffix"),
        @"name":       NSLocalizedString(@"name", @"Undo change cape name suffix"),
        @"author":     NSLocalizedString(@"author", @"Undo change cape author suffix"),
        @"inCloud":    NSLocalizedString(@"cloud status", nil),
        @"hiDPI":      NSLocalizedString(@"hiDPI", @"Undo change cape hidpi suffix"),
        @"version":    NSLocalizedString(@"version", @"Undo change cape version suffix")
    };
}

+ (NSDictionary<NSString *, NSString *> *)cursorUndoProperties {
    return @{
        @"identifier"   : NSLocalizedString(@"cursor type", @"Undo change cursor type suffix"),
        @"frameDuration": NSLocalizedString(@"frame duration", @"Undo change cursor frame duraiton suffix"),
        @"frameCount"   : NSLocalizedString(@"frame count", @"Undo change cursor frame count suffix"),
        @"size"         : NSLocalizedString(@"dimensions", @"Undo change cursor image dimensions suffix"),
        @"hotSpot"      : NSLocalizedString(@"hotspot", @"Undo change cursor hotspot suffix"),
        @"cursorRep100" : NSLocalizedString(@"1x Representation", @"Undo change cursor 1x rep suffix"),
        @"cursorRep200" : NSLocalizedString(@"2x Rep", "Undo change cursor 2x rep suffix"),
        @"cursorRep500" : NSLocalizedString(@"2x Rep", "Undo change cursor 5x rep suffix"),
        @"cursorRep1000": NSLocalizedString(@"2x Rep", "Undo change cursor 10x rep suffix")
    };
}

+ (MCCursorLibrary *)cursorLibraryWithContentsOfFile:(NSString *)path {
    return [[MCCursorLibrary alloc] initWithContentsOfFile:path];
}

+ (MCCursorLibrary *)cursorLibraryWithContentsOfURL:(NSURL *)URL {
    return [[MCCursorLibrary alloc] initWithContentsOfURL:URL];
}

+ (MCCursorLibrary *)cursorLibraryWithDictionary:(NSDictionary *)dictionary {
    return [[MCCursorLibrary alloc] initWithDictionary:dictionary];
}

+ (MCCursorLibrary *)cursorLibraryWithCursors:(NSSet *)cursors {
    return [[MCCursorLibrary alloc] initWithCursors:cursors];
}

- (instancetype)initWithContentsOfFile:(NSString *)path {
    return [self initWithContentsOfURL:[NSURL fileURLWithPath:path]];
}

- (instancetype)initWithContentsOfURL:(NSURL *)URL {
    NSData *data = [NSData dataWithContentsOfURL:URL];
    if (!data) return nil;
    NSDictionary *dictionary = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if ((self = [self initWithDictionary:dictionary])) {
        self.savedData = data;
        self.savedURL = self.fileURL = URL;
    }
    return self;
}

- (instancetype)initWithDictionary:(NSDictionary *)dictionary {
    if ((self = [self init])) {
        if (![self _readFromDictionary:dictionary]) {
            return nil;
        }
    }
    return self;
}

- (instancetype)initWithCursors:(NSSet *)cursors {
    if ((self = [self init])) {
        [self.undoManager disableUndoRegistration];
        for (MCCursor *cursor in cursors) [self addCursor:cursor.copy];
        [self.undoManager enableUndoRegistration];
    }
    
    return self;
}

- (instancetype)init {
    if ((self = [super init])) {
        self.undoManager = [[NSUndoManager alloc] init];
        
        self.name           = NSLocalizedString(@"Unnamed", "Default New Cape Name");
        self.author         = NSUserName();
        self.hiDPI          = NO;
        self.inCloud        = NO;
        self.identifier     = [NSString stringWithFormat:@"local.%@.Unnamed.%f", self.author, [NSDate timeIntervalSinceReferenceDate]];
        self.version        = @1.0;
        self.cursors        = [NSMutableSet set];
        self.changeCount    = 0;
        self.lastChangeCount = 0;
        [self startObservingProperties];
    }
    
    return self;
}

- (instancetype)copyWithZone:(NSZone *)zone {
    MCCursorLibrary *lib = [[MCCursorLibrary allocWithZone:zone] initWithCursors:self.cursors];
    
    [lib.undoManager disableUndoRegistration];
    lib.name             = self.name;
    lib.author           = self.author;
    lib.hiDPI            = self.hiDPI;
    lib.inCloud          = self.inCloud;
    lib.version          = self.version;
    lib.identifier       = [self.identifier stringByAppendingFormat:@".%f", [NSDate timeIntervalSinceReferenceDate]];
    [lib.undoManager enableUndoRegistration];
    
    return lib;
}

+ (NSSet *)keyPathsForValuesAffectingValueForKey:(NSString *)key {
    NSSet *keyPaths = [super keyPathsForValuesAffectingValueForKey:key];
    if ([key isEqualToString:@"dirty"]) {
        keyPaths = [keyPaths setByAddingObjectsFromArray: @[@"changeCount", @"lastChangeCount"]];
    }
    return keyPaths;
}

- (BOOL)_readFromDictionary:(NSDictionary *)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class] || !dictionary.count) {
        NSLog(@"cannot make library from empty dicitonary");
        return NO;
    }
    for (MCCursor *cursor in self.cursors) {
        [self stopObservingCursor:cursor];
    }
    
    self.cursors = [NSMutableSet set];
    [self.undoManager disableUndoRegistration];
    
    NSNumber *minimumVersion  = dictionary[MCCursorDictionaryMinimumVersionKey];
    NSNumber *version         = dictionary[MCCursorDictionaryVersionKey];
    NSDictionary *cursorDicts = dictionary[MCCursorDictionaryCursorsKey];
    NSNumber *cloud           = dictionary[MCCursorDictionaryCloudKey];
    NSString *author          = dictionary[MCCursorDictionaryAuthorKey];
    NSNumber *hiDPI           = dictionary[MCCursorDictionaryHiDPIKey];
    NSString *identifier      = dictionary[MCCursorDictionaryIdentifierKey];
    NSString *capeName        = dictionary[MCCursorDictionaryCapeNameKey];
    NSNumber *capeVersion     = dictionary[MCCursorDictionaryCapeVersionKey];
    
    if (![identifier isKindOfClass:NSString.class] || !identifier.length ||
        ![capeName isKindOfClass:NSString.class] || ![cursorDicts isKindOfClass:NSDictionary.class] ||
        (author && ![author isKindOfClass:NSString.class]) ||
        (capeVersion && ![capeVersion isKindOfClass:NSNumber.class]) ||
        (version && ![version respondsToSelector:@selector(doubleValue)]) ||
        (minimumVersion && ![minimumVersion respondsToSelector:@selector(doubleValue)]) ||
        (hiDPI && ![hiDPI respondsToSelector:@selector(boolValue)]) ||
        (cloud && ![cloud respondsToSelector:@selector(boolValue)])) {
        [self.undoManager enableUndoRegistration];
        return NO;
    }
    self.name       = capeName;
    self.version    = capeVersion;
    self.author     = author;
    self.identifier = identifier;
    self.hiDPI      = hiDPI.boolValue;
    self.inCloud    = cloud.boolValue;
    
    CGFloat doubleVersion = version.doubleValue;
    
    if (minimumVersion.doubleValue > MCCursorParserVersion) {
        [self.undoManager enableUndoRegistration];
        return NO;
    }
    
    [self.cursors removeAllObjects];
    [self addCursorsFromDictionary:cursorDicts ofVersion:doubleVersion];
    [self.undoManager enableUndoRegistration];
    return self.cursors.count == cursorDicts.count;
}

- (void)dealloc {
    [self stopObservingProperties];
    for (MCCursor *cursor in self.cursors) {
        [self stopObservingCursor:cursor];
    }
}

const char MCCursorLibraryPropertiesContext;
- (void)startObservingProperties {
    for (NSString *key in self.class.undoProperties) {
        [self addObserver:self forKeyPath:key options:NSKeyValueObservingOptionOld context:(void*)&MCCursorLibraryPropertiesContext];
    }
}

- (void)stopObservingProperties {
    for (NSString *key in self.class.undoProperties) {
        [self removeObserver:self forKeyPath:key context:(void *)&MCCursorLibraryPropertiesContext];
    }
}

const char MCCursorPropertiesContext;
- (void)startObservingCursor:(MCCursor *)cursor {
    for (NSString *key in self.class.cursorUndoProperties) {
        [cursor addObserver:self forKeyPath:key options:NSKeyValueObservingOptionOld context:(void *)&MCCursorPropertiesContext];
    }
}

- (void)stopObservingCursor:(MCCursor *)cursor {
    for (NSString *key in self.class.cursorUndoProperties) {
        [cursor removeObserver:self forKeyPath:key context:(void *)&MCCursorPropertiesContext];
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == &MCCursorLibraryPropertiesContext || context == &MCCursorPropertiesContext) {
        if (!self.undoManager.isUndoRegistrationEnabled) return;
        [self registerEdit];
        NSString *decamelized = NULL;
        if (context == &MCCursorLibraryPropertiesContext) {
            decamelized = [self.class undoProperties][keyPath];
        } else {
            decamelized = [self.class cursorUndoProperties][keyPath];
        }
        
        id oldValue = change[NSKeyValueChangeOldKey];
        if ([oldValue isKindOfClass:[NSNull class]])
            oldValue = nil;
        
        [[self.undoManager prepareWithInvocationTarget: object] setValue:oldValue forKeyPath:keyPath];
        
        if (!self.undoManager.isUndoing) {
            [self.undoManager setActionName:[[NSLocalizedString(@"Change ", "Undo Change Prefix") stringByAppendingString:decamelized] capitalizedString]];
        }
    }
}

- (void)addCursorsFromDictionary:(NSDictionary *)cursorDicts ofVersion:(CGFloat)doubleVersion {
    for (NSString *key in cursorDicts.allKeys) {
        NSDictionary *cursorDictionary = [cursorDicts objectForKey:key];
        if (!key.length || ![cursorDictionary isKindOfClass:NSDictionary.class]) return;
        NSArray *images = cursorDictionary[MCCursorDictionaryRepresentationsKey];
        if (images && ![images isKindOfClass:NSArray.class]) return;
        for (NSData *image in images) {
            if (![image isKindOfClass:NSData.class]) return;
        }
        for (NSString *field in @[MCCursorDictionaryFrameDuratiomKey, MCCursorDictionaryHotSpotXKey,
                                  MCCursorDictionaryHotSpotYKey, MCCursorDictionaryPointsWideKey,
                                  MCCursorDictionaryPointsHighKey]) {
            if (![cursorDictionary[field] respondsToSelector:@selector(doubleValue)]) return;
        }
        if (![cursorDictionary[MCCursorDictionaryFrameCountKey] respondsToSelector:@selector(unsignedIntegerValue)]) return;
        MCCursor *cursor = [MCCursor cursorWithDictionary:cursorDictionary ofVersion:doubleVersion];
        if (!cursor) return;
        cursor.identifier = key;
        [self addCursor: cursor];
    }
}

- (NSSet *)cursorsWithIdentifier:(NSString *)identifier {
    NSPredicate *filter = [NSPredicate predicateWithFormat:@"identifier == %@", identifier];
    return [self.cursors filteredSetUsingPredicate:filter];
}

- (void)addCursor:(MCCursor *)cursor {
    if ([self.cursors containsObject:cursor]) {
        // Don't unnecessarily add a cursor/register observers with it because the
        // observation info will leak when it gets dereferenced since we don't do it here
        // since NSSet just silently skips items it already has
        return;
    }
    
    [self registerEdit];
    NSSet *change = [NSSet setWithObject:cursor];
    
    [[self.undoManager prepareWithInvocationTarget:self] removeCursor:cursor];
    if (!self.undoManager.isUndoing) {
        [self.undoManager setActionName:NSLocalizedString(@"Add Cursor", "Add Cursor Undo Title")];
    }
    
    [self willChangeValueForKey:@"cursors" withSetMutation:NSKeyValueUnionSetMutation usingObjects:change];
    [self.cursors addObject:cursor];
    [self startObservingCursor:cursor];
    [self didChangeValueForKey:@"cursors" withSetMutation:NSKeyValueUnionSetMutation usingObjects:change];
}

- (void)removeCursor:(MCCursor *)cursor {
    if (![self.cursors containsObject:cursor]) return;
    [self registerEdit];
    NSSet *change = [NSSet setWithObject:cursor];
    
    [[self.undoManager prepareWithInvocationTarget:self] addCursor:cursor];
    if (!self.undoManager.isUndoing) {
        [self.undoManager setActionName:NSLocalizedString(@"Remove Cursor", @"Remove Cursor Undo Title")];
    }
    
    [self willChangeValueForKey:@"cursors" withSetMutation:NSKeyValueMinusSetMutation usingObjects:change];
    [self.cursors removeObject:cursor];
    [self stopObservingCursor:cursor];
    [self didChangeValueForKey:@"cursors" withSetMutation:NSKeyValueMinusSetMutation usingObjects:change];
}

- (void)removeCursorsWithIdentifier:(NSString *)identifier {
  for (MCCursor *cursor in [self cursorsWithIdentifier:identifier])
      [self removeCursor: cursor];
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *drep = [NSMutableDictionary dictionary];
    
    drep[MCCursorDictionaryMinimumVersionKey] = @(2.0);
    drep[MCCursorDictionaryVersionKey]        = @(2.0);
    drep[MCCursorDictionaryCapeNameKey]       = self.name;
    drep[MCCursorDictionaryCapeVersionKey]    = self.version;
    drep[MCCursorDictionaryCloudKey]          = @(self.inCloud);
    drep[MCCursorDictionaryAuthorKey]         = self.author;
    drep[MCCursorDictionaryHiDPIKey]          = @(self.isHiDPI);
    drep[MCCursorDictionaryIdentifierKey]     = self.identifier;
    
    NSMutableDictionary *cursors = [NSMutableDictionary dictionary];
    for (MCCursor *cursor in self.cursors) {
        cursors[cursor.identifier] = [cursor dictionaryRepresentation];
    }
    
    drep[MCCursorDictionaryCursorsKey] = cursors;
    
    return drep;
}

- (BOOL)writeToFile:(NSString *)file atomically:(BOOL)atomically {
    return [self.dictionaryRepresentation writeToFile:file atomically:atomically];
}

static NSError *MCWriteError(NSString *reason) {
    return [NSError errorWithDomain:MCErrorDomain code:MCErrorWriteFailCode userInfo:@{
        NSLocalizedDescriptionKey: NSLocalizedString(@"Save failed", nil),
        NSLocalizedFailureReasonErrorKey: reason }];
}

- (BOOL)matchesSavedFile {
    if (!self.savedData || ![self.savedURL.path isEqual:self.fileURL.path] ||
        (self.library && ![self.fileURL.URLByDeletingLastPathComponent.path isEqual:self.library.libraryURL.path]))
        return NO;
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:self.fileURL.path error:NULL];
    return [attributes.fileType isEqual:NSFileTypeRegular] &&
           [self.savedData isEqualToData:[NSData dataWithContentsOfURL:self.fileURL]];
}

// Publish a complete sibling file exclusively. NSDataWritingAtomic and
// NSDataWritingWithoutOverwriting cannot be combined.
static NSError *MCPublishNewFile(NSData *data, NSURL *url) {
    NSURL *temp = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:
                   [@"." stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *error = nil;
    if (![data writeToURL:temp options:NSDataWritingWithoutOverwriting error:&error]) return error;
    if (renamex_np(temp.fileSystemRepresentation, url.fileSystemRepresentation, RENAME_EXCL) != 0) {
        error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{NSURLErrorKey:url}];
        [NSFileManager.defaultManager removeItemAtURL:temp error:NULL];
    }
    return error;
}

- (void)replaceContents:(MCCursorLibrary *)source {
    self.name = source.name;
    self.author = source.author;
    self.version = source.version;
    self.inCloud = source.inCloud;
    self.hiDPI = source.hiDPI;
    for (MCCursor *cursor in self.cursors.allObjects) [self removeCursor:cursor];
    for (MCCursor *cursor in source.cursors) [self addCursor:cursor.copy];
}

- (NSError *)installContentsOfCape:(MCCursorLibrary *)source
                            atURL:(NSURL *)destination
                          newFile:(BOOL)newFile
                        deferSave:(BOOL)deferSave {
    if (!destination.isFileURL || ![source.name isKindOfClass:NSString.class] || !self.identifier.length)
        return MCWriteError(NSLocalizedString(@"Invalid cape identifier, name or destination.", nil));

    NSMutableSet *seen = [NSMutableSet set];
    for (MCCursor *cursor in source.cursors) {
        if (!cursor.identifier.length)
            return MCWriteError(NSLocalizedString(@"A cursor has no identifier.", nil));
        if ([seen containsObject:cursor.identifier])
            return [NSError errorWithDomain:MCErrorDomain code:MCErrorMultipleCursorIdentifiersCode userInfo:@{
                NSLocalizedDescriptionKey: NSLocalizedString(@"Save failed", nil),
                NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:NSLocalizedString(@"Multiple cursors with the name(s): %@ exist.", nil), cursor.identifier] }];
        [seen addObject:cursor.identifier];
    }

    NSData *data = nil;
    if (!deferSave) {
        NSError *error = nil;
        NSMutableDictionary *dictionary;
        @try {
            dictionary = source.dictionaryRepresentation.mutableCopy;
        } @catch (NSException *exception) {
            // An image representation may fail to encode into the plist.
            return MCWriteError(NSLocalizedString(@"A cursor image could not be encoded.", nil));
        }
        dictionary[MCCursorDictionaryIdentifierKey] = self.identifier;
        data = [NSPropertyListSerialization dataWithPropertyList:dictionary format:NSPropertyListXMLFormat_v1_0 options:0 error:&error];
        if (!data) return error;

        [NSNotificationCenter.defaultCenter postNotificationName:MCLibraryWillSaveNotificationName object:self];
        if (!newFile && ![self matchesSavedFile])
            return MCWriteError(NSLocalizedString(@"The saved cape has moved or changed on disk. Reload it before saving.", nil));

        if (!newFile && [destination.path isEqual:self.fileURL.path]) {
            if (![data writeToURL:destination options:NSDataWritingAtomic error:&error]) return error;
        } else {
            error = MCPublishNewFile(data, destination);
            if (error) return error;
            if (!newFile && ![NSFileManager.defaultManager removeItemAtURL:self.fileURL error:&error]) {
                [NSFileManager.defaultManager removeItemAtURL:destination error:NULL];
                return error;
            }
        }
    }

    // No editor state changes before a successful disk commit.
    if (source != self) {
        NSUndoManager *undo = self.undoManager;
        BOOL byEvent = undo.groupsByEvent;
        if (byEvent && undo.groupingLevel == 1) [undo endUndoGrouping];
        undo.groupsByEvent = NO;
        [undo beginUndoGrouping];
        [self replaceContents:source];
        [undo setActionName:NSLocalizedString(@"Import Cursors", nil)];
        [undo endUndoGrouping];
        undo.groupsByEvent = byEvent;
    }
    if (!deferSave) {
        self.savedData = data;
        self.savedURL = self.fileURL = destination;
        [self updateChangeCount:NSChangeCleared];
        [NSNotificationCenter.defaultCenter postNotificationName:MCLibraryDidSaveNotificationName object:self];
    }
    return nil;
}

- (NSError *)save {
    NSURL *url = self.library ? [self.library URLForCape:self] : self.fileURL;
    return [self installContentsOfCape:self atURL:url newFile:!self.savedData deferSave:NO];
}

// Track revision identity, so editing after undo cannot accidentally match
// the saved state just because both branches have the same number of edits.
- (void)restoreRevision:(NSUInteger)revision {
    [[self.undoManager prepareWithInvocationTarget:self] restoreRevision:self.changeCount];
    self.changeCount = revision;
}

- (void)registerEdit {
    if (self.undoManager.isUndoRegistrationEnabled && !self.undoManager.isUndoing && !self.undoManager.isRedoing)
        [self restoreRevision:++_nextRevision];
}

- (void)updateChangeCount:(NSDocumentChangeType)change {
    if (change == NSChangeCleared || change == NSChangeAutosaved)
        self.lastChangeCount = self.changeCount;
    else if (change == NSChangeDone)
        [self registerEdit];
}

- (void)revertToSaved {
    if (self.savedData) {
        NSDictionary *dictionary = [NSPropertyListSerialization propertyListWithData:self.savedData options:0 format:NULL error:NULL];
        MCCursorLibrary *saved = [MCCursorLibrary cursorLibraryWithDictionary:dictionary];
        if (!saved) return;
        [self.undoManager disableUndoRegistration];
        self.identifier = saved.identifier;
        [self replaceContents:saved];
        [self.undoManager enableUndoRegistration];
        self.changeCount = self.lastChangeCount;
    } else {
        while (self.isDirty && self.undoManager.canUndo) [self.undoManager undo];
    }
    [self.undoManager removeAllActions];
}

- (BOOL)isDirty {
    return (self.changeCount != self.lastChangeCount);
}

- (BOOL)isEqualTo:(MCCursorLibrary *)object {
    if (![object isKindOfClass:self.class]) {
        return NO;
    }
    
    return ([object.name isEqualToString:self.name] &&
            [object.author isEqualToString:self.author] &&
            [object.identifier isEqualToString:self.identifier] &&
            [object.version isEqualToNumber:self.version] &&
            object.inCloud == self.inCloud &&
            object.isHiDPI == self.isHiDPI &&
            [object.cursors isEqualToSet:self.cursors]);
}

- (BOOL)isEqual:(id)object {
    return [self isEqualTo:object];
}

@end
