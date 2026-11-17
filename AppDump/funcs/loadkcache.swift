//
//  loadkcache.swift
//  AppDump
//
//  内核缓存的"用缓存优先"入口。
//
//  dlkcache() 的语义是"文件存在就用缓存、不存在才联网下载"，全程不删缓存、
//  不碰内核。这里在外面包一层：Documents/kernelcache 已存在时直接复用，
//  避免每次都发起网络请求。
//

import Foundation

/// 优先使用已缓存的内核缓存（Documents/kernelcache）。
/// - Returns: 是否能解析出 offset（决定 mgr.hasOffsets）。
func loadkernelcache() -> Bool {
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    let kc = docs?.appendingPathComponent("kernelcache").path

    if let kc, FileManager.default.fileExists(atPath: kc) {
        globallogger.log("(kc) cached kernelcache present, using it (no preboot / no download)")
        return dlkcache()          // 内部走 "using cached kernelcache" -> resolvekernoffsets
    }

    // 没有缓存：直接交给 dlkcache() 走纯网络获取（grab_kernelcache）。
    // 不再调用 fetchkcache() —— 它靠改写内核 vnode 指针借道读缓存，
    // 属于脆弱内核写操作，已由网络下载完全取代。
    globallogger.log("(kc) no cached kernelcache, fetching over network via dlkcache()")
    return dlkcache()
}
