import AppKit
import ClusterCore
import SwiftUI
import UniformTypeIdentifiers

struct EnvironmentsView: View {
    @EnvironmentObject var m: AppModel
    @State private var target: String?
    @State private var typed = ""

    var body: some View {
        let envs = m.inventory.environments
        if envs.isEmpty {
            ContentUnavailableView("아직 만든 환경이 없습니다", systemImage: "square.stack.3d.up", description: Text("이 앱으로 만든 환경만 여기에 나옵니다."))
        } else {
            List {
                ForEach(envs.keys.sorted(), id: \.self) { env in
                    Section {
                        ForEach(envs[env]!) { r in
                            HStack {
                                Text(r.kind.rawValue).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                                Text(r.name).textSelection(.enabled)
                                Spacer()
                                Text(r.ips.joined(separator: ", ")).textSelection(.enabled)
                                Text(r.status.lowercased()).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                            }
                        }
                    } header: {
                        HStack {
                            Text(env).font(.headline)
                            Spacer()
                            Button("환경 삭제", role: .destructive) { typed = ""; target = env }.disabled(m.build?.running == true)
                        }
                    }
                }
            }
            .alert("\(target ?? "") 환경을 삭제할까요?", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target) { env in
                TextField(env, text: $typed)
                Button("삭제", role: .destructive) { if typed == env { m.delete(envs[env] ?? []) } }.disabled(typed != env)
                Button("취소", role: .cancel) {}
            } message: { env in
                Text("VM, 서버 그룹, 포트, 볼륨 \(envs[env]?.count ?? 0)개와 그 안의 데이터가 모두 지워지며 되돌릴 수 없습니다. 계속하려면 \(env)을(를) 입력하세요.")
            }
        }
    }
}

struct TransferView: View {
    @EnvironmentObject var m: AppModel
    @State private var files: [URL] = []
    @State private var selected: Set<String> = []
    @State private var manualIP = ""
    @State private var user = "root"
    @State private var password = ""
    @State private var directory = "/root/ansible"
    @State private var viaServer = true
    @State private var hovering = false
    @State private var results: [String] = []

    /// 이 앱이 관리망 포트에 남긴 VM 이름 태그로 (이름, IP)를 찾는다.
    private var vms: [(name: String, ip: String)] {
        m.inventory.resources.compactMap { r in r.vm.flatMap { v in r.ips.first.map { (v, $0) } } }.sorted { $0.0 < $1.0 }
    }
    private var targets: [(name: String, ip: String)] {
        let ip = manualIP.trimmingCharacters(in: .whitespaces)
        return vms.filter { selected.contains($0.ip) } + (ip.isEmpty ? [] : [(ip, ip)])
    }

    var body: some View {
        Form {
            Section("보낼 파일") {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Ansible 파일이나 폴더를 여기로 끌어다 놓으세요")
                    Button("Finder에서 찾기…", action: pick)
                }
                .frame(maxWidth: .infinity, minHeight: 130)
                .background(hovering ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundStyle(.secondary) }
                .dropDestination(for: URL.self) { urls, _ in add(urls); return true } isTargeted: { hovering = $0 }
                ForEach(files, id: \.self) { f in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().frame(width: 18, height: 18)
                        Text(f.lastPathComponent).help(f.path)
                        Spacer()
                        Button { files.removeAll { $0 == f } } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("\(f.lastPathComponent) 빼기")
                    }
                }
            }
            Section("받을 VM") {
                ForEach(vms, id: \.ip) { vm in
                    Toggle(isOn: Binding(get: { selected.contains(vm.ip) }, set: { if $0 { selected.insert(vm.ip) } else { selected.remove(vm.ip) } })) {
                        Text(vm.name); Text(vm.ip)
                    }.toggleStyle(.checkbox)
                }
                TextField("다른 IP 직접 입력", text: $manualIP, prompt: Text("예: 192.0.2.20"))
            }
            Section("접속 방법") {
                TextField("VM 계정", text: $user)
                SecureField("VM 비밀번호", text: $password)
                TextField("받을 폴더", text: $directory)
                Toggle(isOn: $viaServer) {
                    Text("물리 서버를 거쳐서 보내기")
                    Text("이 Mac에서 VM으로 바로 접속할 수 있으면 꺼도 됩니다.")
                }
            }
            Section {
                HStack {
                    VStack(alignment: .leading) { ForEach(results, id: \.self) { Text($0).textSelection(.enabled) } }
                    Spacer()
                    Button("보내기", action: send).keyboardShortcut(.defaultAction)
                        .disabled(files.isEmpty || targets.isEmpty || user.isEmpty || password.isEmpty || directory.isEmpty)
                }
            }
        }.formStyle(.grouped)
    }

    private func add(_ urls: [URL]) { for u in urls where u.isFileURL && !files.contains(u) { files.append(u) } }

    private func pick() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.prompt = "추가"
        if p.runModal() == .OK { add(p.urls) }
    }

    private func send() {
        guard let ssh = m.ssh else { return }
        let targets = targets, files = files
        results = []
        m.perform("\(targets.count)대에 파일을 보내는 중…") {
            for t in targets {
                do {
                    try await ssh.upload(files, to: Login(host: t.ip, user: user), password: password, directory: directory, viaServer: viaServer)
                    results.append("\(t.name): 완료")
                } catch {
                    results.append("\(t.name): 실패")
                    throw error
                }
            }
        }
    }
}
