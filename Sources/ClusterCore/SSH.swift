import Foundation

public struct AppError: LocalizedError, Sendable {
    public var message: String
    /// 저장된 호스트 키가 바뀐 경우 그 호스트
    public var changedHostKey: String?
    public init(_ m: String, changedHostKey: String? = nil) { message = m; self.changedHostKey = changedHostKey }
    public var errorDescription: String? { message }
}

public struct ProcResult: Sendable {
    public var code: Int32
    public var out: String
    public var err: String
}

enum Proc {
    private final class Box: @unchecked Sendable { var data = Data(); var timedOut = false }

    /// 외부 명령 실행. 블로킹 작업은 전부 GCD 스레드에서 한다.
    static func run(_ exe: String, _ args: [String], stdin: String? = nil, env: [String: String] = [:],
                    timeout: TimeInterval = 120) async throws -> ProcResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                let p = Process(), o = Pipe(), e = Pipe()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
                p.standardOutput = o
                p.standardError = e
                let i = stdin.map { _ in Pipe() }
                p.standardInput = i ?? FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(throwing: error); return }

                let ob = Box(), eb = Box(), g = DispatchGroup()
                DispatchQueue.global().async(group: g) { ob.data = o.fileHandleForReading.readDataToEndOfFile() }
                DispatchQueue.global().async(group: g) { eb.data = e.fileHandleForReading.readDataToEndOfFile() }
                if let i, let stdin {
                    DispatchQueue.global().async(group: g) {
                        try? i.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
                        try? i.fileHandleForWriting.close()
                    }
                }
                let kill = DispatchWorkItem { ob.timedOut = true; p.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
                p.waitUntilExit()
                kill.cancel()
                g.wait()
                if ob.timedOut {
                    cont.resume(throwing: AppError("응답이 \(Int(timeout))초 동안 없어 중단했습니다."))
                } else {
                    cont.resume(returning: ProcResult(code: p.terminationStatus, out: String(decoding: ob.data, as: UTF8.self),
                                                      err: String(decoding: eb.data, as: UTF8.self)))
                }
            }
        }
    }
}

public struct Login: Codable, Hashable, Identifiable, Sendable {
    public var host: String
    public var port: Int
    public var user: String
    public var id: String { "\(user)@\(host):\(port)" }
    public init(host: String, port: Int = 22, user: String = "root") { self.host = host; self.port = port; self.user = user }

    public func check() throws {
        // '-'로 시작하는 값이 ssh 옵션으로 해석되지 않게 한다.
        guard host.range(of: "^[A-Za-z0-9][A-Za-z0-9.:-]*$", options: .regularExpression) != nil else { throw AppError("서버 주소를 확인하세요.") }
        guard user.range(of: "^[A-Za-z_][A-Za-z0-9_.-]*$", options: .regularExpression) != nil else { throw AppError("계정 이름을 확인하세요.") }
        guard (1...65535).contains(port) else { throw AppError("포트 번호를 확인하세요.") }
    }
}

/// macOS 기본 ssh로 연결 하나를 열어 두고(ControlMaster) 모든 명령이 그 연결을 같이 쓴다.
public final class SSHSession: @unchecked Sendable {
    public let login: Login
    private let dir: URL
    private let master = Process()
    private var control: String { dir.appendingPathComponent("cm").path }

    /// 앱 전용 known_hosts. 사용자의 ~/.ssh는 건드리지 않는다.
    static let knownHosts: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenStackClusterSetup")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("known_hosts")
    }()
    /// 처음 보는 서버의 키는 저장하고, 저장된 키와 달라지면 거부한다.
    /// ssh는 UserKnownHostsFile을 공백으로 나누므로 경로를 따옴표로 감싼다.
    private static var common: [String] {
        ["-F", "/dev/null", "-o", "UserKnownHostsFile=\"\(knownHosts.path)\"", "-o", "GlobalKnownHostsFile=/dev/null",
         "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
         "-o", "NumberOfPasswordPrompts=1", "-o", "PubkeyAuthentication=no",
         "-o", "PreferredAuthentications=keyboard-interactive,password"]
    }

    public init(_ login: Login) throws {
        try login.check()
        self.login = login
        dir = try Self.privateDir()
    }

    private static func privateDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("ocs-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return d
    }

    /// 비밀번호를 명령줄이나 환경 변수에 노출하지 않고 ssh에 넘긴다. 본인만 읽을 수 있는 파일이고 로그인이 끝나면 지운다.
    private static func withAskpass<T>(_ password: String, _ body: ([String: String]) async throws -> T) async throws -> T {
        let d = try privateDir()
        defer { try? FileManager.default.removeItem(at: d) }
        let secret = d.appendingPathComponent("s"), script = d.appendingPathComponent("askpass")
        FileManager.default.createFile(atPath: secret.path, contents: Data((password + "\n").utf8), attributes: [.posixPermissions: 0o600])
        FileManager.default.createFile(atPath: script.path, contents: Data("#!/bin/sh\nexec /bin/cat \"${0%/*}/s\"\n".utf8),
                                       attributes: [.posixPermissions: 0o700])
        return try await body(["SSH_ASKPASS": script.path, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0"])
    }

    public func connect(password: String) async throws {
        try await Self.withAskpass(password) { env in
            let log = dir.appendingPathComponent("log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            master.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            master.arguments = Self.common + ["-M", "-N", "-S", control, "-p", String(login.port), "-l", login.user, "--", login.host]
            master.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
            master.standardInput = FileHandle.nullDevice
            master.standardOutput = FileHandle.nullDevice
            master.standardError = try FileHandle(forWritingTo: log)
            try master.run()
            for _ in 0..<150 {
                if !master.isRunning {
                    throw Self.explain((try? String(contentsOf: log, encoding: .utf8)) ?? "", host: login.host, port: login.port)
                }
                if FileManager.default.fileExists(atPath: control) { return }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            close()
            throw AppError("\(login.host) 로그인이 30초 안에 끝나지 않았습니다.")
        }
    }

    public var isConnected: Bool { master.isRunning }

    public func close() {
        if master.isRunning { master.terminate() }
        try? FileManager.default.removeItem(at: dir)
    }

    private var viaMaster: [String] { ["-F", "/dev/null", "-S", control, "-o", "BatchMode=yes", "-p", String(login.port), "-l", login.user] }

    /// 스크립트를 stdin으로 보내 로그인 셸에서 실행한다. 비밀번호 같은 값이 서버의 프로세스 목록에 보이지 않는다.
    public func run(_ script: String, timeout: TimeInterval = 180) async throws -> ProcResult {
        guard master.isRunning else { throw AppError("서버와의 연결이 끊겼습니다. 다시 로그인하세요.") }
        // 로그인 셸의 환영 문구가 결과에 섞이지 않게 표식 뒤만 쓴다.
        let mark = "@@OCS-BEGIN@@"
        var r = try await Proc.run("/usr/bin/ssh", viaMaster + ["--", login.host, "bash -l -s"],
                                   stdin: "echo; echo '\(mark)'\n" + script + "\n", timeout: timeout)
        if let m = r.out.range(of: mark + "\n") { r.out = String(r.out[m.upperBound...]) }
        else if r.code == 0 { r.code = 255 }
        if r.code == 255, !master.isRunning { throw AppError("서버와의 연결이 끊겼습니다. 다시 로그인하세요.") }
        return r
    }

    /// 파일/폴더를 물리 서버를 거쳐(viaServer) 또는 Mac에서 바로 대상 VM으로 보낸다.
    public func upload(_ files: [URL], to t: Login, password: String, directory: String, viaServer: Bool) async throws {
        try t.check()
        guard directory.hasPrefix("/"), !directory.contains("\n") else { throw AppError("받을 폴더는 /로 시작하는 절대 경로로 적으세요.") }
        var opts = Self.common
        if viaServer {
            let proxy = ["/usr/bin/ssh"] + viaMaster + ["-W", "%h:%p", "--", login.host]
            opts += ["-o", "ProxyCommand=" + proxy.map { $0 == "%h:%p" ? $0 : Shell.quote($0) }.joined(separator: " ")]
        }
        let options = opts
        try await Self.withAskpass(password) { env in
            func go(_ exe: String, _ args: [String], _ timeout: TimeInterval) async throws {
                let r = try await Proc.run(exe, args, env: env, timeout: timeout)
                if r.code != 0 { throw Self.explain(r.err, host: t.host, port: t.port) }
            }
            try await go("/usr/bin/ssh", options + ["-p", String(t.port), "-l", t.user, "--", t.host, "mkdir -p -- " + Shell.quote(directory)], 60)
            let host = t.host.contains(":") ? "[\(t.host)]" : t.host
            try await go("/usr/bin/scp", options + ["-r", "-P", String(t.port), "--"] + files.map(\.path)
                         + ["\(t.user)@\(host):\(directory)/"], 3600)
        }
    }

    public static func forgetHostKey(_ host: String, port: Int) async {
        _ = try? await Proc.run("/usr/bin/ssh-keygen", ["-f", knownHosts.path, "-R", port == 22 ? host : "[\(host)]:\(port)"])
    }

    static func explain(_ err: String, host: String, port: Int) -> AppError {
        if err.contains("IDENTIFICATION HAS CHANGED") {
            return AppError("\(host)의 호스트 키가 저장된 것과 다릅니다. 서버를 다시 설치했거나 IP를 재사용했다면 정상이지만, 아니라면 다른 서버일 수 있습니다.",
                            changedHostKey: host)
        }
        if err.contains("Permission denied") { return AppError("\(host): 계정이나 비밀번호가 맞지 않거나, 이 계정의 비밀번호 로그인이 막혀 있습니다.") }
        if err.contains("timed out") || err.contains("No route") || err.contains("refused") {
            return AppError("\(host):\(port)에 연결할 수 없습니다. IP와 VPN, SSH 포트를 확인하세요.\n\(err.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200))")
        }
        return AppError(err.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600).description)
    }
}
