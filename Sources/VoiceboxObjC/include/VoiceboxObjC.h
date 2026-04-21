#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Thin Objective-C shim so Swift can survive APIs that raise
/// `NSException` — chief offender is
/// `-[AVAudioNode installTapOnBus:bufferSize:format:block:]`, which throws
/// when the underlying CoreAudio stream disagrees with the advertised
/// `AVAudioFormat` (e.g. no microphone attached, or microphone permission
/// not granted to the current binary). Swift's `try` does not catch
/// `NSException`, so without this shim an unhandled raise tears the
/// process down with SIGABRT.
@interface VBXExceptionCatcher : NSObject

/// Runs `block` inside an `@try` / `@catch`. Returns `nil` on success, or
/// an `NSError` wrapping the exception's `reason` on failure. Never
/// re-raises.
///
/// Exposed to Swift as `VBXExceptionCatcher.catching(_:)` — Swift renames
/// anything starting with `try` to avoid collision with the `try`
/// keyword, so we pin the name explicitly.
+ (nullable NSError *)catchingBlock:(NS_NOESCAPE void (^)(void))block
    NS_SWIFT_NAME(catching(_:));

@end

NS_ASSUME_NONNULL_END
