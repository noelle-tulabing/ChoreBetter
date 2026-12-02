import Foundation
import Supabase
import XCTest
@testable import ChoreApp

/// End-to-end checks of the FR/NFR spreadsheet against the live Supabase project, using the app's
/// own ChoreBackend + DemoStore and three real signed-in accounts (manager, member, outsider).
///
/// Every check reloads state into a *fresh store* from the server, so a pass means the data really
/// persisted and the server's security rules held, not just that local state changed.
///
/// Tests are numbered because they share one household and run in order (XCTest runs methods
/// alphabetically); test00 wipes the e2e accounts' data. Run ios/E2E/run.sh (one-time setup:
/// supabase/e2e_setup.sql and ios/E2E/.e2e_password).
@MainActor
final class RequirementsE2ETests: XCTestCase {
    // UTC so "today" matches the server's day check regardless of the machine's time zone.
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    var cal: Calendar { Self.utc }
    var today: Date { cal.startOfDay(for: Date()) }
    var yesterday: Date { cal.date(byAdding: .day, value: -1, to: today)! }

    @MainActor struct Account {
        let client: SupabaseClient
        let backend: ChoreBackend
        let store: DemoStore
        var id: String { store.personID }
    }

    final class MemoryStorage: AuthLocalStorage, @unchecked Sendable {
        private var data: [String: Data] = [:]
        func store(key: String, value: Data) throws { data[key] = value }
        func retrieve(key: String) throws -> Data? { data[key] }
        func remove(key: String) throws { data[key] = nil }
    }

    /// One sign-in per account per run (Supabase rate-limits password sign-ins).
    static var clients: [String: SupabaseClient] = [:]

    /// Returns a brand-new store loaded from the server, i.e. what the app does after launch.
    func login(_ who: String) async throws -> Account {
        guard let password = ProcessInfo.processInfo.environment["E2E_PASSWORD"] else {
            throw XCTSkip("Set E2E_PASSWORD (see supabase/e2e_reset.sql).")
        }
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ChoreBetter/Info.plist")
        let info = try XCTUnwrap(NSDictionary(contentsOf: plist) as? [String: String])
        let client: SupabaseClient
        if let cached = Self.clients[who] {
            client = cached
        } else {
            client = SupabaseClient(
                supabaseURL: try XCTUnwrap(URL(string: info["SUPABASE_URL"] ?? "")),
                supabaseKey: try XCTUnwrap(info["SUPABASE_PUBLISHABLE_KEY"]),
                options: SupabaseClientOptions(auth: .init(storage: MemoryStorage(), emitLocalSessionAsInitialSession: true)))
            try await client.auth.signIn(email: "e2e-\(who)@chorebetter.test", password: password)
            Self.clients[who] = client
        }
        let backend = ChoreBackend(client: client, calendar: cal)
        let store = DemoStore(backend: backend)
        await store.reload()
        XCTAssertNil(store.syncError, "load failed: \(store.syncError ?? "")")
        return Account(client: client, backend: backend, store: store)
    }

    func chore(_ named: String, in a: Account) throws -> Chore {
        try XCTUnwrap(a.store.chores.first { $0.title == named }, "chore '\(named)' not found")
    }

    /// users.reward_points as the server sees it.
    func serverPoints(_ a: Account) async throws -> Int {
        struct Row: Decodable { let reward_points: Int }
        let row: Row = try await a.client.from("users").select("reward_points").eq("id", value: a.id).single().execute().value
        return row.reward_points
    }

    func assertRejected(_ message: String, _ op: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await op(); XCTFail("Expected rejection: \(message)", file: file, line: line) } catch {}
    }

    /// Wipes the e2e accounts' data so every run starts clean (the function only accepts e2e accounts).
    func test00_resetTestData() async throws {
        let manager = try await login("manager")
        try await manager.client.rpc("e2e_reset").execute()
    }

    // MARK: FR-01  The system shall create an empty chore list

    func test01_FR01_newUserHasAnEmptyList() async throws {
        let manager = try await login("manager")
        let list = try XCTUnwrap(manager.store.activeList, "a signed-in user has a list")
        XCTAssertEqual(list.name, "Household chores")
        XCTAssertTrue(manager.store.chores.isEmpty, "the list starts empty")
        XCTAssertTrue(manager.store.canManage)
    }

    // MARK: FR-06  Family managers can share lists; the user can then view them

    func test02_FR06_managerSharesList() async throws {
        let manager = try await login("manager")
        let member = try await login("member")
        XCTAssertEqual(member.store.activeList?.ownerID, member.id, "before sharing, the member only has their own list")

        try manager.store.share(with: member.id)
        await manager.store.reload()
        XCTAssertNil(manager.store.syncError)

        let fresh = try await login("member")
        XCTAssertEqual(fresh.store.activeList?.ownerID, manager.id, "member now sees the manager's list")
        XCTAssertFalse(fresh.store.canManage, "members cannot manage")
    }

    // MARK: FR-02  Add a chore to an existing list

    func test03_FR02_addChorePersists() async throws {
        let manager = try await login("manager")
        try manager.store.saveChore(existing: nil, title: "Dishes", points: 20, assigneeID: manager.store.members.first { $0.id != manager.id }?.id,
                                    frequency: .daily, date: yesterday)
        try manager.store.saveChore(existing: nil, title: "Trash", points: 10, assigneeID: manager.store.members.first { $0.id != manager.id }?.id,
                                    frequency: .daily, date: today)
        await manager.store.reload()
        XCTAssertNil(manager.store.syncError)

        let fresh = try await login("manager")
        let dishes = try chore("Dishes", in: fresh)
        XCTAssertEqual(dishes.points, 20)
        XCTAssertEqual(dishes.frequency, .daily)
        XCTAssertEqual(dishes.startDate, yesterday)
        XCTAssertNotNil(dishes.assigneeID)

        XCTAssertThrowsError(try fresh.store.saveChore(existing: nil, title: "  ", points: 5, assigneeID: nil, frequency: .daily, date: today), "blank name")
        XCTAssertThrowsError(try fresh.store.saveChore(existing: nil, title: "Bad", points: 0, assigneeID: nil, frequency: .daily, date: today), "zero points")
    }

    // MARK: FR-03  Users can view lists shared to them

    func test04_FR03_memberSeesSharedListAndChores() async throws {
        let member = try await login("member")
        XCTAssertEqual(member.store.visibleLists.count, 1)
        XCTAssertEqual(Set(member.store.chores.map(\.title)), ["Dishes", "Trash"])
        let mine = member.store.visibleChores(on: today, mine: true, all: false)
        XCTAssertEqual(Set(mine.map(\.title)), ["Dishes", "Trash"], "the member's assigned chores show on today")
    }

    // MARK: NFR-01  A user shall not view a list not shared with them

    func test05_NFR01_outsiderCannotSeeOrTouchUnsharedList() async throws {
        let outsider = try await login("outsider")
        let member = try await login("member")
        XCTAssertNotEqual(outsider.store.activeList?.ownerID, member.store.activeList?.ownerID)
        XCTAssertTrue(outsider.store.chores.isEmpty, "no chores from another household")
        XCTAssertTrue(outsider.store.rewards.isEmpty)

        // Straight to the database, bypassing the UI: row-level security must still hold.
        let rows: [[String: AnyJSON]] = try await outsider.client.from("tasks").select("uid").execute().value
        XCTAssertTrue(rows.isEmpty, "outsider can't read tasks they don't share")
        let stolen = try chore("Dishes", in: member)
        await assertRejected("complete someone else's chore") { try await outsider.backend.complete(stolen, on: self.today) }
        await assertRejected("edit someone else's chore") {
            var edited = stolen; edited.title = "Hacked"
            try await outsider.backend.save(edited)
        }
        let fresh = try await login("member")
        XCTAssertEqual(try chore("Dishes", in: fresh).title, "Dishes", "the chore was not changed")
    }

    // MARK: NFR-03  Chores with no frequency are not assigned

    func test06_NFR03_noFrequencyChoreIsNeverScheduled() async throws {
        let manager = try await login("manager")
        let memberID = try XCTUnwrap(manager.store.members.first { $0.id != manager.id }?.id)
        try manager.store.saveChore(existing: nil, title: "Someday", points: 50, assigneeID: memberID, frequency: .none, date: today)
        await manager.store.reload()

        let member = try await login("member")
        let someday = try chore("Someday", in: member)
        XCTAssertFalse(someday.isScheduled(on: today, calendar: cal))
        XCTAssertFalse(member.store.visibleChores(on: today, mine: true, all: false).contains { $0.title == "Someday" },
                       "an unscheduled chore doesn't appear on the member's day")
        XCTAssertThrowsError(try member.store.toggle(someday, on: today))
        await assertRejected("server also refuses to complete it") { try await member.backend.complete(someday, on: self.today) }
        let pts1 = try await serverPoints(member)
        XCTAssertEqual(pts1, 0, "no points were awarded")
    }

    // MARK: FR-04 + FR-07  Check off a chore; points are added to the account

    func test07_FR04_FR07_completingAwardsPointsOnce() async throws {
        let member = try await login("member")
        let dishes = try chore("Dishes", in: member)
        try member.store.toggle(dishes, on: today)
        await member.store.reload()
        XCTAssertNil(member.store.syncError)
        XCTAssertEqual(member.store.points, 20)

        let fresh = try await login("member")
        XCTAssertNotNil(fresh.store.completion(for: try chore("Dishes", in: fresh), on: today), "completion persisted")
        XCTAssertEqual(fresh.store.points, 20, "points persisted, with no streak bonus on a first day")
        let pts1 = try await serverPoints(fresh)
        XCTAssertEqual(pts1, 20, "server balance matches")

        try await member.backend.complete(dishes, on: today) // a second tap must not pay twice
        let pts2 = try await serverPoints(fresh)
        XCTAssertEqual(pts2, 20, "no duplicate award")

        let manager = try await login("manager")
        XCTAssertEqual(manager.store.completions.count, 1, "the manager sees the member's completion")
    }

    // MARK: NFR-02  Completed chores reward points within a short time

    func test08_NFR02_rewardArrivesQuickly() async throws {
        let member = try await login("member")
        let trash = try chore("Trash", in: member)
        let start = Date()
        try member.store.toggle(trash, on: today)
        await member.store.reload() // waits for the write to reach the server, then re-reads
        let before = try await serverPoints(member)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(before, 30)
        // The spreadsheet gives no number for "short time"; 2 s (write + read round trip) is our assumption.
        XCTAssertLessThan(elapsed, 2.0, "toggle -> persisted reward took \(elapsed)s")
    }

    // MARK: FR-05  Extending a streak gives bonus rewards

    func test09_FR05_streakExtendsAndPaysBonus() async throws {
        let member = try await login("member")
        let before = try await serverPoints(member)
        XCTAssertEqual(before, 30, "two completions today, no previous day yet: no bonus")
        XCTAssertEqual(member.store.streak, 1)

        let dishes = try chore("Dishes", in: member)
        try await member.backend.complete(dishes, on: yesterday) // yesterday + today = a 2-day streak
        await member.store.reload()

        XCTAssertEqual(member.store.streak, 2)
        let pts1 = try await serverPoints(member)
        XCTAssertEqual(pts1, before + 20 + 5, "chore points plus the 5-point streak bonus, once for the day")
        XCTAssertEqual(member.store.points, before + 25, "the app and server agree")
    }

    // MARK: FR-08  Managers add rewards to the point store

    func test10_FR08_managerAddsRewardsMembersCant() async throws {
        let manager = try await login("manager")
        try manager.store.addReward(title: "Movie night", cost: 30, minutes: 0)
        try manager.store.addReward(title: "Big prize", cost: 1000, minutes: 0)
        try manager.store.addReward(title: "Screen time", cost: 10, minutes: 30)
        await manager.store.reload()
        XCTAssertNil(manager.store.syncError)

        let member = try await login("member")
        XCTAssertEqual(Set(member.store.currentRewards.map(\.title)), ["Movie night", "Big prize", "Screen time"])
        XCTAssertThrowsError(try member.store.addReward(title: "Free money", cost: 1, minutes: 0), "members can't add rewards")
        let sneaky = Reward(id: UUID(), listID: member.store.activeList!.id, title: "Free money", cost: 1, screenMinutes: 0)
        await assertRejected("server refuses a member's reward") { try await member.backend.add(sneaky) }
    }

    // MARK: NFR-05  Can't redeem without enough points

    func test11_NFR05_cannotRedeemWithoutEnoughPoints() async throws {
        let member = try await login("member")
        let balance = try await serverPoints(member)
        let big = try XCTUnwrap(member.store.currentRewards.first { $0.title == "Big prize" })
        XCTAssertLessThan(balance, big.cost)
        XCTAssertThrowsError(try member.store.redeem(big))
        await assertRejected("server refuses too") { try await member.backend.redeem(big) }
        let pts1 = try await serverPoints(member)
        XCTAssertEqual(pts1, balance, "points unchanged")
        let fresh = try await login("member")
        XCTAssertTrue(fresh.store.history.isEmpty, "nothing was redeemed")
    }

    // MARK: FR-09  Redeem a reward; it is given and the points are used

    func test12_FR09_redeemSpendsExactPoints() async throws {
        let member = try await login("member")
        let balance = try await serverPoints(member)
        let movie = try XCTUnwrap(member.store.currentRewards.first { $0.title == "Movie night" })
        try member.store.redeem(movie)
        await member.store.reload()
        XCTAssertNil(member.store.syncError)

        let fresh = try await login("member")
        XCTAssertEqual(fresh.store.history.map(\.title), ["Movie night"], "redemption recorded")
        XCTAssertEqual(fresh.store.points, balance - movie.cost)
        let pts1 = try await serverPoints(fresh)
        XCTAssertEqual(pts1, balance - movie.cost, "exactly the cost was deducted")
    }

    // MARK: FR-10 / NFR-04  Screen time (NOT implemented: only the safe failure mode is asserted)

    func test13_FR10_screenTimeIsUnavailableAndNeverCharges() async throws {
        let member = try await login("member")
        let balance = try await serverPoints(member)
        let screen = try XCTUnwrap(member.store.currentRewards.first { $0.screenMinutes > 0 })
        XCTAssertThrowsError(try member.store.redeem(screen))
        await assertRejected("server refuses screen-time redemption") { try await member.backend.redeem(screen) }
        let pts1 = try await serverPoints(member)
        XCTAssertEqual(pts1, balance, "no points are taken for a reward that can't be delivered")
    }
}
