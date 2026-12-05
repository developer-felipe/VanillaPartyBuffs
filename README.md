# Vanilla Party Buffs

![WoW Forever](https://img.shields.io/badge/WoW-Forever-c79c6e)
![Interface](https://img.shields.io/badge/interface-16001-blue)
![Version](https://img.shields.io/badge/version-0.1.2-brightgreen)

Vanilla Party Buffs adds buff and debuff icons, cast bars and pet frames to the vanilla party frames in WoW Forever.

## Language version
- [English](README.md)
- [Español](README_ES.md)

The addon works in Spanish on Spanish clients and in English on every other client.

## Download
Get the [latest release](../../releases/latest) (`VanillaPartyBuffs-x.y.z.zip`) and follow the installation guide below.

## Install
**Requirements:** WoW Forever only.

1. Unzip the file.
2. Copy the `VanillaPartyBuffs` folder to:

```
World of Warcraft/_forever_/Interface/AddOns/VanillaPartyBuffs/
```

3. The folder must be named exactly `VanillaPartyBuffs`, the same as the `.toc` file. Keep the included `Libs/` and `Art/` folders.
4. Log in, or type `/reload` if the game is already running.

## Features

- Shows **every buff** and **only the debuffs you can dispel** on each party member.
- Filters buffs by your class, consumables and world buffs.
- Plays a sound alert while a member has a debuff you can dispel.
- Adds cast bars for every party member.
- Shows the pet of each member next to their frame, with a ghost when it dies.
- Moves pets and cast bars by dragging, from `/vpb move` or from Edit Mode.
- Keeps the party frames spaced with smooth animations when the group changes.
- Includes a test mode and settings saved per character.
- English and Spanish interface.

## Slash Commands

| Command | Description |
|---------|-------------|
| `/vpb` | Open the options window |
| `/vpb test` | Toggle test mode |
| `/vpb sound` | Preview the selected alert |
| `/vpb move` | Place the pets and the cast bars |
| `/vpb dispel any` or `/vpb dispel mine` | Show every dispellable debuff, or only the ones your class can dispel |
| `/vpb reset` | Restore the defaults outside combat |
| `/vpb help` | Show the available commands |

The panel is also available under Options > AddOns > Vanilla Party Buffs.

## Information

- It works with the default party frames, not the raid-style ones.
- The party frames cannot be moved in combat: the icons keep to the space already reserved and the extra ones appear when the fight ends.
- It shares one Edit Mode panel with Buff Beacon when both are installed.
- To report a problem, open an [issue](../../issues) with reproduction steps. If the frames move or blink, record `/vpb movelog` and attach it.

## Contribution

Contributions are welcome: open a Pull Request on GitHub.

**Want to add your language?** See [CONTRIBUTING.md](CONTRIBUTING.md) for the step-by-step guide.
