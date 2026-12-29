import Foundation

public struct Release: Sendable {
    public var version: String
    public var dmg: URL
    public var sha256: String
}

/// GitHub Releases에서 최신 버전을 확인한다. 보내는 정보는 없고 공개 주소를 읽기만 한다.
public enum Updates {
    public static let page = URL(string: "https://github.com/lifeisgenie/openstack-cluster-setup/releases/latest")!
    private static let api = URL(string: "https://api.github.com/repos/lifeisgenie/openstack-cluster-setup/releases/latest")!

    /// "v0.3.0" 또는 "0.3.0" → [0, 3, 0]. 그 밖의 형식은 nil.
    static func parse(_ s: String) -> [Int]? {
        let parts = (s.hasPrefix("v") ? String(s.dropFirst()) : s).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return (1...4).contains(parts.count) && parts.allSatisfy { ($0 ?? -1) >= 0 } ? parts.map { $0! } : nil
    }

    public static func isNewer(_ a: String, than b: String) -> Bool {
        guard var x = parse(a), var y = parse(b) else { return false }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }

    /// 최신 정식 버전 (초안과 사전 공개판은 GitHub가 제외한다)
    public static func latest() async throws -> String { try version(await fetch()) }

    /// 최신 버전과 그 DMG의 주소, 체크섬
    public static func release() async throws -> Release { try release(await fetch()) }

    static func version(_ j: [String: Any]) throws -> String {
        guard let v = (j["tag_name"] as? String).flatMap(parse) else { throw failed }
        return v.map(String.init).joined(separator: ".")
    }

    public static func release(_ j: [String: Any]) throws -> Release {
        let v = try version(j)
        let digest = "sha256:"
        for a in j["assets"] as? [[String: Any]] ?? [] {
            guard let u = a["browser_download_url"] as? String, u.hasPrefix(downloads), u.hasSuffix(".dmg"), let url = URL(string: u),
                  let d = a["digest"] as? String, d.hasPrefix(digest) else { continue }
            return Release(version: v, dmg: url, sha256: String(d.dropFirst(digest.count)))
        }
        throw AppError("\(v) 버전의 설치 파일을 찾지 못했습니다. 다운로드 페이지에서 확인하세요.")
    }

    private static let downloads = "https://github.com/lifeisgenie/openstack-cluster-setup/releases/download/"
    private static let failed = AppError("GitHub에서 최신 버전을 확인하지 못했습니다. 잠시 뒤 다시 시도하세요.")

    private static func fetch() async throws -> [String: Any] {
        var r = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("openstack-cluster-setup", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw failed }
        return j
    }
}
