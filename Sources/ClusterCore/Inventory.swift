import Foundation

public struct Item: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var detail = ""
    public init(id: String, name: String, detail: String = "") { self.id = id; self.name = name; self.detail = detail }
}
public struct ImageInfo: Identifiable, Hashable, Sendable {
    public var id, name: String
    /// raw, qcow2, iso 등. 서버가 알려주지 않으면 빈 문자열.
    public var format: String
    public var bytes: Int
}
public struct Flavor: Identifiable, Hashable, Sendable {
    public var id, name: String
    public var vcpus, ram, disk: Int
}
public struct Subnet: Identifiable, Hashable, Sendable {
    public var id, name, networkID, cidr: String
}
public struct Resource: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case server = "VM", group = "서버 그룹", port = "포트", volume = "볼륨" }
    public var kind: Kind
    public var id, name, status: String
    public var ips: [String] = []
    public var env: String?, run: String?, vm: String?
    /// VIP 포트에 적어 둔, 함께 만든 서버 그룹의 ID
    public var group: String?
    /// 지금 쓰는 프로젝트의 것인지. admin은 다른 프로젝트의 포트까지 보인다.
    public var own = true
}

/// 서버에서 읽어 온 선택지와 기존 리소스
public struct Inventory: Sendable {
    public var flavors: [Flavor] = []
    /// openrc 또는 화면에서 고른, 모든 리소스를 만들 프로젝트
    public var projectID = ""
    public var projects: [Item] = []
    public var images: [ImageInfo] = []
    public var networks: [Item] = []
    public var subnets: [Subnet] = []
    public var volumeTypes: [Item] = []
    public var zones: [String] = []
    public var keypairs: [String] = []
    public var securityGroups: [Item] = []
    public var resources: [Resource] = []
    public var limits: [String: Int] = [:]
    /// 조회하지 못한 항목 (화면에 그대로 알린다)
    public var warnings: [String] = []

    public init() {}

    static let resourceQueries: [(key: String, args: String)] = [
        ("server", "server list --long"), ("port", "port list --long"), ("volume", "volume list --long"),
        ("server group", "server group list"),
        ("own port", "port list --project \"$OCS_PROJECT\" -c ID"),
    ]
    static let queries: [(key: String, args: String)] = [
        ("flavor", "flavor list"), ("image", "image list --long"), ("network", "network list"), ("subnet", "subnet list"),
        ("volume type", "volume type list"), ("zone", "availability zone list --compute"),
        ("keypair", "keypair list"), ("security group", "security group list"), ("limits", "limits show --absolute"),
        ("project", "project list --my-projects"),
    ] + resourceQueries
    /// 이것들이 실패하면 진행할 수 없다. 기존 리소스를 못 읽으면 이름 중복 검사가 무의미해진다.
    static let required: Set<String> = ["flavor", "image", "network", "server", "port", "volume", "server group", "own port"]

    /// CLI가 느리므로 4개씩 동시에 조회하는 스크립트
    static func script(_ qs: [(key: String, args: String)]) -> String {
        var s = "d=$(mktemp -d); trap 'rm -rf \"$d\"' EXIT\n"
        for (i, q) in qs.enumerated() {
            s += "( openstack \(q.args) -f json >\"$d/\(i).out\" 2>\"$d/\(i).err\" </dev/null; echo $? >\"$d/\(i).rc\" ) &\n"
            if i % 4 == 3 { s += "wait\n" }
        }
        s += "wait\n"
        for i in qs.indices {
            s += "echo \"@@OCS \(i) $(cat \"$d/\(i).rc\")\"\n"
            s += "if [ \"$(cat \"$d/\(i).rc\")\" = 0 ]; then cat \"$d/\(i).out\"; else tail -n 3 \"$d/\(i).err\"; fi\necho\n"
        }
        return s
    }

    static func sections(_ out: String, _ qs: [(key: String, args: String)]) throws -> (rows: [String: [[String: Any]]], warnings: [String]) {
        var rows: [String: [[String: Any]]] = [:], warnings: [String] = []
        for part in ("\n" + out).components(separatedBy: "\n@@OCS ").dropFirst() {
            let nl = part.firstIndex(of: "\n") ?? part.endIndex
            let head = part[..<nl].split(separator: " ")
            guard let i = head.first.flatMap({ Int($0) }), qs.indices.contains(i) else { continue }
            let body = part[nl...].trimmingCharacters(in: .whitespacesAndNewlines)
            let key = qs[i].key
            if head.count == 2, head[1] == "0",
               let arr = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [[String: Any]] {
                rows[key] = arr
            } else {
                warnings.append("\(key) 조회 실패: \(body.suffix(300))")
            }
        }
        for q in qs where rows[q.key] == nil && required.contains(q.key) {
            throw AppError(warnings.first { $0.hasPrefix(q.key + " ") } ?? "\(q.key) 목록을 읽지 못했습니다.")
        }
        return (rows, warnings)
    }

    static func parse(_ out: String, projectID: String) throws -> Inventory {
        let (r, w) = try sections(out, queries)
        var v = Inventory()
        v.warnings = w
        v.projectID = projectID
        v.flavors = (r["flavor"] ?? []).map {
            Flavor(id: str($0["ID"]), name: str($0["Name"]), vcpus: int($0["VCPUs"]), ram: int($0["RAM"]), disk: int($0["Disk"]))
        }.sorted { ($0.vcpus, $0.ram, $0.name) < ($1.vcpus, $1.ram, $1.name) }
        v.images = (r["image"] ?? []).filter { ["", "active"].contains(str($0["Status"]).lowercased()) }.map {
            ImageInfo(id: str($0["ID"]), name: str($0["Name"]), format: str($0["Disk Format"]).lowercased(), bytes: int($0["Size"]))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        v.projects = items(r["project"])
        v.networks = items(r["network"])
        v.subnets = (r["subnet"] ?? []).map {
            Subnet(id: str($0["ID"]), name: str($0["Name"]), networkID: str($0["Network"]), cidr: str($0["Subnet"]))
        }
        v.volumeTypes = items(r["volume type"])
        v.zones = Array(Set((r["zone"] ?? []).filter { str($0["Zone Status"]) != "not available" }.map { str($0["Zone Name"]) })).sorted()
        v.keypairs = (r["keypair"] ?? []).map { str($0["Name"]) }.sorted()
        // admin에게는 모든 프로젝트의 보안 그룹이 보인다. 이 프로젝트 것만 남긴다.
        v.securityGroups = items((r["security group"] ?? []).filter { [ "", projectID ].contains(str($0["Project"])) })
        for l in r["limits"] ?? [] { v.limits[str(l["Name"])] = int(l["Value"]) }
        v.resources = resources(r)
        return v
    }

    static func resources(_ r: [String: [[String: Any]]]) -> [Resource] {
        let ownPorts = Set((r["own port"] ?? []).map { str($0["ID"]) })
        func make(_ k: Resource.Kind, _ row: [String: Any], _ meta: Any?, _ ips: Any?) -> Resource {
            Resource(kind: k, id: str(row["ID"]), name: str(row["Name"]), status: str(row["Status"]), ips: findIPs(ips),
                     env: tag(meta, Commands.envKey), run: tag(meta, Commands.runKey), vm: tag(meta, Commands.vmKey), group: tag(meta, Commands.groupKey))
        }
        let ports = (r["port"] ?? []).map { row in
            var p = make(.port, row, row["Tags"], row["Fixed IP Addresses"])
            // 다른 프로젝트의 포트는 IP 중복 검사에만 쓴다. 환경 목록이나 삭제 대상이 되면 안 된다.
            if !ownPorts.contains(p.id) { p.own = false; p.env = nil; p.run = nil; p.vm = nil; p.group = nil }
            return p
        }
        let owner = Dictionary(ports.compactMap { p in p.group.map { ($0, p) } }, uniquingKeysWith: { a, _ in a })
        return (r["server"] ?? []).map { make(.server, $0, $0["Properties"], $0["Networks"]) }
            + (r["server group"] ?? []).map { row in
                var g = make(.group, row, nil, nil)
                if let p = owner[g.id] { g.env = p.env; g.run = p.run }
                return g
            }
            + ports
            + (r["volume"] ?? []).map { make(.volume, $0, $0["Properties"], nil) }
    }

    /// `filter`에 적은 이름의 네트워크만 남긴다. 이름은 / , 줄바꿈이나 띄어쓰기로 나눈다.
    /// 네트워크 이름이 공개 코드에 들어가지 않도록 목록은 각자의 Mac에만 저장한다.
    public static func usable(_ all: [Item], filter: String) -> [Item] {
        let names = Set((filter.components(separatedBy: CharacterSet(charactersIn: "/,\n")) + filter.components(separatedBy: CharacterSet(charactersIn: "/, \n")))
            .map { $0.trimmingCharacters(in: .whitespaces) })
        let known = all.filter { names.contains($0.name) }
        return known.isEmpty ? all : known   // 하나도 없으면 아무것도 못 고르게 되므로 전부 보여준다.
    }

    static func items(_ rows: [[String: Any]]?) -> [Item] {
        (rows ?? []).map { Item(id: str($0["ID"]), name: str($0["Name"]), detail: str($0["Status"])) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func str(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return ""
        }
    }
    static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? Int(str(v)) ?? 0 }

    /// CLI 버전에 따라 dict, list, "k='v', ..." 문자열로 제각각 나오는 값을 하나의 문자열로 본다.
    static func flat(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let a as [Any]: return a.map(flat).joined(separator: ", ")
        case let d as [String: Any]: return d.map { "\($0.key)='\(flat($0.value))'" }.joined(separator: ", ")
        default: return str(v)
        }
    }
    static func tag(_ v: Any?, _ key: String) -> String? {
        firstMatch("(?:^|[^A-Za-z0-9_])\(key)['\"]?\\s*[=:]\\s*['\"]?([a-z0-9-]+)", flat(v))
    }
    static func findIPs(_ v: Any?) -> [String] {
        let s = flat(v), re = try! NSRegularExpression(pattern: "(?<![0-9.])[0-9]{1,3}(?:\\.[0-9]{1,3}){3}(?![0-9./])")
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s))
            .map { String(s[Range($0.range, in: s)!]) }.filter { IPv4.parse($0) != nil }
    }
    static func firstMatch(_ p: String, _ s: String) -> String? {
        let re = try! NSRegularExpression(pattern: p)
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    public var environments: [String: [Resource]] {
        let kinds: [Resource.Kind] = [.server, .group, .port, .volume]
        return Dictionary(grouping: resources.filter { $0.env != nil }, by: { $0.env! }).mapValues { rs in
            kinds.flatMap { k in rs.filter { $0.kind == k }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        }
    }

    // MARK: 검사

    /// 비어 있으면 만들 수 있는 상태
    public func validate(_ s: SetupSpec) -> [String] {
        var e: [String] = []
        if s.owner.isEmpty { e.append("소유자 이름을 입력하세요.") }
        else if !SetupSpec.isValidOwner(s.owner) { e.append("소유자 이름은 영문 소문자만 쓸 수 있습니다 (최대 30자).") }
        if s.imageID == nil { e.append("이미지를 선택하세요.") }
        for g in s.groups {
            let label = s.groups.count > 1 ? (g.id == "master" ? "portal " : "\(g.id) ") : ""
            if g.flavorID == nil { e.append("\(label)인스턴스 유형을 선택하세요.") }
            if g.osSize < 1 || g.dataSizes.contains(where: { $0 < 1 }) { e.append("\(label)볼륨 크기는 1GB 이상이어야 합니다.") }
            if g.dataSizes.count > SetupSpec.maxDataVolumes { e.append("\(label)데이터 볼륨은 VM당 \(SetupSpec.maxDataVolumes)개까지입니다.") }
        }
        var used = Set(resources.filter { $0.kind == .port }.flatMap(\.ips))
        for n in s.networks where n.enabled {
            guard let net = n.networkID else { e.append("\(n.role.title) 네트워크를 선택하세요."); continue }
            guard n.role.hasIP else { continue }
            let cidrs = subnets.filter { $0.networkID == net && (n.subnetID == nil || $0.id == n.subnetID) }.map(\.cidr)
            let ips = (n.role.isManagement ? [s.vipIP] : []) + n.ips
            if !n.autoIP, case let left = ips.filter(\.isEmpty).count, left > 0 {
                e.append("\(n.role.title) 고정 IP를 입력하세요 (\(left)개 남음).")
            }
            for ip in ips where !ip.isEmpty {
                if IPv4.parse(ip) == nil { e.append("\(ip): IP 형식이 아닙니다.") }
                else if !cidrs.contains(where: { IPv4.contains(cidr: $0, ip: ip) }) {
                    e.append("\(ip): \(n.role.title)에서 고른 네트워크의 서브넷 범위가 아닙니다.")
                } else if !used.insert(ip).inserted { e.append("\(ip): 이미 사용 중이거나 중복 입력했습니다.") }
            }
        }
        guard SetupSpec.isValidOwner(s.owner) else { return e }
        let plan = Plan(s)
        func clash(_ k: Resource.Kind, _ names: [String]) {
            let have = Set(resources.filter { $0.kind == k && $0.own }.map(\.name))
            for n in names where have.contains(n) { e.append("\(n): 같은 이름의 \(k.rawValue)이(가) 이미 있습니다.") }
        }
        if let g = plan.serverGroup { clash(.group, [g.name]) }
        clash(.server, plan.vms.map(\.name)); clash(.port, plan.ports.map(\.name)); clash(.volume, plan.volumes.map(\.name))

        func quota(_ label: String, _ max: String, _ usedKey: String, _ need: Int) {
            guard let m = limits[max], m >= 0 else { return }
            let left = m - (limits[usedKey] ?? 0)
            if need > left { e.append("쿼터 부족: \(label) \(need) 필요, \(Swift.max(0, left)) 남음") }
        }
        let fl = plan.vms.compactMap { vm in flavors.first { $0.id == vm.flavorID } }
        quota("VM", "maxTotalInstances", "totalInstancesUsed", plan.vms.count)
        if plan.serverGroup != nil { quota("서버 그룹", "maxServerGroups", "totalServerGroupsUsed", 1) }
        quota("vCPU", "maxTotalCores", "totalCoresUsed", fl.map(\.vcpus).reduce(0, +))
        quota("RAM(MB)", "maxTotalRAMSize", "totalRAMUsed", fl.map(\.ram).reduce(0, +))
        quota("볼륨", "maxTotalVolumes", "totalVolumesUsed", plan.volumes.count)
        quota("볼륨 용량(GB)", "maxTotalVolumeGigabytes", "totalGigabytesUsed", plan.totalGB)
        return e
    }

    public var projectName: String { projects.first { $0.id == projectID }?.name ?? projectID }

    /// 만들 수는 있지만 알고 넘어가야 하는 것
    public func cautions(_ s: SetupSpec) -> [String] {
        var c: [String] = []
        if let i = images.first(where: { $0.id == s.imageID }), i.format == "iso" {
            c.append("\(i.name)은(는) ISO 설치 이미지입니다. OS가 설치된 디스크가 아니라 설치 화면으로 부팅됩니다.")
        }
        return c
    }

    /// 저장해 둔 설정 중 이 서버에 더는 없는 선택을 비운다.
    public func pruned(_ spec: SetupSpec) -> SetupSpec {
        var s = spec
        func keep(_ id: String?, _ ids: [String]) -> String? { id.flatMap { ids.contains($0) ? $0 : nil } }
        s.imageID = keep(s.imageID, images.map(\.id))
        s.keypair = keep(s.keypair, keypairs)
        s.zone = keep(s.zone, zones)
        s.osVolumeType = keep(s.osVolumeType, volumeTypes.map(\.name))
        s.dataVolumeType = keep(s.dataVolumeType, volumeTypes.map(\.name))
        for i in s.groups.indices { s.groups[i].flavorID = keep(s.groups[i].flavorID, flavors.map(\.id)) }
        for i in s.networks.indices {
            s.networks[i].networkID = keep(s.networks[i].networkID, networks.map(\.id))
            s.networks[i].subnetID = keep(s.networks[i].subnetID, subnets.filter { $0.networkID == s.networks[i].networkID }.map(\.id))
            s.networks[i].securityGroupID = keep(s.networks[i].securityGroupID, securityGroups.map(\.id))
        }
        return s
    }
}
