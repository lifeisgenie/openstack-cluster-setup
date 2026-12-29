import Foundation
import ClusterCore

// 사용법: selftest                → 로직 테스트
//        OCS_TEST_PORT=2222 OCS_TEST_PART=build|portal|transfer selftest → Tests/fake 컨테이너로 통합 테스트
// 세 부분은 서로 독립이라 컨테이너를 하나씩 주고 동시에 돌린다 (scripts/test.sh).
let part = ProcessInfo.processInfo.environment["OCS_TEST_PART"] ?? ""
var failures = 0
func check(_ ok: Bool, _ name: String, _ extra: String = "") {
    print(ok ? "ok   \(name)" : "FAIL \(name) \(extra)")
    if !ok { failures += 1 }
}

func engine() -> SetupSpec {
    var s = SetupSpec(mode: .engine)
    s.owner = "sjhan"; s.imageID = "img1"; s.groups[0].flavorID = "f1"
    s.networks[0].networkID = "net-ops"; s.networks[1].networkID = "net-ovs"
    s.networks[2].networkID = "net-ceph"; s.networks[2].enabled = true
    return s
}
func portal() -> SetupSpec {
    var s = SetupSpec(mode: .portal)
    s.owner = "sjhan"; s.imageID = "img1"; s.groups[0].flavorID = "f1"; s.groups[1].flavorID = "f2"
    s.networks[0].networkID = "net-ops"
    return s
}

let e = Plan(engine())
check(e.resourceCount == 20, "engine 리소스 20개", "\(e.resourceCount)")
check(e.vms.map(\.name) == ["sjhan-engine1", "sjhan-engine2", "sjhan-engine3"], "engine VM 이름")
check(e.ports.map(\.name).prefix(4) == ["sjhan-vip-port", "sjhan-ops-port1", "sjhan-ovs-port1", "sjhan-ceph-port1"], "engine 포트 이름")
check(e.vms[0].dataVolumes.map(\.name) == ["sjhan-data-vol1"], "데이터 볼륨 1개 이름")
var two = engine(); two.groups[0].dataSizes = [100, 200]
check(Plan(two).vms[1].dataVolumes.map(\.name) == ["sjhan-data-vol2-1", "sjhan-data-vol2-2"], "데이터 볼륨 2개 이름")
let p = Plan(portal())
check(p.vms.map(\.name) == ["sjhan-deploy", "sjhan-portal1", "sjhan-portal2", "sjhan-portal3"], "portal VM 이름")
check(p.ports.map(\.name) == ["sjhan-portal-vip-port", "sjhan-deploy-port", "sjhan-portal1-port", "sjhan-portal2-port", "sjhan-portal3-port"], "portal 포트 이름")
check(p.volumes.map(\.name) == ["sjhan-deploy-os-vol", "sjhan-portal1-os-vol", "sjhan-portal2-os-vol", "sjhan-portal3-os-vol"], "portal 볼륨 이름")
let cmds = Commands.preview(p, withPassword: false)
check(!cmds[2].contains("--allowed-address") && cmds[3].contains("--allowed-address"), "VIP 허용은 portal1~3에만")
let ec = Commands.preview(e, withPassword: false)
check(ec[3].contains("--disable-port-security") && ec[2].contains("--allowed-address"), "ovs는 port security 끔, ops는 VIP 허용")
check(ec[3].contains("--no-fixed-ip") && !ec[2].contains("--no-fixed-ip"), "ovs 포트는 IP 없음")
check(ec[0].contains("--policy soft-anti-affinity") && ec[0].hasSuffix("sjhan-server-group") && ec.filter { $0.contains("--hint") }.count == 3, "engine 3대 분산 배치", ec[0])
check(p.serverGroup?.name == "sjhan-portal-server-group" && p.vms.map(\.spread) == [false, true, true, true], "portal은 deploy를 빼고 분산")
check(!Inventory().validate(SetupSpec(mode: .portal)).contains { $0.contains("master") }, "안내 문구에 옛 이름이 없음")
func nets(_ n: [String], _ f: String) -> [String] { Inventory.usable(n.map { Item(id: $0, name: $0) }, filter: f).map(\.name) }
check(nets(["public", "net-a", "net-b", "my net"], "net-b / net-a") == ["net-a", "net-b"] && nets(["public", "net-a", "net-b"], "net-a net-b") == ["net-a", "net-b"]
      && nets(["public", "my net"], "my net, x") == ["my net"], "적어 둔 네트워크만 보임")
check(nets(["a", "b"], "") == ["a", "b"] && nets(["a", "b"], "c") == ["a", "b"], "적지 않았거나 맞는 것이 없으면 전부 보임")
var noSpread = engine(); noSpread.spread = .off
check(Plan(noSpread).serverGroup == nil && !Commands.preview(Plan(noSpread), withPassword: false).contains { $0.contains("group=") || $0.contains("ocs_group") }, "분산 배치 끄기")
check(engine().networks.map(\.autoIP) == [false, true, true] && portal().networks[0].autoIP, "ops만 IP 직접 입력이 기본")
var noVIP = engine(); noVIP.networks[0].allowVIP = false
check(!Commands.preview(Plan(noVIP), withPassword: false).contains { $0.contains("--allowed-address") }, "VIP 자동 등록 끄기")
var noSec = engine(); noSec.networks[0].portSecurity = false
check(!Commands.preview(Plan(noSec), withPassword: false).contains { $0.contains("--allowed-address") }, "port security 끄면 VIP 등록 안 함")
var stale = engine(); stale.networks[1].ips[0] = "10.20.0.9"; stale.networks[1].subnetID = "sub-net-ovs"
check(Plan(stale).vms[0].ports[1].ip.isEmpty && Plan(stale).vms[0].ports[1].subnetID == nil, "저장된 ovs IP 무시")
let oldJSON = #"{"role":"ops","enabled":true,"portSecurity":true,"ips":["","",""]}"#
check((try? JSONDecoder().decode(NetworkSpec.self, from: Data(oldJSON.utf8)))?.allowVIP == true, "0.1.x 설정 읽기")
var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(engine())) as! [String: Any]
saved["spread"] = nil
saved["networks"] = (saved["networks"] as! [[String: Any]]).map { var n = $0; n["autoIP"] = nil; return n }
check((try? JSONDecoder().decode(SetupSpec.self, from: JSONSerialization.data(withJSONObject: saved))) == engine(), "0.3.x 설정 읽기")
check(!SetupSpec.isValidOwner("sj;rm") && !SetupSpec.isValidOwner("한") && !SetupSpec.isValidOwner("a\n") && SetupSpec.isValidOwner("sjhan"), "소유자 이름 검사")
check(Shell.quote("a'b $x") == "'a'\\''b $x'", "셸 따옴표")
check(IPv4.contains(cidr: "10.1.0.0/23", ip: "10.1.1.9") && !IPv4.contains(cidr: "10.1.0.0/24", ip: "10.1.1.9"), "CIDR")
check(IPv4.parse("10.0.0.256") == nil && IPv4.parse("10.0.0") == nil, "잘못된 IP")

check(Updates.isNewer("v0.3.0", than: "0.2.0") && Updates.isNewer("0.10.0", than: "0.9.9") && Updates.isNewer("1.0", than: "0.9"), "새 버전 비교")
check(!Updates.isNewer("0.3.0", than: "0.3") && !Updates.isNewer("0.2.9", than: "0.3.0") && !Updates.isNewer("nightly", than: "0.1.0") && !Updates.isNewer("1.-2", than: "0.1"), "같거나 이전이거나 이상한 버전은 무시")
if let want = ProcessInfo.processInfo.environment["OCS_TEST_LATEST"] {
    do { let v = try await Updates.latest(); check(v == want, "GitHub 최신 버전", v) } catch { check(false, "GitHub 최신 버전", error.localizedDescription) }
}

let feed: [String: Any] = ["tag_name": "v1.2.0", "assets": [
    ["browser_download_url": "https://evil.example/a.dmg", "digest": "sha256:aa"],
    ["browser_download_url": "https://github.com/lifeisgenie/openstack-cluster-setup/releases/download/v1.2.0/a.dmg", "digest": "sha256:bb"]]]
check((try? Updates.release(feed))?.sha256 == "bb", "공식 저장소의 DMG만 고름")
check((try? Updates.release(["tag_name": "v1.2.0", "assets": []])) == nil, "DMG 없는 Release 거부")

/// 작은 가짜 앱과 DMG로 앱 교체를 확인한다.
func installer() async throws {
    let fm = FileManager.default
    let d = fm.temporaryDirectory.appendingPathComponent("ocs install \(UUID().uuidString)")
    try fm.createDirectory(at: d, withIntermediateDirectories: true); defer { try? fm.removeItem(at: d) }
    @discardableResult func sh(_ s: String) throws -> String {
        let p = Process(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-ec", s]; p.currentDirectoryURL = d; p.standardOutput = o
        try p.run(); let r = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw AppError("준비 실패: \(s)") }
        return String(decoding: r, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func app(_ dir: String, _ version: String, after: String = "") throws {
        try sh("""
        c="\(dir)/My App.app/Contents"; mkdir -p "$c/MacOS"; cp /usr/bin/true "$c/MacOS/x"
        plutil -create xml1 "$c/Info.plist"; plutil -insert CFBundleExecutable -string x "$c/Info.plist"
        plutil -insert CFBundleIdentifier -string \(Installer.bundleID) "$c/Info.plist"; plutil -insert CFBundleShortVersionString -string \(version) "$c/Info.plist"
        codesign -f -s - "\(dir)/My App.app" 2>/dev/null; \(after)
        """)
    }
    func dmg(_ name: String, _ version: String, after: String = "") throws -> (URL, String) {
        try app(name, version, after: after)
        try sh("hdiutil create -quiet -srcfolder \(name) -format UDZO \(name).dmg")
        return (d.appendingPathComponent("\(name).dmg"), String(try sh("shasum -a 256 \(name).dmg").prefix(64)))
    }
    try app("installed", "1.0.0")
    let target = d.appendingPathComponent("installed/My App.app")
    func now() throws -> String { try sh("plutil -extract CFBundleShortVersionString raw 'installed/My App.app/Contents/Info.plist'") }
    func refused(_ label: String, _ f: (URL, String), _ version: String, _ want: String) async throws {
        do { try await Installer.install(dmg: f.0, sha256: f.1, version: version, over: target); check(false, label) }
        catch { let v = try now(); check(error.localizedDescription.contains(want) && v == "1.0.0", label, "\(v) \(error.localizedDescription)") }
    }
    let good = try dmg("good", "2.0.0")
    try await refused("체크섬이 다르면 교체 안 함", (good.0, String(repeating: "0", count: 64)), "2.0.0", "다릅니다")
    try await refused("버전이 다르면 교체 안 함", good, "3.0.0", "버전이 아닙니다")
    try await refused("서명이 깨지면 교체 안 함", try dmg("bad", "2.0.0", after: "echo x >> 'bad/My App.app/Contents/MacOS/x'"), "2.0.0", "서명")
    try await Installer.install(dmg: good.0, sha256: good.1, version: "2.0.0", over: target)
    check(try now() == "2.0.0", "앱 교체")
    try sh("codesign --verify --strict 'installed/My App.app'")
    check(try sh("ls -A installed; ls -d \"$TMPDIR\"/ocs-mount-* 2>/dev/null || true") == "My App.app", "교체 뒤 남은 파일 없음")
    check(Installer.blocker(URL(fileURLWithPath: "/Volumes/X/My App.app")) != nil && Installer.blocker(URL(fileURLWithPath: "/usr/bin/x.app")) != nil && Installer.blocker(target) == nil, "바꿀 수 없는 위치 안내")
}
if part == "install" { do { try await installer() } catch { check(false, "앱 교체 테스트 중단", error.localizedDescription) } }

func integration(_ port: Int) async throws {
    let login = Login(host: "127.0.0.1", port: port)
    await SSHSession.forgetHostKey("127.0.0.1", port: port)
    if part == "transfer" { do {
        let s = try SSHSession(login); defer { s.close() }
        try await s.connect(password: "wrong")
        check(false, "틀린 비밀번호 거부")
    } catch { check(error.localizedDescription.contains("비밀번호"), "틀린 비밀번호 거부", error.localizedDescription) } }

    let ssh = try SSHSession(login); defer { ssh.close() }
    try await ssh.connect(password: "test-only")
    let rcs = try await OpenStack.findOpenrc(ssh)
    check(rcs == ["/root/contrabass-openrc"], "openrc 찾기", "\(rcs)")
    do {
        _ = try await OpenStack(ssh: ssh, env: CloudEnv(openrc: "/root/none-openrc")).inventory()
        check(false, "없는 openrc 오류")
    } catch { check(error.localizedDescription.contains("읽을 수 없습니다"), "없는 openrc 오류", error.localizedDescription) }

    let os = OpenStack(ssh: ssh, env: CloudEnv(openrc: rcs[0]))
    var inv = try await os.inventory()
    check(inv.warnings.isEmpty && inv.flavors.count == 2 && inv.images.map(\.format) == ["iso", "raw", "qcow2"] && inv.networks.count == 3, "목록 조회", "\(inv.warnings)")

    check(inv.projectName == "admin" && inv.securityGroups.map(\.id) == ["sg1"], "openrc의 프로젝트와 그 보안 그룹", inv.projectName)
    if part == "build" {
    var spec = engine()
    spec.groups[0].dataSizes = [100, 200]; spec.vipIP = "10.10.0.200"; spec.networks[0].ips = ["10.10.0.201", "10.10.0.202", "10.10.0.203"]
    spec.networks[0].subnetID = "sub-net-ops"; spec.networks[0].securityGroupID = "sg1"
    spec.keypair = "team-key"; spec.zone = "nova"; spec.osVolumeType = "ceph-ssd"; spec.dataVolumeType = "ceph-ssd"; spec.configDrive = true
    check(inv.validate(spec).isEmpty, "검사 통과", "\(inv.validate(spec))")
    var bad = spec; bad.vipIP = ""; bad.networks[0].ips[2] = ""
    check(inv.validate(bad).contains { $0.contains("2개 남음") }, "ops IP를 비우면 거부", "\(inv.validate(bad))")
    bad.networks[0].autoIP = true
    check(inv.validate(bad).isEmpty, "자동 할당을 켜면 비워도 됨", "\(inv.validate(bad))")
    bad = spec; bad.vipIP = "10.99.0.1"
    check(inv.validate(bad).contains { $0.contains("서브넷 범위") }, "서브넷 밖 IP 거부")
    bad = spec; bad.vipIP = "10.10.0.201"
    check(inv.validate(bad).contains { $0.contains("중복") }, "중복 IP 거부")

    let plan = Plan(spec)
    try await os.build(plan, rootPassword: "p'w $x") { n, s, _ in if case .failed(let m) = s { print("  \(n): \(m)") } }
    inv = try await os.inventory()
    let env = inv.environments["sjhan-engine"] ?? []
    check(env.count == plan.resourceCount && plan.resourceCount == 23, "engine 전체 생성(데이터 볼륨 2개씩)", "\(env.count)")
    check(env.first { $0.vm == "sjhan-engine1" }?.ips == ["10.10.0.201"], "고정 IP와 VM 태그")
    check(inv.validate(spec).contains { $0.contains("이미 있습니다") }, "같은 이름 다시 만들기 거부")
    let state = try await ssh.run("cat /tmp/state.json").out
    let st = try JSONSerialization.jsonObject(with: Data(state.utf8)) as! [String: Any]
    let servers = st["server"] as! [[String: Any]], ports = st["port"] as! [[String: Any]], vols = st["volume"] as! [[String: Any]]
    let vm1 = servers.first { $0["name"] as? String == "sjhan-engine1" }!
    func names(_ rows: [[String: Any]], _ ids: Any?) -> [String] {
        (ids as! [String]).map { id in rows.first { $0["id"] as? String == id }!["name"] as! String }
    }
    let sg = (st["group"] as! [[String: Any]])[0]
    check(sg["policy"] as? String == "soft-anti-affinity" && servers.allSatisfy { $0["group"] as? String == sg["id"] as? String }, "VM 3대가 같은 서버 그룹")
    // 그룹을 지우지 못하면 그 ID가 적힌 VIP 포트도 남아서 다시 지울 수 있어야 한다.
    _ = try await ssh.run("touch /tmp/failgroup")
    do { try await os.delete(env); check(false, "서버 그룹 삭제 실패 알림") } catch { check(error.localizedDescription.contains("fake group"), "서버 그룹 삭제 실패 알림", error.localizedDescription) }
    _ = try await ssh.run("rm /tmp/failgroup")
    inv = try await os.inventory()
    check(inv.resources.map(\.name).sorted() == ["sjhan-server-group", "sjhan-vip-port"], "남은 그룹을 다시 찾을 수 있음", "\(inv.resources.map(\.name))")
    try await os.delete(inv.environments["sjhan-engine"] ?? [])
    // VIP 포트를 못 만들면 그룹도 남기지 않는다.
    _ = try await ssh.run("echo sjhan-vip-port > /tmp/fail")
    do { try await os.build(plan, rootPassword: nil) { _, _, _ in }; check(false, "VIP 실패") } catch {}
    inv = try await os.inventory()
    check(inv.resources.isEmpty, "VIP 실패 시 서버 그룹 정리", "\(inv.resources.map(\.name))")
    check(names(ports, vm1["nics"]) == ["sjhan-ops-port1", "sjhan-ovs-port1", "sjhan-ceph-port1"], "NIC 순서")
    check(names(vols, vm1["vols"]) == ["sjhan-os-vol1", "sjhan-data-vol1-1", "sjhan-data-vol1-2"], "디스크 순서")
    let ud = vm1["ud"] as? String ?? ""
    check(ud.hasPrefix("#cloud-config\n") && ud.contains("    root:$6$") && !ud.contains("p'w"), "cloud-init 비밀번호 해시", ud)
    let left = try await ssh.run("ls /tmp/tmp.* 2>/dev/null | wc -l").out.trimmingCharacters(in: .whitespacesAndNewlines)
    check(left == "0", "서버에 임시 파일이 남지 않음", left)

    }
    if part == "portal" {
    // team-project로 바꾸면 VM, 포트, 볼륨이 모두 그 프로젝트에 생긴다. Nova가 IP 없는 포트를 거부하는 경우도 함께 본다.
    let te = OpenStack(ssh: ssh, env: CloudEnv(openrc: rcs[0], projectID: "p-te"))
    var tinv = try await te.inventory()
    check(tinv.projectName == "team-project" && tinv.securityGroups.map(\.id) == ["sg2"], "프로젝트 전환", tinv.projectName)
    _ = try await ssh.run("touch /tmp/oldnova")
    var ts = engine(); ts.owner = "tester"
    try await te.build(Plan(ts), rootPassword: "x") { _, _, _ in }
    _ = try await ssh.run("rm /tmp/oldnova")
    let raw = try JSONSerialization.jsonObject(with: Data(try await ssh.run("cat /tmp/state.json").out.utf8)) as! [String: Any]
    let rows = ["server", "port", "volume"].flatMap { raw[$0] as! [[String: Any]] }
    check(rows.count == 19 && rows.allSatisfy { $0["proj"] as? String == "p-te" }, "모든 리소스가 같은 프로젝트", "\(rows.count)")
    let tn = (raw["server"] as! [[String: Any]])[0]["nics"] as! [String]
    let tp = raw["port"] as! [[String: Any]]
    check(tn.count == 3 && tp.first { $0["id"] as? String == tn[2] }?["ip"] as? String == "", "이전 Nova: ovs는 부팅 후 연결")
    inv = try await os.inventory()
    check(inv.environments.isEmpty, "다른 프로젝트의 환경은 보이지 않음", "\(inv.environments.keys)")
    tinv = try await te.inventory()
    try await te.delete(tinv.environments["tester-engine"] ?? [])

    // 이미 있는 환경 하나 + 실패 → 이번 실행만 정리
    try await os.build(Plan(engine()), rootPassword: nil) { _, _, _ in }
    _ = try await ssh.run("echo sjhan-portal2-os-vol > /tmp/fail")
    let bp = Plan(portal())
    do { try await os.build(bp, rootPassword: nil) { _, _, _ in }; check(false, "portal 중간 실패") }
    catch { check(error.localizedDescription.contains("fake failure"), "portal 중간 실패", error.localizedDescription) }
    let n = try await os.deleteRun(bp.runID)
    inv = try await os.inventory()
    check(n > 0 && inv.environments["sjhan-portal"] == nil && inv.environments["sjhan-engine"]?.count == 20, "실패한 실행만 정리", "\(n)")
    _ = try await ssh.run("rm /tmp/fail")
    try await os.build(Plan(portal()), rootPassword: nil) { _, _, _ in }
    inv = try await os.inventory()
    check(inv.environments["sjhan-portal"]?.count == 14, "portal 전체 생성", "\(inv.environments["sjhan-portal"]?.count ?? 0)")

    // 태그 없는 같은 이름은 지우지 않는다
    _ = try await ssh.run("source /root/contrabass-openrc; openstack port create --network net-ops -f json sjhan-engine-other")
    inv = try await os.inventory()
    try await os.delete(inv.resources)
    inv = try await os.inventory()
    check(inv.resources.map(\.name) == ["sjhan-engine-other"], "환경 삭제, 남의 리소스는 유지", "\(inv.resources.map(\.name))")

    }
    guard part == "transfer" else { return }
    // 파일 전송: 컨테이너 자신을 VM으로 삼아 물리 서버 경유로 보낸다
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("ocs test \(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d.appendingPathComponent("roles/한글 폴더"), withIntermediateDirectories: true)
    try "hi".write(to: d.appendingPathComponent("site.yml"), atomically: true, encoding: .utf8)
    try "x".write(to: d.appendingPathComponent("roles/한글 폴더/main.yml"), atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: d) }
    await SSHSession.forgetHostKey("localhost", port: 22)
    for via in [true, false] {
        let t = via ? Login(host: "localhost") : login
        try await ssh.upload([d.appendingPathComponent("site.yml"), d.appendingPathComponent("roles")], to: t,
                             password: "test-only", directory: "/root/an sible \(via)", viaServer: via)
        let r = try await ssh.run("cd '/root/an sible \(via)' && find . -type f | sort")
        check(r.out.contains("./site.yml") && r.out.contains("main.yml"), via ? "scp (물리 서버 경유)" : "scp (직접)", r.out + r.err)
    }
    // 호스트 키 변경 감지
    let t2 = Login(host: "localhost")
    _ = try await ssh.run("rm /etc/ssh/ssh_host_*; ssh-keygen -A; kill -HUP $(cat /run/sshd.pid)")
    try await Task.sleep(nanoseconds: 1_000_000_000)
    do { try await ssh.upload([d.appendingPathComponent("site.yml")], to: t2, password: "test-only", directory: "/root/x", viaServer: true); check(false, "바뀐 호스트 키 거부") }
    catch { check((error as? AppError)?.changedHostKey == "localhost", "바뀐 호스트 키 거부", error.localizedDescription) }
    await SSHSession.forgetHostKey("localhost", port: 22)
    await SSHSession.forgetHostKey("127.0.0.1", port: port)
}

if let port = ProcessInfo.processInfo.environment["OCS_TEST_PORT"].flatMap(Int.init) {
    do { try await integration(port) } catch { check(false, "통합 테스트 중단", error.localizedDescription) }
}
print(failures == 0 ? "모두 통과" : "\(failures)개 실패")
exit(failures == 0 ? 0 : 1)
