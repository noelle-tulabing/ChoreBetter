// swift-tools-version: 6.0
// End-to-end tests: the app's own ChoreBackend + DemoStore (symlinked, not copied) against the live
// Supabase project. Run `supabase/e2e_reset.sql` first; see README "End-to-end tests".
import PackageDescription

let package = Package(
    name: "ChoreBetterE2E",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/supabase/supabase-swift.git", exact: "2.55.8")],
    targets: [
        .target(name: "ChoreApp", dependencies: [.product(name: "Supabase", package: "supabase-swift")]),
        .testTarget(name: "E2ETests", dependencies: ["ChoreApp", .product(name: "Supabase", package: "supabase-swift")]),
    ]
)
