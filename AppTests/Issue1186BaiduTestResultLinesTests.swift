import AppKit
import Testing
import MadoApplication

// State 35, section=capture&scroll=ocr&case=<name>. D1 copy, D2 runtime fit, D3 result slot.
struct BaiduLine1186: Sendable, CustomTestStringConvertible {
    let name: String
    let result: BaiduRecognitionTestResult
    let status: CloudRecognitionTestStatus
    let en: String
    let zh: String
    var testDescription: String { name }
}

private let lines1186: [BaiduLine1186] = [
    .init(name: "auth", result: .authenticationFailed, status: .authenticationFailed,
          en: "Authentication failed. Check the API Key and Secret Key.", zh: "身份验证未通过，请检查 API Key 和 Secret Key。"),
    .init(name: "permission", result: .noPermission, status: .noPermission,
          en: "No permission. Check that “General Text Recognition” is enabled in the Baidu AI Cloud console.",
          zh: "没有文字识别权限，请到百度智能云控制台检查应用是否已开通「通用文字识别」。"),
    .init(name: "quota", result: .quotaLimitReached, status: .quotaLimitReached,
          en: "Quota limit reached. Check the Baidu AI Cloud console.", zh: "调用额度已达上限，请到百度智能云控制台检查。"),
    .init(name: "rate", result: .tooManyRequests, status: .tooManyRequests,
          en: "Too many requests. Try again in a moment.", zh: "请求过于频繁，请稍后重试。"),
    .init(name: "unreachable", result: .baiduUnreachable, status: .baiduUnreachable,
          en: "Can’t reach Baidu’s service. Check the network or try again.", zh: "无法连接到百度服务，请检查网络或稍后重试。"),
    .init(name: "offline", result: .offline, status: .offline,
          en: "Can't connect to the internet. Check the network and try again.", zh: "无法联网，请检查网络后重试。"),
]

@MainActor @Test(.timeLimit(.minutes(2)), arguments: lines1186)
func issue1186D0StaticCopyRejectsGenericFailure(_ item: BaiduLine1186) {
    #expect(CloudRecognitionSettingsGroup.message(item.status) == item.en)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: lines1186, ["zh-Hans", "en"])
func issue1186D1D2D3EachFailureLineMatchesState35AndFits(_ item: BaiduLine1186, _ locale: String) async throws {
    let catalog = try captureCatalog(locale)
    #expect(CloudRecognitionSettingsGroup.message(item.status) == item.en)
    #expect(catalog[item.en] == (locale == "en" ? item.en : item.zh))
    #expect(!item.en.contains("⚠") && !item.zh.contains("⚠"))
    let f = try await fixture1185(locale)
    defer { f.panel.window.close() }
    await f.runner.set(item.result)
    try f.click("settings.capture.ocr-test")
    let expected = "⚠ " + (locale == "en" ? item.en : item.zh)
    try await waitUntil { (try? f.line) == expected }
    let status = try f.status, test = try f.test, remove = try f.remove
    #expect(status.accessibilityLabel() == expected)
    let keysHint = try f.view("settings.capture.ocr-keys-hint")
    let fallback = try f.view("settings.capture.ocr-fallback-hint")
    #expect(status.frame.minY >= max(test.frame.maxY, remove.frame.maxY, keysHint.frame.maxY))
    #expect(fallback.frame.minY >= status.frame.maxY)
    expectLabelFits(status, "issue1186-\(item.name)", locale)
    expectInsideGroup([status, fallback], try f.group)
}
