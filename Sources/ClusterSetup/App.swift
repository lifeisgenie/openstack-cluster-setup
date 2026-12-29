import AppKit
import ClusterCore
import SwiftUI

@main
struct ClusterSetupApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("OpenStack Cluster Setup", id: "main") {
            RootView().environmentObject(model)
                .frame(minWidth: 960, minHeight: 640)
                .onAppear { delegate.model = model; model.removeOldPasswords(); model.checkUpdate(manual: false) }
        }
        .commands {
            CommandGroup(after: .appInfo) { Button("업데이트 확인…") { model.checkUpdate(manual: true) } }
        }
        .defaultSize(width: 1120, height: 780)
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_: Notification) {
        signal(SIGPIPE, SIG_IGN)
        #if DEBUG
        Snapshots.runIfRequested()
        // 개발용: 버튼을 누른 것처럼 바로 업데이트한다.
        if ProcessInfo.processInfo.environment["OCS_UPDATE_NOW"] != nil {
            Task { @MainActor in try? await Task.sleep(nanoseconds: 1_500_000_000); model?.installUpdate()
                while model?.error == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
                try? model?.error?.message.write(toFile: "/tmp/ocs-update-error.txt", atomically: true, encoding: .utf8) }
        }
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard model?.build?.running == true else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "아직 만드는 중입니다."
        a.informativeText = "지금 종료하면 일부만 만들어진 채로 남습니다. 남은 것은 나중에 환경 목록에서 지울 수 있습니다."
        a.addButton(withTitle: "계속 만들기")
        a.addButton(withTitle: "종료")
        return a.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
    func applicationWillTerminate(_: Notification) { MainActor.assumeIsolated { model?.ssh?.close() } }
}

struct RootView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if let v = m.newVersion {
                HStack {
                    Label("새 버전 \(v)이 나왔습니다. (지금 버전 \(AppModel.version))", systemImage: "arrow.down.circle.fill")
                    Spacer()
                    Button("바뀐 점 보기") { NSWorkspace.shared.open(Updates.page) }
                    Button("지금 업데이트") { m.installUpdate() }.buttonStyle(.borderedProminent)
                        .disabled(m.build?.running == true)
                        .help(m.build?.running == true ? "만들기가 끝나면 업데이트할 수 있습니다." : "앱을 바꾸고 다시 엽니다. 서버에는 다시 로그인해야 합니다.")
                    Button { m.newVersion = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help("이번에는 닫기").accessibilityLabel("새 버전 알림 닫기")
                }.padding(.horizontal, 14).padding(.vertical, 8).background(Color.accentColor.opacity(0.15))
            }
            switch m.phase {
            case .login: LoginView()
            case .openrc: OpenrcView()
            case .main: MainView()
            }
        }
        .alert("업데이트 확인", isPresented: Binding(get: { m.updateMessage != nil }, set: { if !$0 { m.updateMessage = nil } })) {
            Button("확인") {}
        } message: { Text(m.updateMessage ?? "") }
        .disabled(m.busy != nil)
        .overlay {
            if let b = m.busy {
                ZStack {
                    Color.black.opacity(0.12)
                    HStack(spacing: 12) { ProgressView().controlSize(.small); Text(b) }
                        .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                }.ignoresSafeArea()
            }
        }
        .alert("문제가 있습니다", isPresented: Binding(get: { m.error != nil }, set: { if !$0 { m.error = nil } }), presenting: m.error) { e in
            if let h = e.changedHostKey {
                Button("저장된 키 지우기", role: .destructive) {
                    Task {
                        // 로그인 전이면 입력한 SSH 포트, VM 전송이면 22번의 키
                        for p in Set(m.servers.filter { $0.login.host == h }.map(\.login.port) + [22]) { await SSHSession.forgetHostKey(h, port: p) }
                    }
                }
                Button("취소", role: .cancel) {}
            } else { Button("확인") {} }
        } message: { Text($0.message) }
    }
}

struct LoginView: View {
    @EnvironmentObject var m: AppModel
    @State private var host = ""
    @State private var port = "22"
    @State private var user = "root"
    @State private var password = ""
    @FocusState private var typing: Bool

    private func go() { m.connect(Login(host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 0, user: user), password: password) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading) {
                Text("저장된 서버").font(.headline).padding([.top, .horizontal])
                if m.servers.isEmpty {
                    Text("로그인하면 여기에 저장됩니다.").font(.callout).foregroundStyle(.secondary).padding(.horizontal)
                    Spacer()
                } else {
                    List(m.servers) { s in
                        Button { fill(s) } label: {
                            VStack(alignment: .leading) {
                                Text(s.login.host)
                                Text("\(s.login.user), 포트 \(String(s.login.port))").font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { Button("목록에서 지우기", role: .destructive) { m.forget(s) } }
                    }.scrollContentBackground(.hidden)
                }
            }
            .frame(width: 240).background(.quaternary.opacity(0.4))
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("물리 서버 로그인").font(.title2.bold())
                Text("Contrabass Engine이 설치된 서버에 SSH로 접속합니다.").foregroundStyle(.secondary)
                Form {
                    TextField("서버 IP", text: $host, prompt: Text("예: 192.0.2.10"))
                    TextField("SSH 포트", text: $port)
                    TextField("계정", text: $user)
                    SecureField("비밀번호", text: $password).focused($typing).onSubmit(go)
                }.formStyle(.grouped).scrollDisabled(true).frame(height: 220)
                HStack {
                    Spacer()
                    Button("로그인", action: go).keyboardShortcut(.defaultAction).controlSize(.large)
                        .disabled(host.isEmpty || user.isEmpty || password.isEmpty)
                }
            }
            .frame(width: 460).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if host.isEmpty, let s = m.servers.first { fill(s) } }
    }

    private func fill(_ s: SavedServer) {
        host = s.login.host; port = String(s.login.port); user = s.login.user
        password = ""
        typing = true   // 저장된 서버를 고르면 비밀번호만 치면 된다.
    }
}

struct OpenrcView: View {
    @EnvironmentObject var m: AppModel
    @State private var manual = false
    @State private var advanced = false

    /// 파일이 바뀌면 전에 고른 프로젝트는 맞지 않을 수 있어 비운다.
    private func setPath(_ p: String) {
        if p != m.cloud.openrc { m.cloud = CloudEnv(openrc: p, before: m.cloud.before) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("OpenStack 환경 선택").font(.title2.bold())
            Text("\(m.login?.host ?? "")에서 source 할 openrc 파일을 고르세요.").foregroundStyle(.secondary)
            Form {
                if m.openrcs.isEmpty {
                    Text("openrc 파일을 자동으로 찾지 못했습니다. 경로를 직접 적어 주세요.")
                } else {
                    Picker("openrc 파일", selection: Binding(get: { manual ? nil : m.cloud.openrc }, set: {
                        manual = $0 == nil
                        setPath($0 ?? "")
                    })) {
                        ForEach(m.openrcs, id: \.self) { Text($0).tag(Optional($0)) }
                        Divider()
                        Text("직접 입력").tag(String?.none)
                    }
                }
                if manual {
                    TextField("파일 경로", text: Binding(get: { m.cloud.openrc }, set: setPath), prompt: Text("예: /root/contrabass-openrc"))
                }
                DisclosureGroup("고급 설정", isExpanded: $advanced) {
                    TextField(text: $m.cloud.before, prompt: Text("예: source /opt/venv/bin/activate")) {
                        Text("먼저 실행할 명령")
                        Text("openstack 명령이 가상환경 안에 있을 때만 적습니다.")
                    }
                }
            }.formStyle(.grouped).scrollDisabled(true).frame(height: 125 + (manual ? 38 : 0) + (advanced ? 55 : 0))
            HStack {
                Button("다른 서버로 로그인") { m.disconnect() }
                Spacer()
                Button("계속") { m.useCloud() }.keyboardShortcut(.defaultAction).controlSize(.large).disabled(m.cloud.openrc.isEmpty)
            }
        }
        .frame(width: 600).frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            manual = !m.openrcs.contains(m.cloud.openrc)
            advanced = !m.cloud.before.isEmpty
        }
    }
}

struct MainView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { m.page }, set: { if let p = $0 { m.page = p } })) {
                Label("새로 만들기", systemImage: "plus.square").tag(AppModel.Page.create)
                Label("환경 목록", systemImage: "square.stack.3d.up").tag(AppModel.Page.environments)
                Label("파일 보내기", systemImage: "arrow.up.doc").tag(AppModel.Page.transfer)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.login?.host ?? "").font(.callout.bold())
                    Text((m.cloud.openrc as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    Text("프로젝트: \(m.inventory.projectName)").font(.caption).foregroundStyle(.secondary)
                    Button("연결 끊기") { m.disconnect() }.disabled(m.build?.running == true).padding(.top, 6)
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        } detail: {
            VStack(spacing: 0) {
                if !m.inventory.warnings.isEmpty {
                    Label(m.inventory.warnings.joined(separator: "\n"), systemImage: "exclamationmark.triangle")
                        .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(.yellow.opacity(0.2))
                }
                switch m.page {
                case .create:
                    if m.build != nil { BuildView() } else if m.spec != nil { CreateView() } else { ModeView() }
                case .environments: EnvironmentsView()
                case .transfer: TransferView()
                }
            }
            .toolbar { Button { m.refresh() } label: { Label("새로 고침", systemImage: "arrow.clockwise") }.disabled(m.build?.running == true) }
        }
    }
}
