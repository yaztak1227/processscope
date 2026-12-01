# ProcessScope

**日本語版:** [README.ja.md](README.ja.md)

ProcessScope is a desktop process monitor for macOS. See CPU, GPU, and memory usage, explore parent–child relationships, and follow selected processes over time in one focused window.

![ProcessScope application overview with fictional demo processes](docs/images/processscope-overview.jpg)

The screenshots use fictional demo data. No real processes, account names, or command lines were captured. The current app interface is Japanese.

## Desktop Workspace

ProcessScope keeps the process list, resource tabs, details, and whole-Mac usage meters together. Switch between Overview, CPU, GPU, and Memory to focus on the information you need. The window supports compact desktop layouts, with scrolling for additional columns and longer details.

## Features

- Monitor process CPU, GPU time, physical footprint, and resident memory
- Group an application and its observed descendants into one total row
- Explore process relationships in a navigable chain
- Follow CPU and GPU trends, memory usage, and process events in History
- Pin up to eight processes for quick access and comparison
- Search names, PIDs, parents, users, executable paths, and command lines
- Sort columns and keep custom column widths, order, and visibility between launches
- Pause, resume, refresh, and choose a 1-, 2-, or 5-second update interval
- Follow the macOS light or dark appearance
- Inspect processes without terminating them or changing their priority

## Supported Platforms

| OS | Support |
| --- | --- |
| macOS 13 or later | Supported |
| Windows / Linux | Not available |

GPU metrics depend on the operating system and GPU. A metric that cannot be read is shown as `—`.

## Find Apps And Processes

Use the Applications filter (`アプリ`) for an application-level view, or All Processes (`すべて`) to inspect individual processes. Search and resource tabs help you narrow the list.

In Applications, each row includes the app and its observed descendants. For example, a demo app using 16% CPU with a renderer using 30% appears as one 46% total. The other filters and Chain show each process's own CPU usage. Do not add a parent total to its child values again.

## Inspect Process Relationships

Click the arrow beside a process, double-click its row, or press Return to open Chain (`チェーン`). Navigate between parents and children, then open Details (`詳細`) for executable information and the observed parent chain. Use `⌘[` and `⌘]` to go back and forward.

![ProcessScope chain and details with fictional demo processes](docs/images/processscope-chain.jpg)

The chain summary separates the selected process's own usage from the total including descendants. Parent relationships describe what was observed at sampling time; they do not reconstruct a process's original launcher.

## Follow Usage Over Time

Open History (`履歴`) from the sidebar or a process's context menu. Pin processes to keep up to eight targets available while comparing their usage and reviewing events.

![ProcessScope history with fictional CPU, memory, and event data](docs/images/processscope-history.jpg)

Pausing keeps the last values visible. On resume, measurement baselines reset before new usage rates are calculated. History covers observations made while the app is running.

## Get Started

Starting with the next version after v0.1.0, [GitHub Releases](https://github.com/yaztak1227/processscope/releases) will provide apps built by GitHub Actions for macOS 13 or later. Download the `macos-arm64.zip` asset for Apple Silicon or `macos-x86_64.zip` for Intel, unzip it, and move `ProcessScope.app` to Applications. Each ZIP has a matching SHA-256 checksum file.

These builds use ad-hoc signing; they are not Developer ID signed or notarized. macOS may require approval before opening them. v0.1.0 provides source code only.

To build from source, install Swift 5.9 or later and the macOS SDK / Command Line Tools, then run:

```sh
git clone https://github.com/yaztak1227/processscope.git
cd processscope
./scripts/build-app.sh
open dist/ProcessScope.app
```

There are no external package dependencies. The build creates a locally ad-hoc-signed `dist/ProcessScope.app`. It does not install login items or background helpers.

After launching:

1. Choose Applications or All Processes.
2. Select a resource tab and use search to find a target. `⌘F` focuses search.
3. Select a row and open Details, Chain, or History.
4. Adjust the update interval from the View (`表示`) menu, or pause monitoring when needed.

## Reading The Metrics

- **Process CPU:** One logical core is 100%, so a multithreaded process can exceed 100%. Whole-Mac CPU uses all cores together as 100%.
- **GPU:** Process GPU time rates are best-effort measurements, separate from the whole-Mac GPU meter. They are not a direct measure of device occupancy.
- **Footprint / RSS:** Footprint describes physical memory impact; RSS describes resident memory. Shared pages can appear in multiple process totals, so their sum is not whole-Mac RAM usage.
- **Missing values:** `—` means unavailable. `※` marks a total with only some values available.

## Privacy

Process observations are kept in memory and are not automatically saved or sent over the network. The app does not request administrator privileges, terminate monitored processes, or change their priority.

Command lines may contain sensitive arguments supplied to other applications. Check their contents before sharing a screen or diagnostic output.
