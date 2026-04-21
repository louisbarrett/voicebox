#import "VoiceboxObjC.h"

NSString *const VBXExceptionCatcherErrorDomain = @"run.azai.voicebox.ExceptionCatcher";

@implementation VBXExceptionCatcher

+ (nullable NSError *)catchingBlock:(NS_NOESCAPE void (^)(void))block {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        NSString *reason = exception.reason ?: exception.name ?: @"Unknown Objective-C exception";
        NSMutableDictionary<NSErrorUserInfoKey, id> *info = [NSMutableDictionary dictionary];
        info[NSLocalizedDescriptionKey] = reason;
        if (exception.name) {
            info[@"ExceptionName"] = exception.name;
        }
        if (exception.userInfo) {
            info[@"ExceptionUserInfo"] = exception.userInfo;
        }
        return [NSError errorWithDomain:VBXExceptionCatcherErrorDomain
                                   code:1
                               userInfo:info];
    }
}

@end
