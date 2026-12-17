# Snap Gun Quick

A single-player mod for GTA VI (game build 1.0.2.1) that turns the snap gun lock minigame into
a few presses of one button, while keeping everything official: the game's own prompt,
animation, rings and sounds.

## What it does

- Use the snap gun on a locked door as usual (**USE SNAP GUN**).
- The left ring finds the spot by itself and stays on it.
- Press **triangle** 3 to 6 times (the number is drawn fresh for every attempt). Each press
  fills both rings a step, with the game's own sounds, and the game then opens the lock itself.
- Both rings show the triangle picture instead of the stick and trigger pictures.

Vault doors are left alone.

## How it works

Two parts work together:

| Part | Kind | Job |
|---|---|---|
| `snapgun_quick.luau` | VISE Luau script | Notices the start, reads where the spot is, steers the game's own snap gun stick control onto it, and writes one line to `vise.log` per triangle press. Read-only on game memory. |
| `snapgun_press/` | native plugin (Rust, built as an `.asi`) | Follows `vise.log` for those lines and writes each press into the minigame the same way the game's own press routine does, moves the ring fill up so 3 to 6 presses are enough, and changes three small places in the game's code in memory so both rings show triangle. |

The game's files on disk are never touched. Both parts first check that the running game is
exactly build 1.0.2.1 (size and build stamp of the program), and the plugin changes code only
where the bytes are exactly the expected ones. On any other build they do nothing.

## Requirements

- Game build **1.0.2.1**, single-player.
- [VISE](https://github.com/letilav0/VISE) script extender (made with version 0.6.2).
- To build the plugin: a Rust toolchain for 64-bit Windows.

## Install

1. Copy `snapgun_quick.luau` into VISE's `scripts` folder.
2. Build the plugin:
   ```
   cd snapgun_press
   cargo build --release
   ```
3. Copy `snapgun_press\target\release\snapgun_press.dll` into VISE's `plugins` folder and rename
   it to `snapgun_press.asi`. (The plugin expects `vise.log` one folder above `plugins`, which is
   where VISE writes it.)
4. Start the game. The script loads once you are past the menu. A restart is needed after any
   change to either part.

Logs: `vise.log` (tag `[snapgun]`) and `plugins\snapgun_press.log`. A good start looks like
`triangle pictures for the rings: 3 of 3 changes in place` in the plugin's log.

## Known limits

- The script cannot see the snap gun prompt itself. It takes "a use button pressed while a locked
  door is right in front of you" as the start.
- The script and the plugin talk through one log line. If you edit the line containing
  `seen (handed to the press helper)` in the script, change the plugin to match.
- Made and checked with a PlayStation-style pad. The F key and the Y button of an XInput pad are
  read as well.
- Other game builds are not supported: every address is for 1.0.2.1 only.
- Single-player only. Do not use it online.

## Credits

- Made by Theos Hachi.
- [VISE](https://github.com/letilav0/VISE) (MIT) for the script extender.
- The two vault door model hashes (used only to skip vault doors) are facts published by the
  OpenVault project. No code of theirs is used.
- Native call forms were read from scripts decompiled with OpenRage.

This mod contains no game files and no code from the game. It is not affiliated with or endorsed
by Rockstar Games or Take-Two Interactive.

## Licence

MIT, see `LICENSE`.
