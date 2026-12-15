// Sources/CPrivateBridge/include/CPrivateBridge.h
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef NS_SWIFT_SENDABLE
#define MRG_SWIFT_SENDABLE NS_SWIFT_SENDABLE
#else
#define MRG_SWIFT_SENDABLE
#endif

@interface MRGVirtualDisplayConfig : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) NSUInteger widthPoints;   // Default: 1920 (logical points)
@property (nonatomic, assign) NSUInteger heightPoints;  // Default: 1080 (logical points)
@property (nonatomic, assign) double refreshRate;       // Default: 60.0
@property (nonatomic, assign) BOOL hiDPI;               // Default: YES (3840x2160 backing buffer)
@end

MRG_SWIFT_SENDABLE
@interface MRGVirtualDisplayHandle : NSObject
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (instancetype)init NS_UNAVAILABLE;
- (nullable instancetype)initWithConfig:(MRGVirtualDisplayConfig *)config NS_DESIGNATED_INITIALIZER;
- (void)invalidate;
@end

/// Queries current Console session state via CGSessionCopyCurrentDictionary().
BOOL MRGIsSessionOnConsole(void);
BOOL MRGIsScreenLocked(void);

/// Queries both flags in one call. Returns NO when WindowServer has no readable session.
BOOL MRGGetSessionState(BOOL * _Nullable onConsole, BOOL * _Nullable screenLocked);

/// Dynamically loads and invokes SACLockScreenImmediate() from login.framework.
/// Returns NO if the private framework or symbol is unavailable so callers can fall back.
BOOL MRGLockScreenImmediate(void);

NS_ASSUME_NONNULL_END
