# Design notes

## Directions considered

1. **Instrument.** Gauges and live graphs. Familiar and attractive, but it answers "how much" and leaves "why" to you. Activity Monitor and Stats already do this well.
2. **Terrain.** A storage map as home. Excellent for disk (DaisyDisk), blind to what is happening now.
3. **Ledger.** Each screen opens with one plain sentence, then the evidence, then what you can do. **Chosen.**

The map survives as the Storage screen. A lineage drawing (session, project, processes) is the centre of the Sessions screen.

## Rules

- One sentence first. If the sentence is enough, you can stop reading.
- State measurements, not blame: "the largest user of memory", never "the cause".
- Colour belongs to a kind of thing and never changes with rank. Status colours always come with a symbol and a word.
- Glass only where the system puts it, in the toolbar and sidebar. Content sits on plain surfaces.
- Nothing floats over a list you can act on. The cleanup bar first did, and presses meant for it reached the row behind.
- Motion only explains change: bars resize, folders open, items leave.
- No notifications. The menu bar ring gains a centre when something deserves a look.

## Why not an existing app

Session monitors know agents but not disks or simulators. Xcode cleaners know DerivedData but not worktrees, sessions or clones. Disk maps show size but not whether something is safe to remove. The useful part here is the join between them.
