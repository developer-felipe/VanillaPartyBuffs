# Changelog

All notable changes to this project are documented in this file.

## [0.1.3] - 12-05-2026

### Changed

- In groups the addon uses about a third of the time it used in combat, and makes almost no memory garbage.
- Edit Mode opened during combat now comes up as soon as combat ends.
- `/vpb perf` shows what each part costs.

## [0.1.2] - 12-05-2026

### Changed

- The cast bar and pet move handles use the game's own Edit Mode selection look: blue on what can be moved, gold on the one selected.
- The Edit Mode options panel moved to a new position, right under other panels placed beside the Edit Mode window.

### Added

- `/vpb perf [sec]` measures the addon's CPU and memory with the game's own addon profiler.

## [0.1.1] - 12-04-2026

### Fixed

- Buff icons always stay under their party member's frame. In combat they no longer jump to the right of the frame when the game packs the party frames together.
- A hunter's pet now appears and disappears together with its owner, with the same fade and timing, also when the owner leaves the group.
- A pet that had faded away no longer stays invisible when it is shown again.

### Changed

- `/vpb movelog` now notes combat start and end, group changes and loading screens, marks the movements made in combat, and records whether the party frames are protected.

## [0.1.0] - 11-30-2026

### Added

- Buff icons for every party member and only the debuffs you can dispel, with a border colored by type.
- Buff filters, sound alert and adjustable icon size, position and limits.
- Cast bars for every party member.
- Pet frames for the party members, with a ghost for a dead pet.
- Placement of pets and cast bars with `/vpb move` or Edit Mode, shared with Buff Beacon.
- Smooth party spacing and icon animations.
- Test mode with simulated buffs and debuffs.
- Options window with a live preview and native AddOns panel access.
- Optional movement diagnostics with `/vpb movelog`.
- Character-specific settings.
- English and Spanish interface.
- Project documentation and contribution guide.
