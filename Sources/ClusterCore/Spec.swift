import Foundation

public enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
    case engine, portal
    public var id: String { rawValue }
    public var title: String { self == .engine ? "Engine" : "Portal" }
}

public enum Role: String, Codable, Sendable {
    case ops, ovs, ceph, portal
    public var title: String {
        switch self {
        case .ops: return "ops (관리망)"
        case .ovs: return "ovs (Uplink)"
        case .ceph: return "ceph (스토리지망)"
        case .portal: return "portal (서비스망)"
        }
    }
    /// VIP를 갖고, SSH/파일 전송에 쓰는 네트워크인지
    public var isManagement: Bool { self == .ops || self == .portal }
    /// Uplink는 안쪽 클러스터의 외부망 브리지에 물리므로 IP를 할당하지 않는다.
    public var hasIP: Bool { self != .ovs }
}

public struct NetworkSpec: Codable, Identifiable, Equatable, Sendable {
    public var role: Role
    public var enabled = true
    public var networkID: String?
    public var subnetID: String?
    public var portSecurity: Bool
    public var securityGroupID: String?
    /// VM 순서대로의 고정 IP. 빈 문자열이면 자동 할당.
    public var ips: [String]
    /// 관리망에서만 쓴다. port security가 켜져 있을 때 VIP를 VM 포트의 allowed_address_pairs에 등록할지.
    public var allowVIP = true
    /// 비워 둔 IP를 자동 할당할지. ops는 IP를 정해 두고 쓰므로 직접 입력이 기본이다.
    public var autoIP: Bool
    public var id: String { role.rawValue }

    public init(role: Role, enabled: Bool = true, portSecurity: Bool, ips: [String]) {
        self.role = role; self.enabled = enabled; self.portSecurity = portSecurity; self.ips = ips
        autoIP = role != .ops
    }
}

extension NetworkSpec {
    /// 이전 버전이 저장한 설정에는 나중에 생긴 항목이 없으므로 기본값으로 채운다.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        role = try c.decode(Role.self, forKey: .role)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        networkID = try c.decodeIfPresent(String.self, forKey: .networkID)
        subnetID = try c.decodeIfPresent(String.self, forKey: .subnetID)
        portSecurity = try c.decode(Bool.self, forKey: .portSecurity)
        securityGroupID = try c.decodeIfPresent(String.self, forKey: .securityGroupID)
        ips = try c.decode([String].self, forKey: .ips)
        allowVIP = try c.decodeIfPresent(Bool.self, forKey: .allowVIP) ?? true
        autoIP = try c.decodeIfPresent(Bool.self, forKey: .autoIP) ?? (role != .ops)
    }
}

/// 같은 사양을 쓰는 VM 묶음. Engine은 1개, Portal은 deploy/master 2개.
public struct GroupSpec: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var flavorID: String?
    public var osSize: Int
    public var dataSizes: [Int]
}

/// VM을 서로 다른 컴퓨트 호스트에 나눠 놓는 방법 (Nova 서버 그룹 정책)
public enum Spread: String, Codable, CaseIterable, Identifiable, Sendable {
    case soft = "soft-anti-affinity", strict = "anti-affinity", off
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .soft: return "가능하면 분산"
        case .strict: return "반드시 분산"
        case .off: return "사용 안 함"
        }
    }
}

public struct SetupSpec: Codable, Equatable, Sendable {
    public var mode: Mode
    public var owner = ""
    public var imageID: String?
    public var keypair: String?
    public var zone: String?
    public var spread = Spread.soft
    public var osVolumeType: String?
    public var dataVolumeType: String?
    public var configDrive = false
    public var vipIP = ""
    public var networks: [NetworkSpec]
    public var groups: [GroupSpec]

    public static let maxDataVolumes = 8

    public init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .engine:
            let ips = Array(repeating: "", count: 3)
            networks = [
                NetworkSpec(role: .ops, portSecurity: true, ips: ips),
                // Uplink는 안쪽 VM의 MAC/IP가 그대로 나가므로 기본적으로 port security를 끈다.
                NetworkSpec(role: .ovs, portSecurity: false, ips: ips),
                NetworkSpec(role: .ceph, enabled: false, portSecurity: true, ips: ips),
            ]
            groups = [GroupSpec(id: "vm", osSize: 100, dataSizes: [100])]
        case .portal:
            networks = [NetworkSpec(role: .portal, portSecurity: true, ips: Array(repeating: "", count: 4))]
            groups = [
                GroupSpec(id: "deploy", osSize: 100, dataSizes: []),
                GroupSpec(id: "master", osSize: 100, dataSizes: []),
            ]
        }
    }

    public var envName: String { "\(owner)-\(mode.rawValue)" }

    /// VM 순서대로 (VM 이름, 묶음 id)
    public var vmNames: [(name: String, group: String)] {
        switch mode {
        case .engine: return (1...3).map { ("\(owner)-engine\($0)", "vm") }
        case .portal: return [("\(owner)-deploy", "deploy")] + (1...3).map { ("\(owner)-portal\($0)", "master") }
        }
    }

    public static func isValidOwner(_ s: String) -> Bool {
        s.range(of: "^[a-z]{1,30}$", options: .regularExpression) != nil
    }
}

extension SetupSpec {
    /// 이전 버전이 저장한 설정에는 나중에 생긴 항목이 없으므로 기본값으로 채운다.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        mode = try c.decode(Mode.self, forKey: .mode)
        owner = try c.decode(String.self, forKey: .owner)
        imageID = try c.decodeIfPresent(String.self, forKey: .imageID)
        keypair = try c.decodeIfPresent(String.self, forKey: .keypair)
        zone = try c.decodeIfPresent(String.self, forKey: .zone)
        spread = try c.decodeIfPresent(Spread.self, forKey: .spread) ?? .soft
        osVolumeType = try c.decodeIfPresent(String.self, forKey: .osVolumeType)
        dataVolumeType = try c.decodeIfPresent(String.self, forKey: .dataVolumeType)
        configDrive = try c.decode(Bool.self, forKey: .configDrive)
        vipIP = try c.decode(String.self, forKey: .vipIP)
        networks = try c.decode([NetworkSpec].self, forKey: .networks)
        groups = try c.decode([GroupSpec].self, forKey: .groups)
    }
}

// MARK: - 생성 계획

public struct ServerGroupPlan: Equatable, Sendable {
    public var name: String
    public var policy: Spread
}

public struct PortPlan: Equatable, Sendable {
    public var name: String
    public var role: Role
    public var networkID: String
    public var subnetID: String?
    public var ip: String
    public var portSecurity: Bool
    public var securityGroupID: String?
    public var vmName: String?   // nil이면 VIP
    public var allowVIP = false
}

public struct VolumePlan: Equatable, Sendable {
    public var name: String
    public var size: Int
    public var imageID: String?
    public var type: String?
}

public struct VMPlan: Equatable, Sendable {
    public var name: String
    public var flavorID: String
    public var ports: [PortPlan]
    public var osVolume: VolumePlan
    public var dataVolumes: [VolumePlan]
    /// 서버 그룹에 넣어 다른 VM과 떨어뜨릴지
    public var spread = false
}

public struct Plan: Sendable {
    public var env: String
    public var runID: String
    public var serverGroup: ServerGroupPlan?
    public var vip: PortPlan
    public var vms: [VMPlan]
    public var keypair: String?
    public var zone: String?
    public var configDrive: Bool

    public var ports: [PortPlan] { [vip] + vms.flatMap(\.ports) }
    public var volumes: [VolumePlan] { vms.flatMap { [$0.osVolume] + $0.dataVolumes } }
    public var totalGB: Int { volumes.map(\.size).reduce(0, +) }
    public var resourceCount: Int { ports.count + volumes.count + vms.count + (serverGroup == nil ? 0 : 1) }

    /// 선택이 덜 된 항목은 빈 값으로 두고 이름을 미리 볼 수 있게 한다. 실행 전에는 반드시 `validate`를 통과해야 한다.
    public init(_ s: SetupSpec, runID: String = String(UUID().uuidString.prefix(8)).lowercased()) {
        let nets = s.networks.filter(\.enabled)
        let mgmt = nets.first { $0.role.isManagement }
        env = s.envName
        self.runID = runID
        keypair = s.keypair
        zone = s.zone
        configDrive = s.configDrive
        let prefix = s.mode == .engine ? s.owner : s.envName
        serverGroup = s.spread == .off ? nil : ServerGroupPlan(name: "\(prefix)-server-group", policy: s.spread)
        vip = PortPlan(name: "\(prefix)-vip-port", role: mgmt?.role ?? .ops,
                       networkID: mgmt?.networkID ?? "", subnetID: mgmt?.subnetID, ip: s.vipIP,
                       portSecurity: mgmt?.portSecurity ?? true, securityGroupID: mgmt?.securityGroupID)
        vms = s.vmNames.enumerated().map { i, vm in
            let g = s.groups.first { $0.id == vm.group }!
            let n = i + 1
            func portName(_ r: Role) -> String {
                s.mode == .engine ? "\(s.owner)-\(r.rawValue)-port\(n)" : "\(vm.name)-port"
            }
            func dataName(_ k: Int) -> String {
                let base = s.mode == .engine ? "\(s.owner)-data-vol\(n)" : "\(vm.name)-data-vol"
                return g.dataSizes.count == 1 ? base : "\(base)-\(k + 1)"
            }
            return VMPlan(
                name: vm.name, flavorID: g.flavorID ?? "",
                ports: nets.map {
                    PortPlan(name: portName($0.role), role: $0.role, networkID: $0.networkID ?? "",
                             subnetID: $0.role.hasIP ? $0.subnetID : nil,
                             ip: $0.role.hasIP && $0.ips.indices.contains(i) ? $0.ips[i] : "",
                             portSecurity: $0.portSecurity, securityGroupID: $0.securityGroupID, vmName: vm.name,
                             // VIP를 넘겨받는 VM만: Engine 전체, Portal은 portal1~3만
                             allowVIP: $0.allowVIP && $0.role.isManagement && vm.group != "deploy")
                },
                osVolume: VolumePlan(name: s.mode == .engine ? "\(s.owner)-os-vol\(n)" : "\(vm.name)-os-vol",
                                     size: g.osSize, imageID: s.imageID ?? "", type: s.osVolumeType),
                dataVolumes: g.dataSizes.enumerated().map {
                    VolumePlan(name: dataName($0.offset), size: $0.element, imageID: nil, type: s.dataVolumeType)
                },
                // deploy는 이중화 대상이 아니라서 호스트 하나를 더 차지하게 하지 않는다.
                spread: s.spread != .off && vm.group != "deploy")
        }
    }
}

// MARK: - 명령 생성 (미리보기와 실제 실행이 같은 함수를 쓴다)

public enum Commands {
    public static let envKey = "ocs_env", runKey = "ocs_run", vmKey = "ocs_vm", groupKey = "ocs_group"

    /// soft-anti-affinity는 compute API 2.15부터 있는데 CLI 기본값은 2.1이다.
    public static func serverGroup(_ g: ServerGroupPlan) -> [String] {
        ["openstack", "--os-compute-api-version", "2.15", "server", "group", "create", "--policy", g.policy.rawValue, "-f", "json", g.name]
    }

    /// 서버 그룹에는 태그를 달 수 없어서, 이 앱이 만든 그룹의 ID를 VIP 포트의 태그(`groupID`)로 남긴다.
    public static func port(_ p: PortPlan, plan: Plan, vipIP: String?, groupID: String? = nil) -> [String] {
        var a = ["openstack", "port", "create", "--network", p.networkID]
        if !p.role.hasIP {
            a.append("--no-fixed-ip")
        } else if !p.ip.isEmpty || p.subnetID != nil {
            var parts: [String] = []
            if let s = p.subnetID { parts.append("subnet=\(s)") }
            if !p.ip.isEmpty { parts.append("ip-address=\(p.ip)") }
            a += ["--fixed-ip", parts.joined(separator: ",")]
        }
        if p.portSecurity {
            if let sg = p.securityGroupID { a += ["--security-group", sg] }
            if let vipIP, p.allowVIP { a += ["--allowed-address", "ip-address=\(vipIP)"] }
        } else {
            a += ["--no-security-group", "--disable-port-security"]
        }
        a += ["--tag", "\(envKey)=\(plan.env)", "--tag", "\(runKey)=\(plan.runID)"]
        if let vm = p.vmName, p.role.isManagement { a += ["--tag", "\(vmKey)=\(vm)"] }
        if let groupID { a += ["--tag", "\(groupKey)=\(groupID)"] }
        return a + ["-f", "json", p.name]
    }

    public static func volume(_ v: VolumePlan, plan: Plan) -> [String] {
        var a = ["openstack", "volume", "create", "--size", String(v.size)]
        if let i = v.imageID { a += ["--image", i] }
        if let t = v.type { a += ["--type", t] }
        return a + ["--property", "\(envKey)=\(plan.env)", "--property", "\(runKey)=\(plan.runID)", "-f", "json", v.name]
    }

    public static func server(_ vm: VMPlan, plan: Plan, userData: String?, ports: [PortPlan]? = nil, id: (String) -> String) -> [String] {
        var a = ["openstack", "server", "create", "--flavor", vm.flavorID, "--volume", id(vm.osVolume.name)]
        for (i, v) in vm.dataVolumes.enumerated() {
            let dev = "vd" + String(UnicodeScalar(UInt8(98 + i)))   // vdb, vdc, ...
            a += ["--block-device-mapping", "\(dev)=\(id(v.name)):volume::false"]
        }
        for p in ports ?? vm.ports { a += ["--nic", "port-id=\(id(p.name))"] }
        if let k = plan.keypair { a += ["--key-name", k] }
        if let z = plan.zone { a += ["--availability-zone", z] }
        if vm.spread, let g = plan.serverGroup { a += ["--hint", "group=\(id(g.name))"] }
        if plan.configDrive { a += ["--config-drive", "true"] }
        if let userData { a += ["--user-data", userData] }
        return a + ["--property", "\(envKey)=\(plan.env)", "--property", "\(runKey)=\(plan.runID)", "-f", "json", vm.name]
    }

    public static func preview(_ plan: Plan, withPassword: Bool) -> [String] {
        let vip = plan.vip.ip.isEmpty ? "<VIP>" : plan.vip.ip
        let group = plan.serverGroup.map { "<\($0.name)>" }
        return (plan.serverGroup.map { [Shell.join(serverGroup($0))] } ?? [])
            + [Shell.join(port(plan.vip, plan: plan, vipIP: vip, groupID: group))]
            + plan.ports.dropFirst().map { Shell.join(port($0, plan: plan, vipIP: vip)) }
            + plan.volumes.map { Shell.join(volume($0, plan: plan)) }
            + plan.vms.map { Shell.join(server($0, plan: plan, userData: withPassword ? "<cloud-init>" : nil) { "<\($0)>" }) }
    }
}

public enum Shell {
    public static func quote(_ s: String) -> String {
        if s.range(of: "^[A-Za-z0-9_@%+=:,./-]+$", options: .regularExpression) != nil { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    public static func join(_ a: [String]) -> String { a.map(quote).joined(separator: " ") }
}

public enum IPv4 {
    public static func parse(_ s: String) -> UInt32? {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        var r: UInt32 = 0
        for x in p {
            guard x.count <= 3, x.allSatisfy({ $0.isASCII && $0.isNumber }), let v = UInt8(x) else { return nil }
            r = r << 8 | UInt32(v)
        }
        return r
    }
    public static func contains(cidr: String, ip: String) -> Bool {
        let p = cidr.split(separator: "/")
        guard p.count == 2, let net = parse(String(p[0])), let bits = Int(p[1]), (0...32).contains(bits), let a = parse(ip)
        else { return false }
        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << (32 - UInt32(bits))
        return net & mask == a & mask
    }
}
