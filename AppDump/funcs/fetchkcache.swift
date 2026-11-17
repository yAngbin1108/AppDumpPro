//
//  fetchkcache.swift
//  AppDump
//
//  Created by ruter on 12.05.26.
//

import Foundation

func syskcpath() -> String? {
    guard let hash = getbmhash() else { return nil }
    return "/private/preboot/\(hash)/System/Library/Caches/com.apple.kernelcaches/kernelcache"
}

func appdumpkcpath() -> String? {
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
    return docs.appendingPathComponent("kernelcache").path
}

/// vnode 重定向（`vn_fileredirect`）会直接改写内核对象里 fileglob / vnode 的
/// 指针，把一个不存在的路径 open 成系统内核缓存。
///
/// 这条路径按**实际运行的系统版本**决定启用与否：
///   • iOS 18+ / 26+ —— 验证可用，允许。
///   • iOS 17.x（xnu-10063，T8120）—— 实测会让内核直接 panic，
///     现象是点"获取内核缓存"后设备立刻黑屏重启，因此禁止。
/// 17.x 上改由 `dlkcache()` 的 ipsw.me 网络区间下载兜底（纯 HTTP，不碰内核）。


func fetchkcache() -> Bool {
    // ── 已停用 ────────────────────────────────────────────────────────
    //
    // 本函数通过 vn_fileredirect() 改写内核 vnode/fileglob 指针，把不存在的路径
    // "借道"成系统内核缓存来读。这是与具体 xnu 构建强相关的脆弱内核写操作，
    // 一旦目标路径或偏移假设不成立就是内核野指针访问 → panic 重启。
    //
    // 而 dlkcache() 用 grab_kernelcache() 走纯网络就能拿到匹配当前设备的
    // kernelcache（已在 iOS 17.5.1 与 18.4.1 实测成功），完全不需要碰内核。
    // 因此保留函数签名（避免改动调用方），但直接返回 false。
    globallogger.log("(fetchkcache) 已停用：改由 dlkcache() 走纯网络获取内核缓存")
    return false
}
