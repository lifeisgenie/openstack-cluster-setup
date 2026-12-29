import AppKit
import ClusterCore
import SwiftUI

struct ModeView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 24) {
            Text("무엇을 만들까요?").font(.title.bold())
            HStack(spacing: 20) {
                card(.engine, "server.rack", "VM 3대\nVIP, ops, ovs, ceph(선택) 포트\nOS 볼륨과 데이터 볼륨")
                card(.portal, "rectangle.stack", "VM 4대 (deploy 1, portal 3)\nVIP와 VM별 포트\nOS 볼륨, 데이터 볼륨(선택)")
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func card(_ mode: Mode, _ icon: String, _ text: String) -> some View {
        Button { m.choose(mode) } label: {
            VStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 36)).foregroundStyle(.tint)
                Text(mode.title).font(.title2.bold())
                Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            .frame(width: 260, height: 210)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct CreateView: View {
    @EnvironmentObject var m: AppModel
    @State private var review = false

    var body: some View {
        // 뒤로 가는 순간에도 바인딩이 살아 있도록 기본값을 둔다.
        let spec = Binding(get: { m.spec ?? SetupSpec(mode: .engine) }, set: { m.spec = $0 })
        let problems = m.inventory.validate(spec.wrappedValue)
        let cautions = m.inventory.cautions(spec.wrappedValue)
        HStack(spacing: 0) {
            SpecForm(s: spec, inv: m.inventory, rootPassword: $m.rootPassword, networkFilter: $m.networkFilter, switchProject: m.switchProject)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                PlanList(plan: Plan(spec.wrappedValue))
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if !problems.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(problems.enumerated()), id: \.offset) { Text("• " + $0.element) }
                            }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 130)
                    }
                    ForEach(cautions, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout) }
                    HStack {
                        Button("뒤로") { m.spec = nil }
                        Spacer()
                        Button("검토하고 만들기") { review = true }.keyboardShortcut(.defaultAction).disabled(!problems.isEmpty)
                    }
                }.padding()
            }.frame(width: 320)
        }
        .sheet(isPresented: $review) { ReviewSheet(plan: Plan(spec.wrappedValue), withPassword: !m.rootPassword.isEmpty) }
    }
}

struct SpecForm: View {
    @Binding var s: SetupSpec
    let inv: Inventory
    @Binding var rootPassword: String
    @Binding var networkFilter: String
    let switchProject: (String) -> Void

    var body: some View {
        Form {
            Section {
                SearchPicker(label: "프로젝트", selection: Binding(get: { inv.projectID }, set: { if let p = $0 { switchProject(p) } }),
                             choices: inv.projects.contains { $0.id == inv.projectID } ? inv.projects.map { Choice(id: $0.id, title: $0.name) }
                                 : [Choice(id: inv.projectID, title: inv.projectName)] + inv.projects.map { Choice(id: $0.id, title: $0.name) })
            } footer: {
                Text("VM, 포트, 볼륨을 모두 이 프로젝트에 만듭니다. 처음에는 openrc의 프로젝트가 선택됩니다.").font(.caption).foregroundStyle(.secondary)
            }
            Section("\(s.mode.title) 기본 정보") {
                TextField("소유자 이름 (영문)", text: Binding(get: { s.owner }, set: { s.owner = $0.lowercased() }), prompt: Text("예: sjhan"))
                SearchPicker(label: "이미지", selection: $s.imageID, choices: inv.images.map {
                    Choice(id: $0.id, title: $0.name, detail: $0.bytes > 0 ? ByteCountFormatter.string(fromByteCount: Int64($0.bytes), countStyle: .binary) : "",
                           badge: $0.format)
                })
                optional("가용 영역", $s.zone, inv.zones, "자동")
                Picker(selection: $s.spread) {
                    ForEach(Spread.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("호스트 분산 배치")
                    Text(spreadHelp)
                }
            }
            ForEach($s.groups) { $g in
                Section(s.groups.count == 1 ? "VM 사양 (3대 공통)" : g.id == "deploy" ? "deploy 사양" : "portal 사양 (3대 공통)") {
                    SearchPicker(label: "인스턴스 유형", selection: $g.flavorID, choices: inv.flavors.map {
                        Choice(id: $0.id, title: $0.name, detail: "vCPU \($0.vcpus), RAM \(($0.ram + 512) / 1024)GB")
                    })
                    size("OS 볼륨", $g.osSize)
                    ForEach(g.dataSizes.indices, id: \.self) { i in
                        HStack {
                            size("데이터 볼륨 \(i + 1)", Binding(get: { g.dataSizes.indices.contains(i) ? g.dataSizes[i] : 0 },
                                                              set: { if g.dataSizes.indices.contains(i) { g.dataSizes[i] = $0 } }))
                            Button { g.dataSizes.remove(at: i) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("이 데이터 볼륨 빼기").accessibilityLabel("데이터 볼륨 \(i + 1) 빼기")
                        }
                    }
                    Button("데이터 볼륨 추가") { g.dataSizes.append(g.dataSizes.last ?? 100) }
                        .disabled(g.dataSizes.count >= SetupSpec.maxDataVolumes)
                }
            }
            Section("볼륨 타입") {
                optional("OS 볼륨", $s.osVolumeType, inv.volumeTypes.map(\.name), "기본값")
                optional("데이터 볼륨", $s.dataVolumeType, inv.volumeTypes.map(\.name), "기본값")
            }
            Section {
                TextField("보일 네트워크", text: $networkFilter, prompt: Text("전체"), axis: .vertical)
            } header: { Text("네트워크 목록 줄이기") } footer: {
                Text("쓰는 네트워크 이름만 / 나 쉼표로 나눠 적으면 아래 목록에 그것만 나옵니다. 이 Mac에만 저장합니다.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach($s.networks) { $n in
                NetworkSection(n: $n, vip: $s.vipIP, vmNames: s.vmNames.map(\.name), inv: inv,
                               networks: Inventory.usable(inv.networks, filter: networkFilter))
            }
            Section {
                SearchPicker(label: "키페어", selection: $s.keypair, choices: inv.keypairs.map { Choice(id: $0, title: $0) }, none: "사용 안 함")
                SecureField("root 초기 비밀번호 (선택)", text: $rootPassword)
                Toggle("Config Drive 사용", isOn: $s.configDrive)
            } header: { Text("VM 로그인") } footer: {
                Text("비밀번호를 넣으면 cloud-init으로 root 비밀번호 로그인을 켭니다. cloud-init이 있는 이미지에서만 적용되고, 이 값은 저장하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private var spreadHelp: String {
        let who = s.mode == .engine ? "VM 3대" : "portal 3대(deploy 제외)"
        switch s.spread {
        case .soft: return "\(who)를 서로 다른 컴퓨트 호스트에 놓습니다. 호스트가 모자라면 겹쳐서라도 만듭니다."
        case .strict: return "\(who)를 서로 다른 컴퓨트 호스트에 놓습니다. 호스트가 3대보다 적으면 실패합니다."
        case .off: return "호스트를 OpenStack이 알아서 고릅니다. 한곳에 몰릴 수 있습니다."
        }
    }
    private func size(_ label: String, _ v: Binding<Int>) -> some View {
        LabeledContent(label) {
            TextField(label, value: v, format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 80)
            Text("GB")
        }
    }
    private func optional(_ label: String, _ v: Binding<String?>, _ items: [String], _ none: String) -> some View {
        Picker(label, selection: v) {
            Text(none).tag(String?.none)
            ForEach(items, id: \.self) { Text($0).tag(Optional($0)) }
        }
    }
}

struct NetworkSection: View {
    @Binding var n: NetworkSpec
    @Binding var vip: String
    let vmNames: [String]
    let inv: Inventory
    let networks: [Item]

    var body: some View {
        let subnets = inv.subnets.filter { $0.networkID == n.networkID }
        Section("\(n.role.title) 포트") {
            if n.role == .ceph { Toggle("ceph 포트 만들기", isOn: $n.enabled) }
            if n.enabled {
                SearchPicker(label: "네트워크", selection: Binding(get: { n.networkID }, set: { if n.networkID != $0 { n.networkID = $0; n.subnetID = nil } }),
                             choices: (networks + inv.networks.filter { $0.id == n.networkID && !networks.contains($0) }).map { net in
                                 Choice(id: net.id, title: net.name, detail: inv.subnets.filter { $0.networkID == net.id }.map(\.cidr).joined(separator: ", "))
                             })
                if n.role.hasIP {
                    SearchPicker(label: "서브넷", selection: $n.subnetID, choices: subnets.map { Choice(id: $0.id, title: $0.name, detail: $0.cidr) }, none: "자동")
                        .disabled(n.networkID == nil)
                } else {
                    LabeledContent("IP", value: "할당 안 함")
                }
                Toggle(isOn: $n.portSecurity) {
                    Text("Port security")
                    if n.role == .ovs { Text("Uplink는 안쪽 VM의 트래픽이 막히지 않도록 끄는 것이 기본입니다.") }
                    else if n.role.isManagement && !n.portSecurity { Text("꺼져 있으면 VIP를 따로 허용하지 않아도 됩니다.") }
                }
                if n.portSecurity {
                    SearchPicker(label: "보안 그룹", selection: $n.securityGroupID,
                                 choices: inv.securityGroups.map { Choice(id: $0.id, title: $0.name, detail: String($0.id.prefix(8))) }, none: "기본 (default)")
                    if n.role.isManagement {
                        Toggle(isOn: $n.allowVIP) {
                            Text("VIP를 allowed_address_pairs에 등록")
                            Text(n.role == .portal ? "portal 3대의 포트에 등록합니다." : "VM 3대의 ops 포트에 등록합니다.")
                        }.toggleStyle(.checkbox)
                    }
                }
                if n.role.isManagement {
                    Toggle("비워 둔 IP는 자동 할당", isOn: $n.autoIP).toggleStyle(.checkbox)
                    TextField("VIP 고정 IP", text: $vip, prompt: ipPrompt)
                    ipFields
                } else if n.role.hasIP {
                    DisclosureGroup("고정 IP 지정 (비우면 자동)") { ipFields }
                }
            }
        }
    }
}

private extension NetworkSection {
    var ipPrompt: Text { Text(n.autoIP ? "자동" : "입력 필요") }
    var ipFields: some View {
        ForEach(vmNames.indices, id: \.self) { i in TextField("\(vmNames[i]) 고정 IP", text: $n.ips[i], prompt: ipPrompt) }
    }
}

struct PlanList: View {
    let plan: Plan
    var body: some View {
        List {
            if let g = plan.serverGroup { Section("서버 그룹") { row(g.name, g.policy.title) } }
            Section("VM \(plan.vms.count)개") { ForEach(plan.vms, id: \.name) { Text($0.name) } }
            Section("포트 \(plan.ports.count)개") { ForEach(plan.ports, id: \.name) { row($0.name, $0.role.hasIP ? $0.ip : "IP 없음") } }
            Section("볼륨 \(plan.volumes.count)개, 총 \(plan.totalGB)GB") { ForEach(plan.volumes, id: \.name) { row($0.name, "\($0.size)GB") } }
        }.font(.callout)
    }
    private func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a); Spacer(); Text(b).foregroundStyle(.secondary) }
    }
}

struct ReviewSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let plan: Plan
    let withPassword: Bool

    var body: some View {
        let text = Commands.preview(plan, withPassword: withPassword).joined(separator: "\n\n")
        VStack(alignment: .leading, spacing: 12) {
            Text("리소스 \(plan.resourceCount)개를 만듭니다").font(.title2.bold())
            Text("\(m.login?.host ?? "")의 \(m.inventory.projectName) 프로젝트에서 아래 명령을 실행합니다. < > 부분은 앞 단계에서 만든 ID로 채워집니다.").foregroundStyle(.secondary)
            ScrollView {
                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("명령 복사") { copy(text) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("만들기") { dismiss(); m.startBuild() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 760, height: 520)
    }
}

func copy(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

struct BuildView: View {
    @EnvironmentObject var m: AppModel
    @State private var confirmClean = false

    var body: some View {
        if let b = m.build {
            let done = b.steps.filter { if case .done = $0.status { return true }; return false }.count
            VStack(alignment: .leading, spacing: 12) {
                Text(b.running ? "\(b.plan.env) 만드는 중" : b.error == nil ? "\(b.plan.env) 완성" : "\(b.plan.env)을(를) 다 만들지 못했습니다").font(.title2.bold())
                ProgressView(value: Double(done), total: Double(b.steps.count)) { Text("\(done) / \(b.steps.count)") }
                if let e = b.cleaned ?? b.error { Text(e).textSelection(.enabled).foregroundStyle(b.cleaned == nil ? .red : .secondary) }
                List(b.steps) { s in
                    HStack {
                        icon(s.status, running: b.running).frame(width: 18)
                        Text(s.kind).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                        Text(s.id).textSelection(.enabled)
                        Spacer()
                        if case .failed(let e) = s.status { Text(e).foregroundStyle(.red).lineLimit(2).help(e) }
                        else { Text(s.note).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
                HStack {
                    if b.running {
                        Button(b.cancelling ? "중단하는 중…" : "중단") { m.cancelBuild() }.disabled(b.cancelling)
                        Text("진행 중인 명령까지만 마치고 멈춥니다.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        if b.error != nil && b.cleaned == nil { Button("이번에 만든 것 지우기", role: .destructive) { confirmClean = true } }
                        Spacer()
                        if b.error == nil {
                            Button("IP 표 복사") { copy(ipTable(b)) }
                            Button("파일 보내기") { m.page = .transfer }
                        }
                        Button("닫기") { m.build = nil; if b.error == nil { m.spec = nil } }.keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(20)
            .confirmationDialog("이번 실행에서 만든 리소스를 모두 지울까요?", isPresented: $confirmClean) {
                Button("지우기", role: .destructive) { m.cleanBuild() }
            } message: { Text("볼륨까지 지우며 되돌릴 수 없습니다. 이번 실행 전에 있던 리소스는 건드리지 않습니다.") }
        }
    }

    private func ipTable(_ b: AppModel.Build) -> String {
        b.steps.filter { $0.kind == "포트" }.map { "\($0.id)\t\($0.note)" }.joined(separator: "\n")
    }

    @ViewBuilder private func icon(_ s: StepState.Status, running: Bool) -> some View {
        switch s {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: if running { ProgressView().controlSize(.mini) } else { Image(systemName: "questionmark.circle").foregroundStyle(.secondary) }
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }
}
