// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "openstack-cluster-setup",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ClusterCore"),
        .executableTarget(name: "ClusterSetup", dependencies: ["ClusterCore"]),
        // Xcode 없이(Command Line Tools만으로) 돌릴 수 있는 테스트 실행 파일
        .executableTarget(name: "selftest", dependencies: ["ClusterCore"]),
    ]
)
