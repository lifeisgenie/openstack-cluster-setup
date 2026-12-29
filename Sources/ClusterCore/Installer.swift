import CryptoKit
import Foundation

/// 새 버전 DMG를 받아 지금 앱과 바꾼다. 확인이 하나라도 어긋나면 원래 앱은 그대로 둔다.
public enum Installer {
    public static let bundleID = "io.github.lifeisgenie.openstack-cluster-setup"

    /// 앱을 바꿀 수 없는 위치면 그 이유
    public static func blocker(_ app: URL) -> String? {
        let p = app.path
        if app.pathExtension != "app" { return "앱으로 실행한 상태가 아니라서 업데이트할 수 없습니다." }
        if p.hasPrefix("/Volumes/") || p.contains("/AppTranslocation/") {
            return "앱을 응용 프로그램 폴더로 옮긴 뒤 거기서 열어야 업데이트할 수 있습니다."
        }
        let fm = FileManager.default
        if !fm.isWritableFile(atPath: app.deletingLastPathComponent().path) || !fm.isWritableFile(atPath: p) {
            return "\(app.deletingLastPathComponent().path)에 있는 앱을 바꿀 권한이 없습니다. 다운로드 페이지에서 직접 받아 주세요."
        }
        return nil
    }

    public static func download(_ r: Release) async throws -> URL {
        let (tmp, resp) = try await URLSession.shared.download(from: r.dmg)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw AppError("새 버전을 내려받지 못했습니다. 잠시 뒤 다시 시도하세요.") }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("ocs-update-\(UUID().uuidString).dmg")
        try FileManager.default.moveItem(at: tmp, to: f)
        return f
    }

    public static func install(dmg: URL, sha256: String, version: String, over app: URL) async throws {
        if let b = blocker(app) { throw AppError(b) }
        let hash = SHA256.hash(data: try Data(contentsOf: dmg)).map { String(format: "%02x", $0) }.joined()
        guard hash == sha256 else { throw AppError("내려받은 파일이 GitHub에 올라온 파일과 다릅니다. 업데이트하지 않았습니다.") }

        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("ocs-mount-\(UUID().uuidString)")
        // 같은 디스크에 복사해 두어야 마지막 교체가 한 번에 끝난다.
        let stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: stage) }
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try await tool("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", mount.path, dmg.path])
        let new = stage.appendingPathComponent(app.lastPathComponent)
        let copied: Result<Void, Error>
        do {
            guard let src = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" })
            else { throw AppError("DMG 안에서 앱을 찾지 못했습니다.") }
            try await tool("/usr/bin/ditto", [src.path, new.path])
            copied = .success(())
        } catch { copied = .failure(error) }
        for args in [["detach", "-quiet", mount.path], ["detach", "-quiet", "-force", mount.path]] {
            if (try? await tool("/usr/bin/hdiutil", args)) != nil { try? fm.removeItem(at: mount); break }
        }
        try copied.get()

        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID, info?["CFBundleShortVersionString"] as? String == version
        else { throw AppError("DMG 안의 앱이 \(version) 버전이 아닙니다. 업데이트하지 않았습니다.") }
        do { try await tool("/usr/bin/codesign", ["--verify", "--strict", new.path]) }
        catch { throw AppError("새 앱의 서명이 올바르지 않습니다. 업데이트하지 않았습니다.") }
        do { _ = try fm.replaceItemAt(app, withItemAt: new) }
        catch { throw AppError("앱을 바꾸지 못했습니다. 다운로드 페이지에서 직접 받아 주세요.\n\(error.localizedDescription)") }
    }

    /// 지금 앱이 끝나기를 기다렸다가 새 앱을 연다.
    public static func relaunchAfterExit(_ app: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh",
                       String(ProcessInfo.processInfo.processIdentifier), app.path]
        try p.run()
    }

    private static func tool(_ exe: String, _ args: [String]) async throws {
        let r = try await Proc.run(exe, args)
        guard r.code == 0 else { throw AppError("업데이트를 준비하지 못했습니다. \(r.err.suffix(300))") }
    }
}
