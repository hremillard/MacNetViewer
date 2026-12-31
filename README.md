# MacNetViewer

See which apps are using your network, compare their download and upload speeds, and inspect individual connections.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dashboard-dark.png">
  <img src="docs/screenshots/dashboard-light.png" alt="MacNetViewer dashboard showing a minute of network activity and seven apps ranked by combined download and upload speed">
</picture>

*The screenshots use simulated traffic and example IP addresses.*

Open **MacNetViewer.app** to start monitoring. From a source checkout, [build the app](#build-and-test) first. This native SwiftUI and AppKit utility runs locally on macOS 14 or later and uses an ad-hoc signature for local use. It has no external dependencies or privileged helper.

## Start in the menu bar at login

Open the gear in the main window and turn on **Start MacNetViewer at login**. This option is off by default. If macOS requests approval, choose **Open Login Items…** and allow MacNetViewer. The app uses [Apple’s login item service](https://developer.apple.com/documentation/servicemanagement/smappservice/mainapp) for your account.

At your next login, monitoring starts in the menu bar with the main window closed. Right-click the menu bar icon or click it and choose **Open Monitor** to see the dashboard. Opening the app manually also shows the dashboard. Turn the setting off to stop future login launches without interrupting the current session.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/menu-bar-dark.png">
    <img src="docs/screenshots/menu-bar-light.png" width="340" alt="Menu bar panel showing live speeds, a traffic graph, and the five busiest apps">
  </picture>
</p>

## Using the monitor

- **All interfaces** includes Ethernet adapters, Wi-Fi, tunnels, loopback and sockets with no assigned interface. Open the interface picker in the dashboard or menu bar panel to see which interfaces are busy. Each active row shows a live line for its combined download and upload over the last 15 samples, scaled to its own peak. Rows stay blank when idle. Hover over a row for separate download and upload rates, or select it to isolate its traffic.
- **Applications** ranks apps and services by download plus upload. Helpers inside the same app bundle are grouped. Expand a row to see each process, PID, protocol, interface, local and remote endpoints, socket state and live rates. Identical entries are grouped with a count.
- **Ports** shows the most active remote port or the local port for a listener or unconnected socket. Matching watched ports take priority. The **Direction** column shows the direction of data transferred in the latest interval. A connection can carry traffic both ways.
- **Search** with ⌘F by app, process, PID, address, interface, protocol or port. Search and the Active and Flagged filters affect the list. The graph and totals always cover the selected interface.
- **Pause** with ⇧⌘P to inspect a moving list. Resuming or changing the interval starts a fresh history with a baseline reading. Hover over the graph to inspect earlier rates.
- **Menu bar** shows live download (↓) above upload (↑) beside the icon, even with the window closed. Both use your selected interface, units and refresh interval. Click for the top five apps or right-click to open the main window. The Monitor menu also opens the panel with ⇧⌘M. Turn off **Show speeds in menu bar** in Settings for an icon alone. Use ⌘Q to exit.
- **Settings** lets you choose a 1, 2 or 5 second interval, bits or bytes per second, and review rules. Units use decimal multiples. A capital B means bytes and a lowercase b means bits.

## Suspicious traffic notifications

**Notify me about suspicious traffic** is on by default under **Settings → Traffic flags**. Select **Test** to request permission and send a sample alert now, or wait for the first flag. Choose **Allow** when macOS asks. If you previously declined, enable MacNetViewer in **System Settings → Notifications**.

Alerts follow the same rules as red rows, across all interfaces, even when the dashboard is filtered or closed. Pausing monitoring stops new detections. A notification names the app and includes the reason, protocol and interface when available. Click it to open **Flagged** across all interfaces. The alert summary stays visible there even if the socket has closed.

New matches from the same sample are grouped. Repeated matches for the same app and rule stay quiet until that match has been absent for five minutes. Turning off notifications leaves red highlighting active. Notifications are local and exclude IP addresses, process IDs and executable paths. macOS may keep them in Notification Center.

## Analyze a snapshot with CVEs and ChatGPT

1. Select an interface and filter or search for the apps you want to review. Click **Analyze** beside the dashboard filters. This freezes a copy of the displayed apps while monitoring continues. Search and Active select whole apps. **Flagged sockets only** narrows the review to the individual connections that triggered a rule. Opening from **Flagged** applies this automatically.
2. Click **Update CVEs** to fetch [NIST's recent NVD feed](https://nvd.nist.gov/vuln/data-feeds) and [CISA's Known Exploited Vulnerabilities catalog](https://www.cisa.gov/known-exploited-vulnerabilities-catalog). The downloads contain no traffic queries. The app checks the snapshot locally and shows each feed's publication date or an unavailable indicator. Refresh again after two hours before sending a review.
3. For an optional AI review, choose **Continue with ChatGPT** and approve plan usage in your browser. This uses [Sign in with ChatGPT for local apps](https://developers.openai.com/siwc/token-sharing-open-source) and requires an eligible plan. No API key is needed. Choose an available model, inspect **Data to send**, then click **Send to ChatGPT**. Each send uses your [ChatGPT plan allowance or credits](https://chatgpt.com/settings/usage).

**What a match means.** The app compares normalized local app names with product or vendor plus product names. For NVD records with structured application identifiers, it checks simple numeric version ranges when a local app bundle provides a version. CISA matches are name hints for vulnerabilities known to have been exploited somewhere. Click a CVE ID to check affected versions, platforms and vendor guidance. A match doesn't establish that the installed software is vulnerable or that traffic exploited the issue. Ports can't identify a remote product. The feeds cover only a subset of CVEs, and recent entries often lack product metadata. An empty result doesn't establish safety. Reviews never change local flags, block connections or quit processes.

**Review limits and privacy.** The review includes up to 30 apps with flagged apps first, up to five socket rows per app with flagged rows first, and up to three newest matches per feed per app. The preview uses numbered app labels, socket counts, ports, protocol, peer category, rates, listening status and flag reasons. Matching advisories can reveal product names and the local version. Socket addresses, interface names, PIDs, paths and packet contents are excluded. Only **Send to ChatGPT** shares the review with OpenAI. It uses the Responses API with `store: false`. Close the sheet to discard the review.

Sign-in opens a short-lived callback listener on 127.0.0.1. Access and refresh tokens stay in memory until sign-out or app exit. **Sign out** also attempts to revoke the session. Use **Manage usage** to review or remove access in ChatGPT. On a later launch, choose the saved registration (identified by the end of its client ID) or add another account or workspace.

## Reviewing a red row

In this example, Terminal matches a custom watch rule for port **8080**, while `curl` matches the built-in rule for port **21**. Expanding Terminal shows that only one of its two connections triggered the alert.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/flagged-dark.png">
  <img src="docs/screenshots/flagged-light.png" alt="Flagged view showing an alert for Terminal on port 8080 and a separate flag for curl on port 21, with both rows expanded">
</picture>

Expand the row to see why it was flagged. Built-in rules look for remote ports 21, 23, 4444, 6667 and 31337 outside loopback, and either endpoint using 139, 445, 3389 or 5900 with a public peer. The default upload rule flags individual sockets uploading at least 10 MB/s to a public address during a sample. Add local or remote ports to your custom watch list in Settings. Custom rules also cover loopback and listening sockets.

Flags are temporary prompts to investigate. Legitimate transfers may match and malicious traffic may go unflagged. The [IANA port registry](https://www.iana.org/assignments/service-names-port-numbers/) explains the limits of identifying traffic by port number. The monitor never blocks a connection automatically.

Expand an app and use **Quit Entire App…**, or right-click its row, to end the whole app, including helpers without open connections. The confirmation names what will end. **Quit App** asks the app to quit normally, then ends any helpers left behind. If the app is still open after 10 seconds, for example because it is asking you to save, its helpers are left alone. **Force Quit App** ends every process immediately. An app means everything running from inside its .app bundle. For a command-line tool, it means only the listed processes. Programs an app started from elsewhere, such as commands running in Terminal or shared macOS web services used by Safari, are not included, and macOS may restart background services.

Use **Quit…** beside a socket to review the process name, PID and executable path. **Quit** requests a normal app exit or sends SIGTERM to a helper. **Force Quit** sends SIGKILL to the entire owning process. Unsaved work may be lost and other connections in that process will close. See [Apple’s process guide](https://support.apple.com/guide/activity-monitor/quit-a-process-actmntr1002/mac). The monitor rechecks ownership, start time and executable path and refuses unverifiable processes, other users' processes and selected critical services.

## What the readings cover

The app reads numeric TCP and UDP socket statistics from the macOS [nettop utility](https://man.freebsd.org/cgi/man.cgi?manpath=macOS+26.7&query=nettop&sektion=1). It calculates rates from counter changes divided by elapsed time. It cannot attribute a shared socket to an individual thread, inspect packet contents or see traffic elsewhere on the LAN. Some system traffic may be attributed to a helper. Very short connections can disappear between samples. An asterisk indicates that macOS has no specific address or port for that endpoint. Loopback and tunnel traffic can appear at multiple endpoints, so the combined value can differ from a physical interface counter.

Traffic history is kept in memory for up to 15 minutes. An open analyzer snapshot lasts until you close it. The app saves preferences and, if you sign in, a random host identifier, issued client IDs and hashed account identifiers. Normal monitoring runs locally and sends no telemetry. The optional analyzer makes network requests only when you use its controls.

## Build and test

Run these commands from the project folder with Xcode selected. You can also open Package.swift in Xcode.

```sh
./build.sh
swift test
open MacNetViewer.app
```

The build script creates a release bundle for the build machine and verifies its local signature. Run the app outside App Sandbox so the system network statistics service is available.

## Working with multiple agents

The project is a native app: frontend and backend code run in the same process.
The source folders identify areas of responsibility without changing the Swift
modules or introducing a server:

| Area | Location | Purpose |
| --- | --- | --- |
| Frontend | `Sources/MacNetViewer/Frontend/` | SwiftUI views, menus, and presentation |
| Backend | `Sources/MacNetViewer/Backend/` | Monitor state, notifications, analyzer services, and networking |
| Shared core | `Sources/TrafficCore/` | Traffic sampling, models, and review rules |
| Shared app code | `Sources/MacNetViewer/Shared/` | App startup, menu controller, shared helpers, and login integration |

The boundary is organizational: some files contain both UI and logic. Tests live
in `Tests/MacNetViewerTests/` and `Tests/TrafficCoreTests/`. See [AGENTS.md](AGENTS.md)
for ownership and coordination guidance.

For simultaneous work, give each agent a separate branch and Git worktree. From
the main project checkout, first commit the common starting point, including this
organization. Then create the worktrees:

```sh
git worktree add -b codex/frontend ../MacNetViewer-frontend HEAD
git worktree add -b codex/backend ../MacNetViewer-backend HEAD
```

Point the frontend agent at `../MacNetViewer-frontend` and the backend agent at
`../MacNetViewer-backend`. Assign concrete files and agree on changes to shared
types, tests, and build files before either agent edits them. Each agent can run
`swift test` and commit on its own branch; changes are isolated until integrated.
In the main checkout, review and merge the branches one at a time, resolve any
conflicts, and run `swift test` again. After integration, remove worktrees you no
longer need with `git worktree remove ../MacNetViewer-frontend` and
`git worktree remove ../MacNetViewer-backend`; Git will protect uncommitted work.
Use different branch and folder names for additional agents or tasks.

## Versioning

Run `./Scripts/version.sh` to see the app version and build number. Both live in `Resources/Info.plist`, which the build script copies into the signed app. Rebuilding keeps both numbers unchanged.

To release a fix, start with your changes committed and run the following commands. Use `minor` for a backward-compatible feature or `major` for a breaking change in place of `patch`. Each bump increments the build number once.

```sh
./Scripts/version.sh patch
swift test
./build.sh
git commit -m "Release $(./Scripts/version.sh)" -- Resources/Info.plist
./Scripts/version.sh tag
```

The last command creates an annotated local Git tag such as `v1.0.1` on the current commit. It requires a clean working tree and leaves existing tags intact. Use `git describe --tags --always --dirty` to identify the current checkout.
