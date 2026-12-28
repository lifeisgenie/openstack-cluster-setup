import ClusterCore
import Security
import SwiftUI

/// 앱 버전이 바뀌면(임시 서명) macOS가 접근을 허용할지 묻고, 답할 때까지 호출이 멈춘다.
/// 메인 스레드에서 부르면 창까지 멈추므로 반드시 백그라운드에서 부른다.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "OpenStackClusterSetup", kSecAttrAccount as String: account]
    }
    static func load(_ account: String) -> String? {
        var q = query(account), r: CFTypeRef?
        q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }
    static func save(_ account: String, _ password: String) {
        delete(account)
        var q = query(account)
        q[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
}

struct SavedServer: Codable, Identifiable, Equatable {
    var login: Login
    var cloud: CloudEnv?
    var id: String { login.id }
}

enum Store {
    static func load<T: Decodable>(_ key: String, _: T.Type) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    static func save<T: Encodable>(_ key: String, _ v: T) {
        UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key)
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase { case login, openrc, main }
    enum Page: Hashable { case create, environments, transfer }
    struct Build {
        var plan: Plan
        var steps: [StepState]
        var running = true
        var cancelling = false
        var error: String?
        var cleaned: String?
    }

    @Published var phase = Phase.login
    @Published var page = Page.create
    @Published var busy: String?
    @Published var error: AppError?
    @Published var servers: [SavedServer] = Store.load("servers", [SavedServer].self) ?? []
    @Published var openrcs: [String] = []
    @Published var cloud = CloudEnv(openrc: "")
    @Published var inventory = Inventory()
    @Published var spec: SetupSpec? { didSet { if let spec, let k = specKey(spec.mode) { Store.save(k, spec) } } }
    @Published var rootPassword = ""
    @Published var build: Build?

    private(set) var ssh: SSHSession?
    private var os: OpenStack?
    private var buildTask: Task<Void, Never>?
    var login: Login? { ssh?.login }

    private func specKey(_ m: Mode) -> String? { login.map { "spec.\($0.id).\(m.rawValue)" } }

    func perform(_ label: String, _ body: @escaping () async throws -> Void) {
        guard busy == nil else { return }
        busy = label
        Task {
            do { try await body() } catch { self.error = error as? AppError ?? AppError(error.localizedDescription) }
            busy = nil
        }
    }

    // MARK: 업데이트

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    @Published var newVersion: String?
    @Published var updateMessage: String?

    /// 앱을 켤 때는 하루 한 번만, 실패해도 조용히 넘어간다. 메뉴에서 누르면 바로 확인하고 결과를 알린다.
    func checkUpdate(manual: Bool) {
        let d = UserDefaults.standard
        func offer(_ v: String) { if Updates.isNewer(v, than: Self.version) { newVersion = v } }
        if !manual {
            if let known = d.string(forKey: "latestVersion") { offer(known) }
            if let last = d.object(forKey: "updateCheckedAt") as? Date, (0..<86400).contains(Date().timeIntervalSince(last)) { return }
        }
        Task {
            do {
                let v = try await Updates.latest()
                d.set(v, forKey: "latestVersion")
                d.set(Date(), forKey: "updateCheckedAt")
                offer(v)
                if manual, newVersion == nil { updateMessage = "최신 버전(\(Self.version))을 쓰고 있습니다." }
            } catch {
                if manual { updateMessage = error.localizedDescription }
            }
        }
    }

    // MARK: 접속

    func connect(_ login: Login, password: String, remember: Bool) {
        perform("\(login.host)에 로그인하는 중…") { [self] in
            let s = try SSHSession(login)
            do { try await s.connect(password: password) } catch { s.close(); throw error }
            ssh = s
            let old = servers.first { $0.id == login.id }
            servers.removeAll { $0.id == login.id }
            servers.insert(SavedServer(login: login, cloud: old?.cloud), at: 0)
            Store.save("servers", servers)
            Task.detached {
                if !remember { Keychain.delete(login.id) }
                else if Keychain.load(login.id) != password { Keychain.save(login.id, password) }
            }
            openrcs = (try? await OpenStack.findOpenrc(s)) ?? []
            cloud = old?.cloud ?? CloudEnv(openrc: openrcs.first ?? "")
            phase = .openrc
        }
    }

    func forget(_ s: SavedServer) {
        servers.removeAll { $0.id == s.id }
        Store.save("servers", servers)
        Task.detached { Keychain.delete(s.id) }
    }

    func useCloud() {
        guard let ssh else { return }
        perform("OpenStack 정보를 읽는 중…") { [self] in
            let o = OpenStack(ssh: ssh, env: cloud)
            inventory = try await o.inventory()
            os = o
            remember(cloud)
            spec = nil; build = nil; page = .create
            phase = .main
        }
    }

    func disconnect() {
        guard build?.running != true else { return }
        ssh?.close(); ssh = nil; os = nil
        spec = nil; build = nil; rootPassword = ""
        inventory = Inventory()
        phase = .login
    }

    /// 이후의 모든 조회와 생성이 이 프로젝트에서 실행된다.
    func switchProject(_ id: String) {
        guard let ssh, id != inventory.projectID, build?.running != true else { return }
        perform("프로젝트를 바꾸는 중…") { [self] in
            var c = cloud
            c.projectID = id
            let o = OpenStack(ssh: ssh, env: c)
            let inv = try await o.inventory()   // 실패하면 이전 프로젝트를 그대로 쓴다.
            os = o; cloud = c; inventory = inv
            spec = spec.map(inv.pruned)
            remember(c)
        }
    }

    private func remember(_ c: CloudEnv) {
        guard let i = servers.firstIndex(where: { $0.id == login?.id }) else { return }
        servers[i].cloud = c
        Store.save("servers", servers)
    }

    func refresh() {
        guard let os else { return }
        perform("새로 고치는 중…") { [self] in inventory = try await os.inventory() }
    }

    // MARK: 만들기

    func choose(_ m: Mode) {
        let saved = specKey(m).flatMap { Store.load($0, SetupSpec.self) }
        spec = inventory.pruned(saved ?? SetupSpec(mode: m))
    }

    func startBuild() {
        guard let os, let spec, build?.running != true else { return }
        perform("이름과 쿼터를 다시 확인하는 중…") { [self] in
            // 화면을 보는 동안 다른 사람이 만들었을 수 있으므로 직전에 다시 검사한다.
            inventory = try await os.inventory()
            let problems = inventory.validate(spec)
            guard problems.isEmpty else { throw AppError(problems.joined(separator: "\n")) }
            let plan = Plan(spec), pw = rootPassword.isEmpty ? nil : rootPassword
            build = Build(plan: plan, steps: OpenStack.steps(plan))
            buildTask = Task {
                do {
                    try await os.build(plan, rootPassword: pw) { name, status, note in
                        Task { @MainActor in self.update(name, status, note) }
                    }
                } catch is CancellationError {
                    build?.error = "사용자가 중단했습니다."
                } catch { build?.error = error.localizedDescription }
                if let inv = try? await os.inventory() { inventory = inv }
                build?.running = false
            }
        }
    }

    private func update(_ name: String, _ status: StepState.Status, _ note: String) {
        guard let i = build?.steps.firstIndex(where: { $0.id == name }) else { return }
        build?.steps[i].status = status
        build?.steps[i].note = note
    }

    func cancelBuild() { build?.cancelling = true; buildTask?.cancel() }

    func cleanBuild() {
        guard let os, let run = build?.plan.runID else { return }
        perform("이번에 만든 리소스를 지우는 중…") { [self] in
            let n = try await os.deleteRun(run)
            inventory = try await os.inventory()
            build?.cleaned = "이번 실행에서 만든 리소스 \(n)개를 지웠습니다."
        }
    }

    func delete(_ rs: [Resource]) {
        guard let os else { return }
        perform("지우는 중… VM 종료를 기다리느라 몇 분 걸릴 수 있습니다.") { [self] in
            var failure: Error?
            do { try await os.delete(rs) } catch { failure = error }
            inventory = try await os.inventory()
            if let failure { throw failure }
        }
    }
}
