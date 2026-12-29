#if DEBUG
import AppKit
import ClusterCore
import SwiftUI

/// 개발용: OCS_SNAPSHOT=<폴더> OCS_TEST_PORT=<포트> 로 실행하면 가짜 서버에 붙어 화면을 PNG로 남긴다.
@MainActor
enum Snapshots {
    static func runIfRequested() {
        let e = ProcessInfo.processInfo.environment
        guard let dir = e["OCS_SNAPSHOT"], let port = e["OCS_TEST_PORT"].flatMap(Int.init) else { return }
        Task {
            let m = AppModel()
            @MainActor func shot(_ name: String, scroll: CGFloat = 0) async throws {
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780), styleMask: [.titled], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                let v = NSHostingView(rootView: RootView().environmentObject(m).background(Color(nsColor: .windowBackgroundColor)))
                w.contentView = v
                w.orderBack(nil)
                try await Task.sleep(nanoseconds: 900_000_000)
                if scroll > 0 {
                    func scrolls(_ x: NSView) -> [NSScrollView] { ((x as? NSScrollView).map { [$0] } ?? []) + x.subviews.flatMap(scrolls) }
                    if let s = scrolls(v).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) {
                        s.contentView.scroll(to: NSPoint(x: 0, y: scroll)); s.reflectScrolledClipView(s.contentView)
                        try await Task.sleep(nanoseconds: 500_000_000)
                    }
                }
                let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: rep)
                // 사이드바는 별도 레이어라 전체 캡처에 안 나온다. 목록만 따로 남긴다.
                func outline(_ x: NSView) -> NSOutlineView? { (x as? NSOutlineView) ?? x.subviews.lazy.compactMap(outline).first }
                if let o = outline(v), let r = o.bitmapImageRepForCachingDisplay(in: o.bounds) {
                    o.cacheDisplay(in: o.bounds, to: r)
                    try r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + "-sidebar.png"))
                }
                try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
                w.close()
            }
            @MainActor func render(_ view: some View, _ w: CGFloat, _ h: CGFloat, _ name: String) async throws {
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.titled], backing: .buffered, defer: false)
                win.isReleasedWhenClosed = false
                let v = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
                win.contentView = v; win.orderBack(nil)
                try await Task.sleep(nanoseconds: 500_000_000)
                let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
                v.cacheDisplay(in: v.bounds, to: r)
                try r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
                win.close()
            }
            @MainActor func idle() async throws { repeat { try await Task.sleep(nanoseconds: 200_000_000) } while m.busy != nil || m.build?.running == true }
            do {
                m.servers = []
                try await shot("1-login")
                m.newVersion = "9.9.9"; try await shot("1b-update"); m.newVersion = nil
                m.connect(Login(host: "127.0.0.1", port: port), password: "test-only")
                try await idle(); try await shot("2-openrc")
                let found = m.cloud
                m.cloud = CloudEnv(openrc: "/opt/my-openrc", before: "source /opt/venv/bin/activate"); try await shot("2b-openrc-manual")
                m.cloud = found
                m.useCloud(); try await idle(); try await shot("3-mode")
                m.spec = SetupSpec(mode: .engine)
                m.spec!.owner = "sjhan"
                try await shot("4-engine-incomplete")
                m.spec!.imageID = "img1"; m.spec!.groups[0].flavorID = "f1"; m.spec!.groups[0].dataSizes = [100, 200]
                m.spec!.networks[0].networkID = "net-ops"; m.spec!.networks[1].networkID = "net-ovs"
                try await shot("5a-ops-empty", scroll: 760)
                m.spec!.vipIP = "10.10.0.200"; m.spec!.networks[0].ips = ["10.10.0.201", "10.10.0.202", "10.10.0.203"]
                try await shot("5-engine")
                let filter = m.networkFilter
                m.networkFilter = "ops-net / ovs-net"; try await shot("5b-engine-ports", scroll: 700); m.networkFilter = filter
                do {
                    let v = SearchList(label: "이미지", selection: .constant("img1"), choices: m.inventory.images.map { Choice(id: $0.id, title: $0.name, detail: "2 GB", badge: $0.format) }, none: nil, query: "", close: {})
                    try await render(v, 440, 340, "5c-search")
                    let q = SearchList(label: "이미지", selection: .constant(nil), choices: m.inventory.images.map { Choice(id: $0.id, title: $0.name, badge: $0.format) }, none: nil, query: "iso", close: {})
                    try await render(q, 440, 340, "5d-search-iso")
                }
                m.startBuild()
                try await Task.sleep(nanoseconds: 9_000_000_000); try await shot("6-building")
                try await idle(); try await shot("7-done")
                m.page = .environments; try await shot("8-environments")
                m.page = .transfer; try await shot("9-transfer")
                m.build = nil; m.page = .create; m.choose(.portal); try await shot("10-portal")
                if let e = m.error { print("ERROR", e.message) }
                m.forget(SavedServer(login: Login(host: "127.0.0.1", port: port)))
            } catch { print("ERROR", error) }
            m.ssh?.close()
            exit(0)
        }
    }
}
#endif
