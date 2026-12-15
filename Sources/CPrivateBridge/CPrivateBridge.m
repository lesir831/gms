// Sources/CPrivateBridge/CPrivateBridge.m
#import "CPrivateBridge.h"
#import <dlfcn.h>
#import <os/lock.h>

#pragma mark - Private CGVirtualDisplay Runtime Protocols

@protocol MRGCGVirtualDisplayDescriptorProtocol <NSObject>
@optional
- (void)setName:(NSString *)name;
- (void)setMaxPixelsWide:(uint32_t)maxPixelsWide;
- (void)setMaxPixelsHigh:(uint32_t)maxPixelsHigh;
- (void)setSizeInMillimeters:(CGSize)sizeInMillimeters;
- (void)setVendorID:(uint32_t)vendorID;
- (void)setProductID:(uint32_t)productID;
- (void)setSerialNum:(uint32_t)serialNum;
- (void)setSerialNumber:(uint32_t)serialNumber;
- (void)setQueue:(dispatch_queue_t)queue;
- (void)setDispatchQueue:(dispatch_queue_t)queue;
- (void)setRedPrimary:(CGPoint)redPrimary;
- (void)setGreenPrimary:(CGPoint)greenPrimary;
- (void)setBluePrimary:(CGPoint)bluePrimary;
- (void)setWhitePoint:(CGPoint)whitePoint;
- (void)setTerminationHandler:(void (^)(id display, id error))terminationHandler;
@end

@protocol MRGCGVirtualDisplayModeProtocol <NSObject>
@optional
- (nullable instancetype)initWithWidth:(uint32_t)width
                                height:(uint32_t)height
                           refreshRate:(double)refreshRate;
@end

@protocol MRGCGVirtualDisplaySettingsProtocol <NSObject>
@optional
- (void)setHiDPI:(uint32_t)hiDPI;
- (void)setModes:(NSArray *)modes;
@end

@protocol MRGCGVirtualDisplayProtocol <NSObject>
@optional
- (nullable instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
- (CGDirectDisplayID)displayID;
@end

#pragma mark - MRGVirtualDisplayConfig

@implementation MRGVirtualDisplayConfig

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _name = @"GMS Virtual Display";
        _widthPoints = 1920;
        _heightPoints = 1080;
        _refreshRate = 60.0;
        _hiDPI = YES;
    }
    return self;
}

@end

#pragma mark - MRGVirtualDisplayHandle

@implementation MRGVirtualDisplayHandle {
    os_unfair_lock _lock;
    id _virtualDisplay;
    dispatch_queue_t _queue;
    CGDirectDisplayID _displayID;
}

- (nullable instancetype)initWithConfig:(MRGVirtualDisplayConfig *)config {
    self = [super init];
    if (self == nil) {
        return nil;
    }

    _lock = OS_UNFAIR_LOCK_INIT;
    _displayID = kCGNullDirectDisplay;

    BOOL initialized = NO;
    @autoreleasepool {
        if (config == nil || config.widthPoints == 0 || config.heightPoints == 0 || config.refreshRate <= 0.0) {
            return nil;
        }

        NSUInteger pixelScale = config.hiDPI ? 2 : 1;
        if (config.widthPoints > (NSUInteger)(UINT32_MAX / pixelScale) ||
            config.heightPoints > (NSUInteger)(UINT32_MAX / pixelScale)) {
            return nil;
        }

        Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
        Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
        Class displayClass = NSClassFromString(@"CGVirtualDisplay");

        if (descriptorClass == Nil || modeClass == Nil || settingsClass == Nil || displayClass == Nil) {
            return nil;
        }

        id<MRGCGVirtualDisplayDescriptorProtocol> descriptor = [[descriptorClass alloc] init];
        if (descriptor == nil) {
            return nil;
        }

        NSString *displayName = (config.name.length > 0) ? config.name : @"GMS Virtual Display";
        uint32_t logicalWidth = (uint32_t)config.widthPoints;
        uint32_t logicalHeight = (uint32_t)config.heightPoints;
        uint32_t maxPixelsWide = (uint32_t)(config.widthPoints * pixelScale);
        uint32_t maxPixelsHigh = (uint32_t)(config.heightPoints * pixelScale);

        dispatch_queue_t queue = dispatch_queue_create("net.lesir.gms.virtual-display", DISPATCH_QUEUE_SERIAL);

        if ([descriptor respondsToSelector:@selector(setName:)]) {
            [descriptor setName:displayName];
        }
        if ([descriptor respondsToSelector:@selector(setMaxPixelsWide:)]) {
            [descriptor setMaxPixelsWide:maxPixelsWide];
        }
        if ([descriptor respondsToSelector:@selector(setMaxPixelsHigh:)]) {
            [descriptor setMaxPixelsHigh:maxPixelsHigh];
        }
        if ([descriptor respondsToSelector:@selector(setSizeInMillimeters:)]) {
            [descriptor setSizeInMillimeters:CGSizeMake(597.0, 336.0)];
        }
        if ([descriptor respondsToSelector:@selector(setVendorID:)]) {
            [descriptor setVendorID:0x4C53];
        }
        if ([descriptor respondsToSelector:@selector(setProductID:)]) {
            [descriptor setProductID:0x5247];
        }
        if ([descriptor respondsToSelector:@selector(setSerialNum:)]) {
            [descriptor setSerialNum:0x0001];
        } else if ([descriptor respondsToSelector:@selector(setSerialNumber:)]) {
            [descriptor setSerialNumber:0x0001];
        }
        if ([descriptor respondsToSelector:@selector(setQueue:)]) {
            [descriptor setQueue:queue];
        } else if ([descriptor respondsToSelector:@selector(setDispatchQueue:)]) {
            [descriptor setDispatchQueue:queue];
        }

        // Standard sRGB color primaries
        if ([descriptor respondsToSelector:@selector(setRedPrimary:)]) {
            [descriptor setRedPrimary:CGPointMake(0.64, 0.33)];
        }
        if ([descriptor respondsToSelector:@selector(setGreenPrimary:)]) {
            [descriptor setGreenPrimary:CGPointMake(0.30, 0.60)];
        }
        if ([descriptor respondsToSelector:@selector(setBluePrimary:)]) {
            [descriptor setBluePrimary:CGPointMake(0.15, 0.06)];
        }
        if ([descriptor respondsToSelector:@selector(setWhitePoint:)]) {
            [descriptor setWhitePoint:CGPointMake(0.3127, 0.3290)];
        }

        __weak typeof(self) weakSelf = self;
        if ([descriptor respondsToSelector:@selector(setTerminationHandler:)]) {
            [descriptor setTerminationHandler:^(id _Nonnull __unused terminatedDisplay, id _Nullable __unused error) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf == nil) {
                    return;
                }
                os_unfair_lock_lock(&strongSelf->_lock);
                strongSelf->_displayID = kCGNullDirectDisplay;
                os_unfair_lock_unlock(&strongSelf->_lock);
            }];
        }

        // Mode always uses logical point dimensions even when HiDPI is enabled
        id allocatedMode = [modeClass alloc];
        if (![allocatedMode respondsToSelector:@selector(initWithWidth:height:refreshRate:)]) {
            return nil;
        }
        id mode = [(id<MRGCGVirtualDisplayModeProtocol>)allocatedMode initWithWidth:logicalWidth
                                                                             height:logicalHeight
                                                                        refreshRate:config.refreshRate];
        if (mode == nil) {
            return nil;
        }

        id<MRGCGVirtualDisplaySettingsProtocol> settings = [[settingsClass alloc] init];
        if (settings == nil) {
            return nil;
        }
        if ([settings respondsToSelector:@selector(setHiDPI:)]) {
            [settings setHiDPI:(config.hiDPI ? 1u : 0u)];
        }
        if ([settings respondsToSelector:@selector(setModes:)]) {
            [settings setModes:@[mode]];
        }

        id allocatedDisplay = [displayClass alloc];
        if (![allocatedDisplay respondsToSelector:@selector(initWithDescriptor:)]) {
            return nil;
        }
        id<MRGCGVirtualDisplayProtocol> display = [(id<MRGCGVirtualDisplayProtocol>)allocatedDisplay initWithDescriptor:descriptor];
        if (display == nil) {
            return nil;
        }

        if (![display respondsToSelector:@selector(applySettings:)] || ![display applySettings:settings]) {
            return nil;
        }

        CGDirectDisplayID resolvedDisplayID = kCGNullDirectDisplay;
        if ([display respondsToSelector:@selector(displayID)]) {
            resolvedDisplayID = [display displayID];
        }
        if (resolvedDisplayID == kCGNullDirectDisplay) {
            return nil;
        }

        _queue = queue;
        _virtualDisplay = display;
        _displayID = resolvedDisplayID;
        initialized = YES;
    }

    return initialized ? self : nil;
}

- (CGDirectDisplayID)displayID {
    os_unfair_lock_lock(&_lock);
    CGDirectDisplayID currentID = _displayID;
    os_unfair_lock_unlock(&_lock);
    return currentID;
}

- (void)invalidate {
    @autoreleasepool {
        id displayToRelease = nil;
        dispatch_queue_t queueToRelease = nil;
        os_unfair_lock_lock(&_lock);
        displayToRelease = _virtualDisplay;
        queueToRelease = _queue;
        _virtualDisplay = nil;
        _queue = nil;
        _displayID = kCGNullDirectDisplay;
        os_unfair_lock_unlock(&_lock);
        // Release the CGVirtualDisplay and its serial queue outside the lock to avoid deadlocks.
        displayToRelease = nil;
        queueToRelease = nil;
    }
}

- (void)dealloc {
    [self invalidate];
}

@end

#pragma mark - Session & Lock Functions

static BOOL MRGExtractSessionBool(CFDictionaryRef sessionDict, CFStringRef key) {
    CFTypeRef value = CFDictionaryGetValue(sessionDict, key);
    if (value == NULL) {
        return NO;
    }

    CFTypeID typeID = CFGetTypeID(value);
    if (typeID == CFBooleanGetTypeID()) {
        return CFBooleanGetValue((CFBooleanRef)value) ? YES : NO;
    }
    if (typeID == CFNumberGetTypeID()) {
        int numericValue = 0;
        if (CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &numericValue)) {
            return (numericValue != 0) ? YES : NO;
        }
    }
    return NO;
}

BOOL MRGGetSessionState(BOOL * _Nullable onConsole, BOOL * _Nullable screenLocked) {
    BOOL resolvedOnConsole = NO;
    BOOL resolvedScreenLocked = NO;

    CFDictionaryRef sessionDict = CGSessionCopyCurrentDictionary();
    BOOL hasSession = sessionDict != NULL && CFDictionaryContainsKey(sessionDict, kCGSessionOnConsoleKey);
    if (sessionDict != NULL) {
        if (onConsole != NULL) {
            resolvedOnConsole = MRGExtractSessionBool(sessionDict, kCGSessionOnConsoleKey);
        }
        if (screenLocked != NULL) {
            resolvedScreenLocked = MRGExtractSessionBool(sessionDict, CFSTR("CGSSessionScreenIsLocked"));
        }
        CFRelease(sessionDict);
    }

    if (onConsole != NULL) {
        *onConsole = resolvedOnConsole;
    }
    if (screenLocked != NULL) {
        *screenLocked = resolvedScreenLocked;
    }
    return hasSession;
}

BOOL MRGIsSessionOnConsole(void) {
    BOOL onConsole = NO;
    MRGGetSessionState(&onConsole, NULL);
    return onConsole;
}

BOOL MRGIsScreenLocked(void) {
    BOOL screenLocked = NO;
    MRGGetSessionState(NULL, &screenLocked);
    return screenLocked;
}

BOOL MRGLockScreenImmediate(void) {
    typedef void (*MRGSACLockScreenImmediateFn)(void);
    static MRGSACLockScreenImmediateFn lockScreenFn = NULL;
    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY);
        if (handle != NULL) {
            void *symbol = dlsym(handle, "SACLockScreenImmediate");
            if (symbol != NULL) {
                lockScreenFn = (MRGSACLockScreenImmediateFn)symbol;
            } else {
                dlclose(handle);
            }
        }
    });

    if (lockScreenFn == NULL) {
        return NO;
    }

    lockScreenFn();
    return YES;
}
