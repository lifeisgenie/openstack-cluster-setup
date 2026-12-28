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
            @MainActor func shot(_ name: String) async throws {
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780), styleMask: [.titled], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                let v = NSHostingView(rootView: RootView().environmentObject(m).background(Color(nsColor: .windowBackgroundColor)))
                w.contentView = v
                w.orderBack(nil)
                try await Task.sleep(nanoseconds: 900_000_000)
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
            @MainActor func idle() async throws { repeat { try await Task.sleep(nanoseconds: 200_000_000) } while m.busy != nil || m.build?.running == true }
            do {
                m.servers = []
                try await shot("1-login")
                m.connect(Login(host: "127.0.0.1", port: port), password: "test-only", remember: false)
                try await idle(); try await shot("2-openrc")
                m.useCloud(); try await idle(); try await shot("3-mode")
                m.spec = SetupSpec(mode: .engine)
                m.spec!.owner = "sjhan"
                try await shot("4-engine-incomplete")
                m.spec!.imageID = "img1"; m.spec!.groups[0].flavorID = "f1"; m.spec!.groups[0].dataSizes = [100, 200]
                m.spec!.networks[0].networkID = "net-ops"; m.spec!.networks[1].networkID = "net-ovs"
                try await shot("5-engine")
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
