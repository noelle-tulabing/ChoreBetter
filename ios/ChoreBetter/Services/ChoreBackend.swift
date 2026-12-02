//
//  ChoreBackend.swift
//  ChoreBetter
//
//  Supabase persistence for DemoStore, built on Tyler's `users` / `tasks` tables.
//  See supabase/chorebetter_schema.sql for the mapping:
//    household (manager + linked users)  -> the app's one chore list
//    tasks row                           -> Chore (name, reward_value = points, belongs_to = assignee,
//                                           due_date = start day as days since 1970-01-01)
//    users.reward_points                 -> point balance (maintained server-side)
//  Row-level security and the complete/uncomplete/redeem/link functions are the authority; the
//  store's local checks only make the UI responsive.
//

import Foundation
import Supabase

struct ChoreBackend: ChorePersistence {
    let client: SupabaseClient
    var calendar: Calendar = .current

    // MARK: Records (read)

    private struct UserRecord: Decodable {
        let id: Int, name: String?, belongsTo: Int
        enum CodingKeys: String, CodingKey { case id, name, belongsTo = "belongs_to" }
    }
    private struct TaskRecord: Decodable {
        let uid: UUID, name: String?, belongsTo: Int?, rewardValue: Int?, dueDate: Int, frequency: String, householdID: Int?
        enum CodingKeys: String, CodingKey {
            case uid, name, frequency
            case belongsTo = "belongs_to", rewardValue = "reward_value", dueDate = "due_date", householdID = "household_id"
        }
    }
    private struct CompletionRecord: Decodable {
        let taskUID: UUID, day: String, personID: Int, points: Int
        enum CodingKeys: String, CodingKey { case taskUID = "task_uid", day, personID = "person_id", points }
    }
    private struct RewardRecord: Decodable {
        let id: UUID, householdID: Int, title: String, cost: Int, screenMinutes: Int
        enum CodingKeys: String, CodingKey { case id, title, cost, householdID = "household_id", screenMinutes = "screen_minutes" }
    }
    private struct RedemptionRecord: Decodable {
        let personID: Int, title: String, cost: Int
        enum CodingKeys: String, CodingKey { case title, cost, personID = "person_id" }
    }

    // MARK: Records (write)

    private struct TaskWrite: Encodable {
        let uid: UUID, name: String, belongsTo: Int?, rewardValue: Int, dueDate: Int, frequency: String, householdID: Int
        enum CodingKeys: String, CodingKey {
            case uid, name, frequency
            case belongsTo = "belongs_to", rewardValue = "reward_value", dueDate = "due_date", householdID = "household_id"
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(uid, forKey: .uid)
            try c.encode(name, forKey: .name)
            try c.encode(belongsTo, forKey: .belongsTo) // explicit null so un-assigning sticks
            try c.encode(rewardValue, forKey: .rewardValue)
            try c.encode(dueDate, forKey: .dueDate)
            try c.encode(frequency, forKey: .frequency)
            try c.encode(householdID, forKey: .householdID)
        }
    }
    private struct RewardWrite: Encodable {
        let id: UUID, householdID: Int, title: String, cost: Int, screenMinutes: Int
        enum CodingKeys: String, CodingKey { case id, title, cost, householdID = "household_id", screenMinutes = "screen_minutes" }
    }
    private struct CompleteArgs: Encodable {
        let task: String, day: String
        enum CodingKeys: String, CodingKey { case task = "p_task", day = "p_day" }
    }
    private struct RedeemArgs: Encodable {
        let reward: String
        enum CodingKeys: String, CodingKey { case reward = "p_reward" }
    }
    private struct LinkArgs: Encodable {
        let child: Int
        enum CodingKeys: String, CodingKey { case child = "p_child" }
    }

    // MARK: Read

    func load() async throws -> ChoreSnapshot {
        let me: Int = try await client.rpc("my_user_id").execute().value // creates my users row on first call
        async let users: [UserRecord] = client.from("users").select("id,name,belongs_to").order("name").execute().value
        async let tasks: [TaskRecord] = client.from("tasks")
            .select("uid,name,belongs_to,reward_value,due_date,frequency,household_id").execute().value
        async let done: [CompletionRecord] = client.from("task_completions").select().execute().value
        async let rewards: [RewardRecord] = client.from("rewards").select().execute().value
        async let redemptions: [RedemptionRecord] = client.from("redemptions").select().order("created_at").execute().value
        let (u, t, d, r, red) = try await (users, tasks, done, rewards, redemptions)

        let mine = u.first { $0.id == me }
        let household = (mine?.belongsTo ?? 0) == 0 ? me : mine!.belongsTo
        let manager = u.first { $0.id == household }
        let list = ChoreList(
            id: listID(household),
            name: household == me ? "Household chores" : "\(manager?.name ?? "Shared") household",
            ownerID: String(household),
            memberIDs: Set(u.filter { $0.id == household || $0.belongsTo == household }.map { String($0.id) }))

        return ChoreSnapshot(
            meID: String(me),
            people: u.map { Person(id: String($0.id), name: $0.name ?? "Member", isManager: $0.belongsTo == 0) },
            lists: [list],
            chores: t.map { row in
                Chore(id: row.uid, listID: listID(row.householdID ?? household), title: row.name ?? "Chore",
                      assigneeID: row.belongsTo.map(String.init), frequency: frequency(row.frequency),
                      points: row.rewardValue ?? 0, startDate: startDate(days: row.dueDate))
            },
            completions: d.compactMap { row in
                date(row.day).map { Completion(choreID: row.taskUID, date: $0, personID: String(row.personID), points: row.points) }
            },
            rewards: r.map { Reward(id: $0.id, listID: listID($0.householdID), title: $0.title, cost: $0.cost, screenMinutes: $0.screenMinutes) },
            redemptions: red.map { Redemption(personID: String($0.personID), title: $0.title, cost: $0.cost) }
        )
    }

    // MARK: Write

    /// Pulls an existing user into the manager's household (Tyler's link_child, guarded server-side).
    func share(with memberID: String) async throws {
        guard let child = Int(memberID) else { return }
        try await client.rpc("link_member", params: LinkArgs(child: child)).execute()
    }

    func save(_ chore: Chore) async throws {
        try await client.from("tasks").upsert(TaskWrite(
            uid: chore.id, name: chore.title, belongsTo: chore.assigneeID.flatMap { Int($0) }, rewardValue: chore.points,
            dueDate: days(chore.startDate), frequency: code(chore.frequency), householdID: household(of: chore.listID)),
            onConflict: "uid").execute()
    }

    func delete(_ chore: Chore) async throws {
        try await client.from("tasks").delete().eq("uid", value: chore.id.uuidString).execute()
    }

    func add(_ reward: Reward) async throws {
        try await client.from("rewards").insert(RewardWrite(
            id: reward.id, householdID: household(of: reward.listID), title: reward.title,
            cost: reward.cost, screenMinutes: reward.screenMinutes)).execute()
    }

    func complete(_ chore: Chore, on day: Date) async throws {
        try await client.rpc("complete_task_on", params: CompleteArgs(task: chore.id.uuidString, day: string(day))).execute()
    }

    func uncomplete(_ chore: Chore, on day: Date) async throws {
        try await client.rpc("uncomplete_task_on", params: CompleteArgs(task: chore.id.uuidString, day: string(day))).execute()
    }

    func redeem(_ reward: Reward) async throws {
        try await client.rpc("redeem_reward", params: RedeemArgs(reward: reward.id.uuidString)).execute()
    }

    /// Server-side messages ("You don't have enough points yet.") are written for users; show them as-is.
    func describe(_ error: Error) -> String {
        (error as? PostgrestError)?.message ?? error.localizedDescription
    }

    // MARK: Mapping

    /// The household is the app's single list; its UUID is derived from the manager's user id.
    private func listID(_ household: Int) -> UUID {
        UUID(uuidString: "00000000-0000-0000-0000-" + String(format: "%012d", household))!
    }
    private func household(of listID: UUID) -> Int {
        Int(listID.uuidString.suffix(12)) ?? 0
    }
    private func code(_ f: Frequency) -> String {
        switch f { case .none: "none"; case .daily: "daily"; case .weekly: "weekly" }
    }
    private func frequency(_ code: String) -> Frequency {
        switch code { case "daily": .daily; case "weekly": .weekly; default: .none }
    }
    private var epoch: Date { calendar.date(from: DateComponents(year: 1970, month: 1, day: 1))! }
    private func days(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: epoch, to: calendar.startOfDay(for: date)).day ?? 0
    }
    private func startDate(days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: epoch)! }
    private var formatter: DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }
    private func string(_ date: Date) -> String { formatter.string(from: date) }
    private func date(_ string: String) -> Date? { formatter.date(from: string) }
}
