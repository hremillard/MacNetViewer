# Agent working guide

MacNetViewer is a local macOS SwiftUI/AppKit application, not a web app. The
frontend and backend are organizational boundaries inside one executable target;
they are not separate services or independently deployable modules.

## Areas of ownership

- `Sources/MacNetViewer/Frontend/`: dashboard, menus, rows, and analyzer views.
  Some files also contain presentation-specific models or formatting logic.
- `Sources/MacNetViewer/Backend/`: monitor state, notifications, analyzer
  services, sign-in, networking, and snapshot preparation. Some state uses
  SwiftUI types and is directly consumed by views.
- `Sources/TrafficCore/`: the `TrafficCore` library for sampling, traffic models,
  and review rules. Treat its public types as a shared frontend/backend contract.
- `Sources/MacNetViewer/Shared/`: app entry point, menu controller, shared UI
  helpers, and login item integration. These files span both areas.
- `Tests/MacNetViewerTests/` and `Tests/TrafficCoreTests/`: tests for the app
  target and traffic core, respectively. Analyzer tests cover multiple layers.
- `Package.swift`, `Resources/`, `Scripts/`, and `build.sh`: shared build,
  packaging, and release configuration.

These directories do not enforce access control. Keep existing behavior and
privacy guarantees intact, and coordinate changes to shared types, mixed files,
and build configuration with other agents. Avoid moving code across Swift
targets or changing access levels unless the task specifically calls for it.

## Working in parallel

Use a separate Git branch and worktree for each agent; a worktree is a separate
checkout with its own working files. Start both branches from the same committed
base, assign each agent an area and specific files, and agree on any changes to
shared interfaces before implementing them. Uncommitted changes in one checkout
do not appear in the others. See the README for commands and integration steps.

Run `swift test` for changes that affect behavior. Use `./build.sh` when checking
the packaged app; it creates `MacNetViewer.app` in the current worktree. Run
commands from the worktree root with Xcode selected. Do not commit generated
build artifacts.
