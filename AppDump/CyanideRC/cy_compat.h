//
//  cy_compat.h
//  AppDump
//
//  旧版 TaskRop/RemoteCall 的兼容层。
//
//  背景：本仓库原有一份 lara 版 RemoteCall（实例方法 + RemotePointer 下标语法），
//  persistence.m 依赖它。为了给降级功能引入 Cyanide 更完整的实现，同时避免
//  两套 RemoteCall 共存造成的 typedef / include guard / 符号冲突，
//  这里把旧 API 在 Cyanide 版之上做一层薄适配：
//
//      RemoteCall *proc = [[RemoteCall alloc] initWithProcess:...];
//      proc[addr].string = @"...";
//      RemoteArbCall(proc, fn, a, b, c);
//      [proc destroyRemoteCall];
//
//  实现全部转发到 CyRemoteCall 的 RemoteCallSession / r_session_* 系列。
//

#ifndef CY_COMPAT_H
#define CY_COMPAT_H

#import <Foundation/Foundation.h>
#import <stdint.h>

#import "CyRemoteCall.h"
#import "remote_objc.h"

/// 旧版 RemoteCall.h 里定义的共享内存描述符，
/// TaskRop/vm.h 的 vmmapremotepage() 返回值依赖它。
struct vmshmem {
    uint64_t port;
    uint64_t remoteAddress;
    uint64_t localAddress;
    bool     used;
};

/// 旧 API 的 "RemoteCall *" 在新实现里统一用 RemoteCallSession
typedef RemoteCallSession RemoteCall;

/// 远程指针（旧 API 的 proc[addr]）
@interface RemotePointer : NSObject
@property(nonatomic, strong, readonly) RemoteCallSession *session;
@property(nonatomic, readonly) uint64_t address;
@property(nonatomic, copy) NSString *string;
- (instancetype)initWithSession:(RemoteCallSession *)session address:(uint64_t)addr;
@end

// 旧 API 的初始化 / 销毁
@interface RemoteCallSession (LegacyCompat)
- (instancetype)initWithProcess:(NSString *)process useMigFilterBypass:(BOOL)bypass;
- (int)destroyRemoteCall;
+ (NSString *)lastInitError;
@property(nonatomic, readonly) uint64_t trojanMem;
@end

// 旧 API 的下标语法：proc[addr]
@interface RemoteCallSession (LegacySubscript)
- (RemotePointer *)objectAtIndexedSubscript:(uint64_t)addr;
@end

// 旧 API 的远程调用宏（转发到 cy_remote_call，内部填 x0..x7）
uint64_t cy_remote_call(RemoteCallSession *session, int timeout, const char *name,
                        void *fnptr, int argc, uint64_t *argv);

#define RemoteArbCall(instance, _pc, ...) \
    cy_remote_call((instance), 5, #_pc, (void *)(_pc), \
        (int)(sizeof((uint64_t[]){__VA_ARGS__})/sizeof(uint64_t)), \
        (uint64_t[]){__VA_ARGS__})

#define RemoteArbCallWithTimeout(timeout, instance, _pc, ...) \
    cy_remote_call((instance), (timeout), #_pc, (void *)(_pc), \
        (int)(sizeof((uint64_t[]){__VA_ARGS__})/sizeof(uint64_t)), \
        (uint64_t[]){__VA_ARGS__})

#endif /* CY_COMPAT_H */
