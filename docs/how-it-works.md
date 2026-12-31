# How Observatory decides

**One family per process.** Every process is counted once, as a simulator, build, AI app, server, browser, Xcode, other app or macOS. Memory is the footprint macOS holds a process accountable for, not resident size.

**Confirmed or inferred.** A process belongs to a session for certain when it is a descendant of the agent, or carries the session's ID in its environment. The ID survives when the parent exits, which is how forgotten servers are traced. A simulator is confirmed only when a session was seen running a command on it. If a session's transcript shows it aimed commands at the simulator earlier, that is shown as inferred. Only commands the session issued count, not output it read.

**Two sizes.** "Occupies" is what a folder takes up. "Comes back" excludes blocks shared with APFS clones or hard links elsewhere.

**Four cleanup classes.** Safe to regenerate, needs a look, potentially valuable, in use or protected. Build output is recognised by its internal structure, never by the name `build` or by being ignored in Git. Media or documents inside always lower the class.

## What protects your work

- Every item is checked in the review and again just before removal: open files, working folders, Git-tracked files, nested repositories, recent changes.
- Files go to the Trash and can be put back. Simulators, runtimes and worktrees use Apple's and Git's own commands and can't be undone. The review says which is which.
- Worktrees are removed without `--force`, so Git refuses too if there is unsaved work. Git says nothing about ignored folders, so those are searched for media and documents first, and finding any blocks the removal.
- A session's scratch folder is protected while that session is open. Unnamed scratch folders are protected if an open session works in them, or if they are newer than the oldest open session.
- Conversation history, credentials and repositories are refused whatever the plan says.
- Processes are asked to quit, never forced.
- Everything is recorded in `~/Library/Application Support/Observatory/journal.jsonl`.

## Adding an agent

Implement `AgentProvider` in [`Agents.swift`](../Sources/ObservatoryCore/Agents.swift): a name, the environment variable it leaves in child processes (if any), and how to list its live sessions. Attribution, lineage and cleanup work from there.

Only the marker variables are read from another process's environment.

## Where things are

| Path | What it holds |
| --- | --- |
| `Sources/ObservatoryCore` | Measuring, attribution, cleanup planning and the safety checks. No interface code. |
| `Sources/Observatory` | The SwiftUI app. |
| `Sources/observe` | `swift run observe now` prints what the engine sees, read-only. |
| `Tests` | Mostly safety tests. They only touch throwaway folders. |
