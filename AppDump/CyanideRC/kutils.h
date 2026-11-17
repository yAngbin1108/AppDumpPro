//
//  kutils.h  (shim)
//  AppDump
//
//  Cyanide 的 TaskRop 通过 kutils.h 访问进程/线程结构。
//  本仓库 utils.h 已提供绝大部分同名函数（是 blade 的超集），
//  这里只补 Cyanide 有、本仓库没有或名字不同的少数几个。
//  重复定义会报 "static declaration follows non-static declaration"，
//  所以已有的一律不再声明。
//

#ifndef CY_KUTILS_H
#define CY_KUTILS_H

#include <stdio.h>
#include <stdint.h>
#include <stdbool.h>
#include <unistd.h>
#include <mach/mach.h>

#import "utils.h"
#import "offsets.h"
#import "darksword.h"

// ── 仅补本仓库没有的 ──────────────────────────────────────────
static inline void kutils_reset_self_cache(void) { }

static inline const char* proc_get_p_name(uint64_t proc) {
    static char namebuf[33];
    memset(namebuf, 0, sizeof(namebuf));
    ds_kread(proc + off_proc_p_name, namebuf, 32);
    return namebuf;
}

// Cyanide 的 proc_find 是"按 pid 找 proc"，本仓库叫 procbypid
static inline uint64_t proc_find(pid_t pid) { return procbypid(pid); }

#endif /* CY_KUTILS_H */
