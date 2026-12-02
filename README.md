# ChoreBetter

A shared chore app for households (CPSC 310). A manager creates chores and rewards, assigns chores to family members, and members check them off to earn points and streak bonuses, then spend the points on rewards.

The iOS app is written in SwiftUI and stores everything in a Supabase project. The original Android prototype is still in `app/`.

**Contents:** [Run the app](#run-the-app) · [How it works](#how-it-works) · [How it connects to Supabase](#how-it-connects-to-supabase) · [Where things live](#where-things-live) · [Testing](#testing) · [What isn't done](#what-isnt-done) · [Team and links](#team-and-links)

---

## Run the app

You need a Mac with Xcode 16 or newer.

1. Open `ios/ChoreBetter.xcodeproj`.
2. Pick the **ChoreBetter** scheme and an iPhone or iPad simulator (iOS 17+).
3. Press **Run**.

The Supabase address and public key are already in `ios/ChoreBetter/Info.plist`, so there is nothing to configure. (That key is meant to be public. Never put a Supabase *secret* or *service-role* key in the app.)

On a real device, choose your team under **Signing & Capabilities** and give the app a unique bundle identifier.

### First time in the app

1. Tap **Create one**, enter an email and password, and confirm the email Supabase sends you. Then sign in.
2. You land in your own **Household chores** list as its manager. Tap **+** to add a chore: a name, points, who does it, and how often (daily, weekly, or not scheduled).
3. To add family members, they each create an account too. Open the profile button, choose **Share current list**, and pick them. They now see your list.
4. Members tap the circle next to their own chores on today's date to complete them. Points update right away.
5. The store button opens rewards. The manager adds them; members redeem what they can afford.

Pull down on the chore list to refresh if someone else changed something.

---

## How it works

| Idea | What it means in the app |
| --- | --- |
| **Household** | One manager plus the people they've shared with. It is the app's single chore list. |
| **Manager** | Can add, edit, and delete chores, add rewards, and share the list. |
| **Member** | Can see the household, complete **their own** chores **on today's date**, and redeem rewards. |
| **Chore** | Name, points, assignee, and a repeat: daily, weekly, or not scheduled. A chore with no repeat is never put on anyone's day. |
| **Streak** | Completing at least one chore on consecutive days extends the streak. Each day that continues a streak earns a **5-point bonus once**. Missing a day resets it. |
| **Rewards** | Cost points. You can't redeem without enough points. Screen-time rewards can be listed but **cannot be redeemed yet** (see [What isn't done](#what-isnt-done)). |
| **Undo** | Tapping a completed chore again unchecks it and reverses the points, unless those points were already spent. |

The streak policy (5 bonus points) comes from the Android prototype. The requirements don't give an amount, so it is our decision.

---

## How it connects to Supabase

The backend was built by Tyler (`users` and `tasks` tables plus some functions). We added to it instead of replacing it. Everything we added is in [`supabase/chorebetter_schema.sql`](supabase/chorebetter_schema.sql), which has already been run on the project.

**How the app's ideas map onto the database**

| In the app | In Supabase |
| --- | --- |
| A person | A row in `users`. `auth_id` (new) links it to the Supabase sign-in. It is created automatically the first time someone signs in. |
| Household | A manager (`users.belongs_to = 0`) plus the users linked to them. **Share** uses Tyler's `link_child`. |
| Chore | A row in `tasks`. `name` is the title, `reward_value` the points, `belongs_to` the assignee, `due_date` the start day (days since 1970-01-01). New columns: `frequency`, `uid`, `household_id`. |
| Point balance | `users.reward_points`, kept up to date by the server. |
| Completions (for streaks) | `task_completions` (new): one row per chore per day. |
| Rewards, redemptions | `rewards` and `redemptions` (new). |

**Who is allowed to do what is enforced by the database, not the app.** Row-level security means you only see your own household. Completing, un-completing, and redeeming go through server functions (`complete_task_on`, `uncomplete_task_on`, `redeem_reward`) that check ownership, that the day is today, and that a balance can't go negative. The app can't read anyone's `users.password` (Tyler's table stores it in plain text, so we blocked access to that column).

**How the Swift code does it**

- `Services/ChoreBackend.swift` talks to Supabase through the `supabase-swift` SDK.
- `Demo/DemoStore.swift` is what the screens read from. When you do something, it updates the screen immediately, then sends the change to Supabase in order. If Supabase rejects it, the app shows the server's message and reloads the real data.

**Limits worth knowing**

- One list per household, so "Create list" is turned off once you're signed in.
- Tyler's original name-based functions (`complete_task`, etc.) still exist but the app doesn't use them: they can't record per-day completions.
- If you change the schema, edit `chorebetter_schema.sql` too so the file stays in step with the project.

---

## Where things live

| Path | What's there |
| --- | --- |
| `ios/ChoreBetter/App/` | App entry point and the sign-in gate |
| `ios/ChoreBetter/Views/` | The screens: chore list, week picker, forms, rewards, sign-in |
| `ios/ChoreBetter/Models/ChoreModels.swift` | The plain data types the screens use |
| `ios/ChoreBetter/Demo/DemoStore.swift` | Screen state and actions (see above) |
| `ios/ChoreBetter/Services/` | Supabase sign-in and `ChoreBackend` |
| `supabase/` | SQL we added to Tyler's backend, plus test-account setup |
| `ios/Tests/` | Quick checks of the app's rules, no network |
| `ios/ChoreBetterUITests/` | Simulator tap-through tests |
| `ios/E2E/` | Requirement tests against the real Supabase project |
| `app/`, `docs/android-prototype.md` | The Android prototype |

---

## Testing

There are three kinds of tests. The third is the one that shows the requirements are met.

### 1. Requirement tests against the real backend (`ios/E2E`)

These sign in as three test accounts (a manager, a member, and an outsider), use the app's own code, and check each requirement from our FR/NFR spreadsheet. After every action they re-read from Supabase with a fresh store, so a pass means the data was really saved and the server's rules really held.

```sh
ios/E2E/run.sh
```

It prints one line per test and ends with a summary. It exits with an error if anything fails. The first test wipes the test accounts' data, so you can run it as often as you like (just not many times in one minute, because Supabase limits password sign-ins).

**One-time setup** (once per Supabase project):

1. Open `supabase/e2e_setup.sql`, replace `E2E_PASSWORD_HERE` with a password you choose, and run the file in the Supabase **SQL Editor**. This creates the three test accounts (sign-up needs email confirmation, so they're created directly) and a reset function that only those accounts can call.
2. Save the same password in a file named `ios/E2E/.e2e_password`. It is gitignored. You can also set `E2E_PASSWORD` instead.

To remove the test accounts later, run `delete from auth.users where email like 'e2e-%@chorebetter.test';` in the SQL Editor.

**Which test covers which requirement**

| Requirement | Test | What it checks |
| --- | --- | --- |
| FR-01 Create an empty list | `test01_FR01` | A new user has a list, and it is empty |
| FR-02 Add a chore | `test03_FR02` | A new chore (points, repeat, start day, assignee) is still there after reloading; blank names and 0 points are rejected |
| FR-03 View shared lists | `test04_FR03` | A member sees the shared list and their scheduled chores |
| FR-06 Managers share lists | `test02_FR06` | After sharing, the member sees the manager's list and can't manage it |
| NFR-01 Can't view unshared lists | `test05_NFR01` | An outsider sees nothing, can't read the data directly, and can't complete or edit another household's chores |
| FR-04 / FR-07 Check off, earn points | `test07_FR04_FR07` | Completing saves, awards exactly the chore's points, never pays twice, and the manager can see it |
| NFR-02 Reward arrives quickly | `test08_NFR02` | Completing to saved reward takes under 2 seconds. The spreadsheet gives no number, so 2 seconds is our assumption. |
| FR-05 Streak bonus | `test09_FR05` | A first day has no bonus; two days in a row pays the chore points plus 5, and the streak is 2 |
| NFR-03 No repeat means not assigned | `test06_NFR03` | A chore with no repeat never shows on the day and can't be completed |
| FR-08 Managers add rewards | `test10_FR08` | Managers add rewards members can see; a member can't add one |
| NFR-05 Need enough points | `test11_NFR05` | Redeeming without enough points is refused; balance and history don't change |
| FR-09 Redeem a reward | `test12_FR09` | Redeeming deducts exactly the cost and shows in the history |
| FR-10, NFR-04 Screen time | `test13_FR10` | **Not implemented.** It only checks that a screen-time reward can't be redeemed and never takes points. |

### 2. Quick rules checks (no network)

```sh
xcrun swiftc -parse-as-library \
  ios/ChoreBetter/Models/ChoreModels.swift \
  ios/ChoreBetter/Demo/DemoStore.swift \
  ios/Tests/DemoStoreChecks.swift -o /tmp/ChoreBetterDemoChecks
/tmp/ChoreBetterDemoChecks
```

These test the app's rules in memory: repeats across daylight saving, who can see what, manager limits, validation, completion ownership, edited chores keeping their points, streak bonuses, redeeming, and not letting an undo make a balance negative.

### 3. Simulator tap-through tests

Run with **Product → Test** in Xcode, or from the terminal (swap in a simulator ID from `xcrun simctl list devices available`):

```sh
xcodebuild -project ios/ChoreBetter.xcodeproj \
  -scheme ChoreBetter -destination 'platform=iOS Simulator,id=SIMULATOR_UDID' \
  -derivedDataPath /tmp/ChoreBetterDerivedData \
  CODE_SIGNING_ALLOWED=NO test
```

> These were written before the sign-in screen existed and use the in-memory demo data. They have **not** been re-run since sign-in was added, so they may need updating.

### Just building

```sh
xcodebuild -project ios/ChoreBetter.xcodeproj \
  -scheme ChoreBetter -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/ChoreBetterDerivedData \
  CODE_SIGNING_ALLOWED=NO build
```

---

## What isn't done

- **FR-10 (screen-time API) and NFR-04 (screen time works without constant attention)** are not implemented. NFR-04 needs several days of running against a real screen-time service, which we don't have.
- **One list per household.** There are no separate private lists once you're signed in.
- **No push notifications** and no automatic fair assignment. Chores are assigned by hand.
- **Offline use** isn't supported. Changes need a connection; if one fails, the app shows the error and reloads.

---

## Team and links

| Who | Owns |
| --- | --- |
| Xander | SwiftUI screens, navigation, forms, accessibility |
| Tyler | The Supabase project: tables, access rules, server-side points and rewards |
| Noelle | Connecting the app to Supabase: sign-in and data loading and saving |

Course documents:

- [Functional and nonfunctional requirements](https://docs.google.com/spreadsheets/d/1Fs8F006KUaVov8ocrdjJ6chHNmMvbqHntxyWDm5Xfg4/edit)
- [User stories and acceptance criteria](https://docs.google.com/document/d/1L-lyEWVdgO51by96-FDIdeX30NVMq_yC11q90cnXPRI/edit)
- [Sprint scope](https://docs.google.com/document/d/190LrTV83XGF5ja_ecv0ws-_LX37W6Wjct4KzVfsb8Jo/edit)
- [Android prototype notes](docs/android-prototype.md)
