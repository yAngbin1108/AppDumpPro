//
//  cy_compat.m
//  AppDump
//
//  旧版 RemoteCall API 在 Cyanide 实现之上的适配层。
//

#import "cy_compat.h"
#import <objc/runtime.h>

#pragma mark - RemotePointer

@implementation RemotePointer

- (instancetype)initWithSession:(RemoteCallSession *)session address:(uint64_t)addr {
    if ((self = [super init])) {
        _session = session;
        _address = addr;
    }
    return self;
}

- (NSString *)string {
    if (!_session || !_address) return nil;
    char buf[256] = {0};
    if (![_session remoteRead:_address to:buf size:sizeof(buf)]) return nil;
    return [NSString stringWithUTF8String:buf];
}

- (void)setString:(NSString *)string {
    if (!_session || !_address || !string) return;
    [_session remoteWriteString:_address value:string.UTF8String];
}

@end

#pragma mark - Legacy init / destroy

@implementation RemoteCallSession (LegacyCompat)

- (instancetype)initWithProcess:(NSString *)process useMigFilterBypass:(BOOL)bypass {
    return [self initWithProcess:process
              useMigFilterBypass:bypass
         firstExceptionTimeoutMS:3000];
}

// 旧接口名为 destroyRemoteCall，新版自带同名方法，这里不再重复定义，
// persistence.m 的调用会自动命中新版实现。

+ (NSString *)lastInitError {
    const char *d = remote_call_init_failure_description(remote_call_last_init_failure());
    return d ? [NSString stringWithUTF8String:d] : nil;
}

@end

#pragma mark - Subscript

@implementation RemoteCallSession (LegacySubscript)

- (RemotePointer *)objectAtIndexedSubscript:(uint64_t)addr {
    return [[RemotePointer alloc] initWithSession:self address:addr];
}

@end

#pragma mark - Variadic remote call

uint64_t cy_remote_call(RemoteCallSession *session, int timeout, const char *name,
                        void *fnptr, int argc, uint64_t *argv) {
    (void)fnptr;
    uint64_t a[8] = {0};
    for (int i = 0; i < argc && i < 8; i++) a[i] = argv[i];
    return [session doRemoteCallStableWithTimeout:timeout
                                     functionName:name
                                               x0:a[0] x1:a[1] x2:a[2] x3:a[3]
                                               x4:a[4] x5:a[5] x6:a[6] x7:a[7]];
}
