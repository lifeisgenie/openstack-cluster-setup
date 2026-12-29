import Foundation

public struct CloudEnv: Codable, Equatable, Sendable {
    public var openrc: String
    /// openrc 전에 실행할 명령. 예: source /opt/venv/bin/activate
    public var before: String
    /// nil이면 openrc에 적힌 프로젝트를 그대로 쓴다.
    public var projectID: String?
    public init(openrc: String, before: String = "", projectID: String? = nil) {
        self.openrc = openrc; self.before = before; self.projectID = projectID
    }
}

public struct StepState: Identifiable, Sendable {
    public enum Status: Sendable { case waiting, running, done, failed(String) }
    public var id: String   // 리소스 이름
    public var kind: String
    public var status: Status = .waiting
    public var note = ""
}

/// 물리 서버에서 openrc를 적용한 뒤 openstack CLI를 실행한다.
public final class OpenStack: Sendable {
    public let ssh: SSHSession
    public let env: CloudEnv
    public init(ssh: SSHSession, env: CloudEnv) { self.ssh = ssh; self.env = env }

    public static func findOpenrc(_ ssh: SSHSession) async throws -> [String] {
        let r = try await ssh.run("find \"$HOME\" /root /etc/kolla /etc/contrabass /opt /home -maxdepth 3 -type f -name '*openrc*' 2>/dev/null | sort -u | head -n 50; true", timeout: 40)
        return r.out.split(separator: "\n").map(String.init)
            .sorted { ($0.contains("contrabass") ? 0 : 1, $0) < ($1.contains("contrabass") ? 0 : 1, $1) }
    }

    private var prelude: String {
        // 포트, 볼륨, VM의 프로젝트가 서로 다르면 Nova가 PortNotUsable로 거부한다.
        // 그래서 명령마다가 아니라 여기서 한 번만 정하고, 모든 명령이 같은 프로젝트로 실행되게 한다.
        let scope = env.projectID.map {
            "unset OS_PROJECT_NAME OS_TENANT_NAME OS_TENANT_ID OS_PROJECT_DOMAIN_ID OS_PROJECT_DOMAIN_NAME OS_SYSTEM_SCOPE; export OS_PROJECT_ID=\(Shell.quote($0))"
        } ?? ""
        let path = env.openrc.hasPrefix("~/") ? "\"$HOME\"/" + Shell.quote(String(env.openrc.dropFirst(2))) : Shell.quote(env.openrc)
        return """
        export PYTHONWARNINGS=ignore
        \(env.before)
        [ -r \(path) ] || { echo "openrc 파일을 읽을 수 없습니다: "\(path) >&2; exit 90; }
        source \(path) </dev/null >/dev/null || { echo "openrc 적용에 실패했습니다." >&2; exit 90; }
        \(scope)
        command -v openstack >/dev/null || { echo "openstack 명령을 찾을 수 없습니다. 고급 설정의 '먼저 실행할 명령'에 가상환경 활성화 명령을 넣어 보세요." >&2; exit 91; }

        """
    }

    @discardableResult
    func sh(_ script: String, timeout: TimeInterval = 180) async throws -> String {
        let r = try await ssh.run(prelude + script, timeout: timeout)
        guard r.code == 0 else {
            let m = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError(m.isEmpty ? "명령이 실패했습니다 (코드 \(r.code))." : String(m.suffix(800)))
        }
        return r.out
    }

    public func inventory() async throws -> Inventory {
        // 인증 자체가 안 되면 항목마다 실패하기 전에 원인을 바로 보여준다.
        let id = try await currentProject()
        return try Inventory.parse(try await sh("OCS_PROJECT=\(Shell.quote(id))\n" + Inventory.script(Inventory.queries)), projectID: id)
    }

    /// 지금 openrc 설정으로 실제 발급된 토큰의 프로젝트
    func currentProject() async throws -> String {
        let id = try await sh("openstack token issue -f value -c project_id </dev/null", timeout: 60).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw AppError("openrc에 프로젝트가 지정돼 있지 않습니다. OS_PROJECT_NAME을 확인하세요.") }
        return id
    }

    func resources() async throws -> [Resource] {
        let q = Inventory.resourceQueries
        let id = try await currentProject()
        return Inventory.resources(try Inventory.sections(try await sh("OCS_PROJECT=\(Shell.quote(id))\n" + Inventory.script(q)), q).rows)
    }

    private func create(_ args: [String], before: String = "") async throws -> (id: String, json: [String: Any]) {
        let out = try await sh(before + Shell.join(args) + " </dev/null", timeout: 300)
        guard let j = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any],
              case let id = Inventory.str(j["id"]), !id.isEmpty
        else { throw AppError("응답에서 ID를 찾지 못했습니다: \(out.suffix(200))") }
        return (id, j)
    }

    // MARK: 생성

    public static func steps(_ plan: Plan) -> [StepState] {
        (plan.serverGroup.map { [StepState(id: $0.name, kind: "서버 그룹")] } ?? [])
            + plan.ports.map { StepState(id: $0.name, kind: "포트") } + plan.volumes.map { StepState(id: $0.name, kind: "볼륨") }
            + plan.vms.map { StepState(id: $0.name, kind: "VM") }
    }

    private actor IDs {
        var map: [String: String] = [:]
        func set(_ n: String, _ id: String) { map[n] = id }
    }

    /// 최대 4개씩 동시에 실행한다. 하나라도 실패하면 새 작업은 시작하지 않고, 진행 중이던 것까지만 마친다.
    private func each<T: Sendable>(_ items: [T], _ body: @escaping @Sendable (T) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { g in
            var it = items.makeIterator()
            for _ in 0..<4 { if let x = it.next() { g.addTask { try await body(x) } } }
            while try await g.next() != nil {
                try Task.checkCancellation()
                if let x = it.next() { g.addTask { try await body(x) } }
            }
        }
    }

    public func build(_ plan: Plan, rootPassword: String?, update: @escaping @Sendable (String, StepState.Status, String) -> Void) async throws {
        let ids = IDs()
        @Sendable func step(_ name: String, _ body: () async throws -> String) async throws {
            try Task.checkCancellation()
            update(name, .running, "")
            do { update(name, .done, try await body()) }
            catch { update(name, .failed(error.localizedDescription), ""); throw error }
        }
        @Sendable func makePort(_ p: PortPlan, _ vip: String?, group: String? = nil) async throws -> String {
            let r = try await create(Commands.port(p, plan: plan, vipIP: vip, groupID: group))
            await ids.set(p.name, r.id)
            return Inventory.findIPs(r.json["fixed_ips"]).first ?? (p.role.hasIP ? "" : "IP 없음")
        }

        // 1. 서버 그룹. 바로 다음에 만드는 VIP 포트에 ID를 적어 두어야 나중에 찾아서 지울 수 있다.
        if let g = plan.serverGroup {
            try await step(g.name) {
                await ids.set(g.name, try await create(Commands.serverGroup(g)).id)
                return g.policy.title
            }
        }
        let groupID = await plan.serverGroup.flatMap { [map = ids.map] in map[$0.name] }

        // VIP를 먼저 만들어야 나머지 포트에 허용 주소로 넣을 수 있다.
        let vip = Holder()
        do { try await step(plan.vip.name) { let ip = try await makePort(plan.vip, nil, group: groupID); await vip.set(ip); return ip } }
        catch {
            // ID를 적어 둘 포트가 없으니 여기서 지운다. 중단한 경우에도 지우도록 취소가 이어지지 않는 새 Task에서 한다.
            if let groupID, let g = plan.serverGroup {
                let gone = await Task { (try? await self.sh(Shell.join(["openstack", "server", "group", "delete", groupID]) + " </dev/null")) != nil }.value
                update(g.name, gone ? .waiting : .failed("지우지 못했습니다. 직접 지워 주세요: \(groupID)"), gone ? "다시 지움" : "")
            }
            throw error
        }
        let vipIP = await vip.value
        guard !vipIP.isEmpty else { throw AppError("VIP 포트에 IP가 할당되지 않았습니다. 네트워크에 서브넷이 있는지 확인하세요.") }

        // 2. 포트와 볼륨
        enum Job: Sendable { case port(PortPlan), volume(VolumePlan) }
        try await each(plan.volumes.map(Job.volume) + plan.vms.flatMap(\.ports).map(Job.port)) { job in
            switch job {
            case .port(let p): try await step(p.name) { try await makePort(p, vipIP) }
            case .volume(let v):
                try Task.checkCancellation()
                update(v.name, .running, "")
                do { await ids.set(v.name, try await self.create(Commands.volume(v, plan: plan)).id) }
                catch { update(v.name, .failed(error.localizedDescription), ""); throw error }
            }
        }
        let known = await ids.map
        let volumes = Dictionary(uniqueKeysWithValues: plan.volumes.map { (known[$0.name]!, $0.name) })
        try await wait("volume list", volumes, ok: "available", minutes: 60) { name, st in
            update(name, st == "available" ? .done : .running, st)
        } failed: { update($0, .failed("상태: \($1)"), "") }

        // 3. VM
        let late = IDs()   // 부팅한 뒤 IP 없는 포트를 붙여야 하는 VM
        try await each(plan.vms) { vm in
            try Task.checkCancellation()
            update(vm.name, .running, "")
            do {
                var before = "", file: String?
                if let pw = rootPassword {
                    (before, file) = (Self.userDataScript(password: pw), "@UD@")
                }
                func boot(_ ports: [PortPlan]) async throws -> String {
                    let args = Commands.server(vm, plan: plan, userData: file, ports: ports) { known[$0]! }
                    let line = Shell.join(args).replacingOccurrences(of: "@UD@", with: "\"$ud\"")
                    return try await self.sh(before + line + " </dev/null", timeout: 300)
                }
                let out: String
                do { out = try await boot(vm.ports) }
                catch let e as AppError where e.message.contains("requires a FixedIP") && vm.ports.contains(where: { !$0.role.hasIP }) {
                    // Nova Xena(24)까지는 IP 없는 포트로 부팅할 수 없다. 부팅한 뒤에 붙이는 것은 된다.
                    out = try await boot(vm.ports.filter(\.role.hasIP))
                    await late.set(vm.name, "")
                }
                guard let j = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any],
                      case let id = Inventory.str(j["id"]), !id.isEmpty else { throw AppError("VM ID를 찾지 못했습니다.") }
                await ids.set(vm.name, id)
            } catch { update(vm.name, .failed(error.localizedDescription), ""); throw error }
        }
        let all = await ids.map
        let servers = Dictionary(uniqueKeysWithValues: plan.vms.map { (all[$0.name]!, $0.name) })
        do {
            try await wait("server list --long", servers, ok: "active", minutes: 15) { name, st in
                update(name, st.hasPrefix("active") ? .done : .running, st)
            } failed: { update($0, .failed("상태: \($1)"), "") }
        } catch let e as AppError where plan.serverGroup?.policy == .strict {
            throw AppError(e.message + " ‘반드시 분산’은 VM 3대를 받을 컴퓨트 호스트가 3대 이상 있어야 합니다.")
        }

        let attach = await late.map
        try await each(plan.vms.filter { attach[$0.name] != nil }) { vm in
            try await step(vm.name) {
                for p in vm.ports where !p.role.hasIP {
                    try await self.sh(Shell.join(["openstack", "server", "add", "port", all[vm.name]!, known[p.name]!]) + " </dev/null")
                }
                return "active, ovs는 부팅 후 연결"
            }
        }
    }

    private actor Holder { var value = ""; func set(_ v: String) { value = v } }

    private func wait(_ list: String, _ want: [String: String], ok: String, minutes: Double,
                      progress: (String, String) -> Void, failed: (String, String) -> Void) async throws {
        let end = Date().addingTimeInterval(minutes * 60)
        while true {
            let out = try await sh("openstack \(list) -f json </dev/null")
            let rows = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [[String: Any]] ?? []
            var ready = 0
            for r in rows {
                guard let name = want[Inventory.str(r["ID"])] else { continue }
                let st = Inventory.str(r["Status"]).lowercased()
                if st.hasPrefix("error") { failed(name, st); throw AppError("\(name)이(가) \(st) 상태가 됐습니다.") }
                if st == ok { ready += 1 }
                // admin이면 어느 호스트에 놓였는지도 나온다.
                let host = Inventory.str(r["Host"])
                progress(name, host.isEmpty || host == "None" ? st : "\(st), \(host)")
            }
            if ready == want.count { return }
            if Date() > end { throw AppError("\(Int(minutes))분을 기다렸지만 \(ok) 상태가 되지 않았습니다.") }
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }

    /// root 비밀번호를 해시로 바꿔 cloud-init 파일을 만든다. 평문은 서버 디스크나 VM 메타데이터에 남지 않는다.
    static func userDataScript(password: String) -> String {
        let b64 = Data(password.utf8).base64EncodedString()
        return """
        umask 077
        hash=$(printf '%s' '\(b64)' | base64 -d | openssl passwd -6 -stdin) && [ -n "$hash" ] || { echo "openssl로 비밀번호 해시를 만들지 못했습니다." >&2; exit 92; }
        ud=$(mktemp); trap 'rm -f "$ud"' EXIT
        cat >"$ud" <<EOF
        #cloud-config
        ssh_pwauth: true
        disable_root: false
        chpasswd:
          expire: false
          list: |
            root:$hash
        runcmd:
          - "sed -i -E 's/^#?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config"
          - "systemctl restart sshd || systemctl restart ssh"
        EOF

        """
    }

    // MARK: 삭제

    /// 이 앱이 남긴 태그가 있는 것만 지운다. 이름만 같은 리소스는 대상이 아니다.
    public func delete(_ targets: [Resource]) async throws {
        let mine = targets.filter { $0.env != nil }
        func ids(_ k: Resource.Kind) -> [String] { mine.filter { $0.kind == k }.map(\.id) }
        let servers = ids(.server), groups = ids(.group), volumes = ids(.volume)
        // 서버 그룹의 ID가 적힌 포트는 그룹을 지운 뒤에만 지운다. 먼저 지우면 남은 그룹을 다시 찾을 수 없다.
        let marked = mine.filter { $0.kind == .port && $0.group.map(groups.contains) == true }.map(\.id)
        let ports = ids(.port).filter { !marked.contains($0) }
        var s = "fail=0\n"
        if !servers.isEmpty { s += "\(Shell.join(["openstack", "server", "delete", "--wait"] + servers)) </dev/null || fail=1\n" }
        if !ports.isEmpty { s += "\(Shell.join(["openstack", "port", "delete"] + ports)) </dev/null || fail=1\n" }
        if !groups.isEmpty {
            s += "if \(Shell.join(["openstack", "server", "group", "delete"] + groups)) </dev/null; then \(Shell.join(["openstack", "port", "delete"] + marked)) </dev/null || fail=1; else fail=1; fi\n"
        }
        // VM에서 분리되는 데 시간이 걸릴 수 있어 몇 번 다시 시도한다.
        for v in volumes {
            let del = Shell.join(["openstack", "volume", "delete", v])
            s += "for n in 1 2 3 4 5 6; do msg=$(\(del) 2>&1 </dev/null) && break; [ $n = 6 ] && { echo \"$msg\" >&2; fail=1; }; sleep 5; done\n"
        }
        try await sh(s + "exit $fail", timeout: 1200)
    }

    public func deleteRun(_ runID: String) async throws -> Int {
        let r = try await resources().filter { $0.run == runID }
        if !r.isEmpty { try await delete(r) }
        return r.count
    }
}
