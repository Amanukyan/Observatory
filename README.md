<div align="center">

<img src="docs/images/icon.png" width="128" alt="">

# Observatory

**See what your coding agents, simulators and builds are doing to your Mac.<br>Clean up after them without losing work.**

[![Tests](https://github.com/Amanukyan/Observatory/actions/workflows/tests.yml/badge.svg)](https://github.com/Amanukyan/Observatory/actions/workflows/tests.yml)
![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-1f6feb)
![Swift 6](https://img.shields.io/badge/Swift-6-f05138)
[![MIT licence](https://img.shields.io/badge/licence-MIT-2ea043)](LICENSE)

[Download](https://github.com/Amanukyan/Observatory/releases/latest) · [Tour](#tour) · [Safety](#your-work-comes-first) · [How it works](docs/how-it-works.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/overview-dark.png">
  <img src="docs/images/overview-light.png" width="900" alt="The Overview screen. It says memory is tight, lists what is worth a look, and shows who is using what.">
</picture>

</div>

Run a few AI coding sessions at once and your Mac fills up quietly: worktrees, build folders, simulators nobody shut down, servers that outlived the session that started them. Activity Monitor shows processes and disk tools show folders. Neither can say which session left what behind, or whether it's safe to remove.

Observatory joins the two. It's a native menu bar app that opens every screen with one plain sentence, then the evidence, then what you can do about it.

## Tour

### In the menu bar

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/popover-dark.png">
  <img align="right" src="docs/images/popover-light.png" width="340" alt="The menu bar popover, with processor, memory and disk, who holds the memory, and the agents at work.">
</picture>

A ring fills as memory does, and gains a centre when something deserves a look.

Click it to see what's stretched, who holds the memory, and which agents are working or waiting for you. Shutting down a busy simulator or stopping a forgotten server takes one click and one confirmation.

There are no notifications.

<br clear="right">

### Sessions

Every open Claude Code session, with the folder it works in, its branch, and everything it started. Solid lines are proven and dashed lines are likely. When a session ends but leaves a server running, it stays on the list until you deal with it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/sessions-dark.png">
  <img src="docs/images/sessions-light.png" alt="A session, drawn as a line from the agent to its worktree to the simulators and builds it started.">
</picture>

### Simulators

Which ones are running, what they cost, what is open on them and which session used them last. Shut down the idle ones together, and see which runtimes nothing needs any more.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/simulators-dark.png">
  <img src="docs/images/simulators-light.png" alt="Four running simulators with their memory, processor use and apps.">
</picture>

### Storage

A map of the places developer tools fill up, by kind, by project or by age. It understands APFS clones, so it can tell what a folder occupies from what deleting it would give back.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/storage-dark.png">
  <img src="docs/images/storage-light.png" alt="A treemap of simulators, projects, Xcode, AI tools, temporary files and packages.">
</picture>

### Cleanup

Everything is sorted by how safe it is to remove. You choose, then a review checks each item again and says exactly what will happen.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/review-dark.png">
  <img src="docs/images/review-light.png" alt="The review sheet. It lists each item, where it is, and what removing it means.">
</picture>

<sub>All screenshots use the built-in sample data. Try it yourself with <code>--demo</code>.</sub>

## Your work comes first

- **Nothing is removed without a review.** Each item is checked for open files, running processes, tracked files and unsaved work, then checked again just before removal.
- **Files go to the Trash,** and History can put them back. Simulators, runtimes and worktrees use Apple's and Git's own commands and can't be undone. The review says which is which.
- **"Ignored by Git" never means "safe".** Build output is recognised by its structure, and any film, image or document inside lowers its class.
- **Some things are always refused:** conversation history, credentials and repositories.

The rules are in [How Observatory decides](docs/how-it-works.md), and the [tests](Tests/ObservatoryCoreTests) hold it to them.

> [!NOTE]
> This is an early version. Start with something small, and keep a backup, as you would with any cleanup tool.

## Private and light

Everything stays on your Mac. The app makes no network connections and never asks for administrator access. Desktop, Documents and Downloads stay closed until you allow them.

On an M4 Max it uses under 0.1% of one processor core while closed and about 2 to 3% with its window open.

## Install

You need macOS 26 or later on Apple silicon.

1. Download the zip from the [latest release](https://github.com/Amanukyan/Observatory/releases/latest), open it, and move Observatory to your Applications folder.
2. Open it. The app isn't notarised by Apple yet, so macOS will block it the first time. Go to **System Settings › Privacy & Security** and choose **Open Anyway**.
3. Look for the ring in your menu bar. If the bar is full, macOS tucks icons behind «. Hold Command and drag the ring to the right to keep it in view.

Opening the app again while it runs brings up the window.

### Build it yourself

With Xcode 26 or later:

```bash
git clone https://github.com/Amanukyan/Observatory.git
cd Observatory
./build-app.sh
open dist/Observatory.app
```

To look around with sample data instead of your own:

```bash
open dist/Observatory.app --args --demo --open
```

## Limits

- Energy covers the processor. macOS doesn't share per-process graphics, display or radio energy without administrator rights.
- Processes owned by the system only report resident size.
- "Last changed" isn't "last used". Only simulators and runtimes report real use.
- Builds started from Xcode belong to Xcode's build service, so they can't be tied to an agent.
- Codex doesn't publish which conversations are open, so only Codex in a terminal is listed.

## Contributing

Issues and pull requests are welcome. Run `swift test` before you send one, and add a test for anything that touches cleanup. Support for another agent is a good first change: see [Adding an agent](docs/how-it-works.md#adding-an-agent). The [design notes](docs/design.md) explain why the app looks the way it does.

## Licence

[MIT](LICENSE). Observatory is an independent project, not affiliated with Apple, Anthropic or OpenAI.
