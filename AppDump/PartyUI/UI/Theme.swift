//
//  Theme.swift
//  AppDump
//
//  全局主题：深色渐变背景 + 玻璃卡片（Liquid Glass 风格）。
//  iOS 17 上没有原生 glassEffect（iOS 26+），用 ultraThinMaterial
//  毛玻璃 + 发丝边框近似同样的观感。
//

import SwiftUI

enum AppTheme {
    /// 卡片圆角
    static let cornerRadius: CGFloat = 14

    /// 背景渐变顶部颜色（固定头部用纯色，与渐变顶端无缝衔接）
    static let bgTopSolid = Color(red: 0.10, green: 0.11, blue: 0.16)

    /// 全局背景：深空蓝 → 纯黑 渐变
    static var background: some View {
        LinearGradient(
            colors: [
                bgTopSolid,
                Color(red: 0.05, green: 0.05, blue: 0.08),
                Color.black
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

extension View {
    /// 玻璃卡片：毛玻璃底 + 0.5pt 发丝边框
    func glassCard(cornerRadius: CGFloat = AppTheme.cornerRadius) -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
            )
    }

    /// List 透明化 + 全局渐变背景（scrollContentBackground 需要 iOS 16+，
    /// 本工程 deployment target 就是 16.0）
    func themedBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
    }
}
