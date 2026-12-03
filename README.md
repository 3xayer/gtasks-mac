<p align="center">
  <img src="docs/icon.png" width="128" alt="GTasks Mac icon">
</p>

<h1 align="center">GTasks Mac</h1>

<p align="center">
  A native macOS app for Google Tasks, with widgets, notifications, a menu bar extra and two-way sync with Apple Reminders.
</p>

<p align="center">
  <a href="https://3xayer.github.io/gtasks-mac/">Website</a> ·
  <a href="https://3xayer.github.io/gtasks-mac/privacy.html">Privacy Policy</a>
</p>

> **Unofficial project.** GTasks Mac is not affiliated with, endorsed by, or sponsored by Google LLC. "Google Tasks" is a trademark of Google LLC.

Google doesn't ship a Google Tasks app for the Mac. GTasks Mac fills that gap. It is written in Swift and SwiftUI and has no third-party dependencies. There is no server: your data moves only between your Mac, Google and (optionally) Apple Reminders.

```
Google Tasks API  ⇄  GTasks Mac (local SQLite, shared App Group)  ⇄  Apple Reminders (EventKit → iCloud)
                          │            │
                       Widgets    Notifications
```

## Features

- **Lists & tasks:** create, edit, complete and delete tasks, with one level of subtasks (like Google). Reorder by drag & drop, move tasks between lists, clear completed tasks.
- **Views:** per list ("My order" or "Date"), a **Planned** view (Overdue / Today / Tomorrow / …) and a collapsible *Completed* section.
- **Google sync:** works offline first. Local changes are uploaded right away. Google is polled every 1–15 minutes (configurable), on wake, and with a full resync every hour. Conflicts are resolved with a field-level three-way merge.
- **Apple Reminders sync (optional):** each Google list is mirrored to a Reminders list of the same name. Title, notes, due date, due time and completion sync in both directions, as do creating, deleting and moving tasks and renaming lists. Dated reminders also show up in Calendar.app and, via iCloud, on iPhone and iPad.
- **Notifications:** sent at the due time. Tasks without a time notify at 09:00 by default (configurable). Actions are *Complete*, *Snooze 1 h* and *Tomorrow*, and clicking a notification opens the task.
- **Widgets:** small, medium and large. Show a single list or "Today & overdue" across all lists, and check tasks off right in the widget.
- **Menu bar:** quick add, today's and overdue tasks, and sync status. The app keeps running when you close its window: it stays in the Dock while a window is open or minimized and moves to the menu bar once you close it. The menu bar icon can be hidden, and launch at login starts GTasks without a window.
- **Extras:** a Dock badge with the number of due tasks, launch at login, and `gtasks://task/<id>` deep links, which also work from inside Reminders.

**Requirements:** macOS 15 or later, Xcode 16 or later, and an Apple ID (a free Personal Team is enough).

## Setup

Because this app uses your own Google Cloud OAuth client, everyone who builds it creates their own (it's free and takes about 5 minutes).

### 1. Clone and configure signing

```bash
git clone https://github.com/3xayer/gtasks-mac.git
```

```bash
cd gtasks-mac && cp Config/Local.xcconfig.example Config/Local.xcconfig
```

In `Config/Local.xcconfig`, set:

- `DEVELOPMENT_TEAM`: your 10-character Team ID. Add your Apple ID under Xcode → Settings → Accounts, and Xcode shows the team there.
- `BUNDLE_ID_PREFIX`: a unique reverse-DNS prefix, e.g. `com.yourname.gtasks`. Bundle IDs must be unique across Apple developer accounts.

This file is git-ignored.

### 2. Create a Google OAuth client

1. Open the [Google Cloud Console](https://console.cloud.google.com/) and create a project.
2. Go to **APIs & Services → Library** and enable the **Google Tasks API**.
3. In **Google Auth Platform → Branding**, fill in:
   - App name, user support email and developer contact email.
   - **A homepage and a privacy policy URL.** Google won't let you publish without them, and their domain must be listed under *Authorized domains*. A GitHub Pages site works; see [`docs/`](docs).
   - Don't upload a logo. A logo forces a full verification review.
4. In **Audience**, set the user type to *External*, then click **Publish app** (status *In production*).
   - Apps left in *Testing* mode have their refresh tokens expire after 7 days.
   - An unverified app in production works fine for personal use. The consent screen shows *"Google hasn't verified this app"*: click **Advanced → Go to … (unsafe)**.
5. Under **Clients → Create client**:
   - Application type: **iOS** (Google's iOS client type also works for macOS, and needs no client secret).
   - Bundle ID: `<BUNDLE_ID_PREFIX>.GTasks`
6. Copy the client ID (`…apps.googleusercontent.com`). You paste it into the app on first launch.

### 3. Build & run

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
```

```bash
xcodegen generate && open GTasks.xcodeproj
```

Select the **GTasks** scheme and press ⌘R. On first launch:

1. Paste your client ID and click **Sign in with Google**.
2. Allow notifications.
3. To sync with Reminders, turn it on under **Settings → Reminders**.

To install a Release build into `/Applications` (recommended for daily use and for *Launch at login*):

```bash
./scripts/install.sh
```

In **Settings → General** you can turn on launch at login, which starts GTasks without a window. You can also keep the Dock icon after closing the window, or hide the menu bar icon (GTasks then always stays in the Dock). GTasks keeps syncing, sending notifications and updating widgets in the background either way.

Run the tests from the command line:

```bash
xcodebuild test -project GTasks.xcodeproj -scheme GTasks -allowProvisioningUpdates
```

## Known limitations

These come from the [Google Tasks API](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks), as of November 2026:

- **No due times.** The API stores only the date (*"the time portion of the timestamp is discarded"*). A time set in Google's own apps can't be read. A time set in GTasks Mac or Reminders is kept locally and in Reminders, but Google only sees the date.
- **No recurrence and no starred flag** in the API.
- **No push notifications or webhooks.** Changes made elsewhere arrive by polling.
- **Subtasks:** EventKit has no subtask API, so subtasks appear as regular reminders in Apple Reminders.
- Sync with Reminders only happens **while the app is running on your Mac**. Only Apple devices can access Reminders, so a server can't do this.
- **Single Google account** for now.

## How sync works

| Component | File | What it does |
|---|---|---|
| Local store | `Shared/TaskStore.swift` | SQLite database in the App Group container, shared with the widget. Each task has flags for pending Google work (`gDirty`, `gNeedsMove`) and pending Reminders work (`ekDirty`). It also stores `gBase`, the last known Google state used for the three-way merge, and `ekSnapshot`, the last known Reminders state used to detect changes made in Apple's apps. Deletions are kept as tombstones until both sides have processed them. |
| Google | `App/Sync/GoogleSync.swift` | Pulls with `updatedMin` and `showDeleted`/`showHidden`, merges per field, then pushes in the order insert → move → patch. |
| Reminders | `App/Sync/RemindersSync.swift` | Each synced reminder carries the URL `gtasks://task/<id>?g=<googleId>`, so it can be matched again even if its EventKit identifier changes. |
| Scheduling | `App/Sync/SyncCoordinator.swift` | Runs sync on a timer, after local edits (debounced by 1.5 s), on `EKEventStoreChanged`, after widget actions (via a Darwin notification), and on wake. |

Safety nets:

- Reminders lists that GTasks didn't create are never touched.
- A Reminders list with the same name as a Google list is adopted only if it demonstrably came from GTasks.
- If *all* mapped reminders of a list (5 or more) disappear at once, GTasks recreates them instead of deleting the tasks in Google.

## Project layout

```
project.yml              XcodeGen spec (app, widget extension, unit tests)
Config/                  xcconfig files (your Team ID goes in Local.xcconfig, git-ignored)
Shared/                  Models, SQLite wrapper, TaskStore (used by app, widget and tests)
App/Google/              OAuth 2.0 + PKCE, Keychain, Tasks REST client
App/Sync/                Google sync, Reminders sync, sync coordinator
App/Support/             Notifications
App/UI/                  SwiftUI views, menu bar extra, settings
Widget/                  WidgetKit extension + App Intents (check off, list picker)
Tests/                   Unit tests (merge logic, dates, store)
docs/                    Website + privacy policy (GitHub Pages)
scripts/make_icon.swift  Renders the app icon
```

## Privacy

GTasks Mac requests the `https://www.googleapis.com/auth/tasks`, `openid` and `email` scopes. Tasks are stored locally on your Mac. The refresh token is stored in the macOS Keychain. Nothing is sent anywhere except Google (and Apple, if you enable Reminders sync). See the [privacy policy](https://3xayer.github.io/gtasks-mac/privacy.html).

## License

[MIT](LICENSE)
