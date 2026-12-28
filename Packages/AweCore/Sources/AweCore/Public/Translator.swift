// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation

/// 用 Google 翻译把标题、评论、弹幕译成自己看得懂的语言。走 translate.googleapis.com 的公开网页接口，不要密钥。
/// 文字会发给 Google；结果按「目标语言 + 原文」缓存在内存里，同一句只问一次
@MainActor
@Observable
public final class Translator {
    public static let shared = Translator()

    public static let languages = ["vi", "en", "zh-CN", "zh-TW", "ja", "ko", "th", "id", "fr", "de", "es", "ru"]

    public var translatesTitles: Bool { didSet { save(translatesTitles, "translate.title") } }
    public var translatesComments: Bool { didSet { save(translatesComments, "translate.comment") } }
    public var translatesDanmaku: Bool { didSet { save(translatesDanmaku, "translate.danmaku") } }
    public var target: String { didSet { save(target, "translate.target"); cache.removeAll() } }
    /// 开关没开时，用户在菜单里手动点了翻译的那些原文
    public private(set) var forced: Set<String> = []

    @ObservationIgnored private var cache: [String: String?] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var inflight: [String: Task<String?, Never>] = [:]
    @ObservationIgnored private var backoffUntil = Date.distantPast
    @ObservationIgnored private var active = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let session: URLSession

    private init() {
        let d = UserDefaults.standard
        translatesTitles = d.object(forKey: "translate.title") as? Bool ?? true
        translatesComments = d.object(forKey: "translate.comment") as? Bool ?? true
        translatesDanmaku = d.object(forKey: "translate.danmaku") as? Bool ?? false
        target = d.string(forKey: "translate.target") ?? "vi"
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 12
        session = URLSession(configuration: c)
    }

    private func save(_ v: Any, _ key: String) { UserDefaults.standard.set(v, forKey: key) }

    public func toggleForced(_ text: String) {
        if forced.contains(text) { forced.remove(text) } else { forced.insert(text) }
    }

    /// 这段原文现在要不要翻译
    public func wants(_ text: String, auto: Bool) -> Bool { auto || forced.contains(text) }

    // MARK: 翻译

    /// 译文；原文已经是目标语言、没有可译的字、或网络不通时返回 nil
    public func translate(_ text: String) async -> String? {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (body, codes) = Self.split(source)
        guard Self.hasLetters(body) else { return nil }
        let key = target + "\u{1}" + source
        if let hit = cache[key] { return hit }
        if let running = inflight[key] { return await running.value }
        guard Date.now >= backoffUntil else { return nil }
        let to = target
        let task = Task { [self] () -> String? in
            await acquire()
            defer { release() }
            guard let out = await request(body, to: to) else { return nil }
            guard out != body else { return nil }
            return codes.isEmpty ? out : out + " " + codes.joined()
        }
        inflight[key] = task
        let result = await task.value
        inflight[key] = nil
        if to == target, !(result == nil && Date.now < backoffUntil) { remember(key, result) }
        return result
    }

    /// 弹幕一批一批来：合成一次请求，行数对不上就退回逐条。返回和输入一一对应
    public func translate(lines: [String]) async -> [String?] {
        var out = [String?](repeating: nil, count: lines.count)
        var pending: [(Int, String)] = []
        for (i, l) in lines.enumerated() {
            let s = l.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.hasLetters(Self.split(s).0) else { continue }
            if let hit = cache[target + "\u{1}" + s] { out[i] = hit } else { pending.append((i, s)) }
        }
        var start = 0
        while start < pending.count {
            var end = start, size = 0
            while end < pending.count, end - start < 40, size + pending[end].1.count < 3000 { size += pending[end].1.count + 1; end += 1 }
            end = max(end, start + 1)
            let chunk = Array(pending[start..<end]); start = end
            let to = target
            let flat = chunk.map { Self.split($0.1).0.replacingOccurrences(of: "\n", with: " ") }
            await acquire()
            let got = guardedBackoff() ? nil : await request(flat.joined(separator: "\n"), to: to)
            release()
            let parts = got?.components(separatedBy: "\n")
            if let parts, parts.count == chunk.count, to == target {
                for (n, item) in chunk.enumerated() {
                    let (body, codes) = Self.split(item.1)
                    let t = parts[n].trimmingCharacters(in: .whitespaces)
                    let v: String? = t == body || t.isEmpty ? nil : (codes.isEmpty ? t : t + " " + codes.joined())
                    out[item.0] = v
                    remember(to + "\u{1}" + item.1, v)
                }
            } else if to == target {
                for item in chunk { out[item.0] = await translate(item.1) }
            }
        }
        return out
    }

    private func guardedBackoff() -> Bool { Date.now < backoffUntil }

    private func remember(_ key: String, _ value: String?) {
        if cache.updateValue(value, forKey: key) == nil { order.append(key) }
        if order.count > 3000 { for k in order.prefix(500) { cache[k] = nil }; order.removeFirst(500) }
    }

    // MARK: 请求

    private func request(_ text: String, to: String) async -> String? {
        var c = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        c.queryItems = [.init(name: "client", value: "gtx"), .init(name: "sl", value: "auto"), .init(name: "tl", value: to), .init(name: "dt", value: "t"), .init(name: "dj", value: "0")]
        var r = URLRequest(url: c.url!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        r.httpBody = ("q=" + (text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).data(using: .utf8)
        do {
            let (data, resp) = try await session.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [Any],
                  let segments = root.first as? [Any] else { backoffUntil = .now + 20; return nil }
            if root.count > 2, let src = root[2] as? String, Self.base(src) == Self.base(to) { return text }
            return segments.compactMap { ($0 as? [Any])?.first as? String }.joined()
        } catch {
            if (error as? URLError)?.code != .cancelled { backoffUntil = .now + 20 }
            return nil
        }
    }

    private func acquire() async {
        if active < 4 { active += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { active -= 1 } else { waiters.removeFirst().resume() }
    }

    // MARK: 文本

    private static func base(_ code: String) -> String { code.lowercased().split(separator: "-").first.map(String.init) ?? code }

    nonisolated(unsafe) private static let emoticon = #/\[[^\[\]\s]{1,8}\]/#

    /// 抖音表情 [捂脸] 翻出来会变形：先摘出来，译完接在后面
    private static func split(_ s: String) -> (String, [String]) {
        guard s.contains("[") else { return (s, []) }
        let codes = s.matches(of: emoticon).map { String($0.output) }
        return (s.replacing(emoticon, with: "").trimmingCharacters(in: .whitespacesAndNewlines), codes)
    }

    private static func hasLetters(_ s: String) -> Bool { s.contains { $0.isLetter } }
}
