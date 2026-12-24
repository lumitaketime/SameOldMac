import Foundation

/// 製書核心（SPEC 第 7 節的 M0～M8）。階段零只有版本資訊。
public enum InkbackCore {
    /// 版本號。要和 project.yml 的 MARKETING_VERSION 一致，GitHub Actions 會檢查。
    public static let version = "0.2.0"
}
