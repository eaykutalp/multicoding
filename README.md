# MultiCoding

[Download the latest release](https://github.com/eaykutalp/multicoding/releases/latest) · [DMG](https://github.com/eaykutalp/multicoding/releases/latest/download/MultiCoding-0.9.3.dmg) · [ZIP](https://github.com/eaykutalp/multicoding/releases/latest/download/MultiCoding-0.9.3.zip)

**Claude Code, Codex and Antigravity sessions in one native macOS app.**

MultiCoding gives each project a sidebar of terminal sessions. See which agents are working or waiting, resume the same conversations, and manage parallel work from one place.

## Workspace

Open Settings → Conversation layout and choose Chat View, Terminal View or Remember Last View. The view switcher keeps the same running session. Shells and custom commands always show their terminal.

- Click the project name or press ⇧⌘P to search by name or folder and switch projects. Pick Recent or Manual in Project settings → Session order. All Projects keeps drag-and-drop organization. The bell lists requests across projects.
- Use ⇧⌘G for the live grid. Select a tile heading to return to one session. Resource figures cover terminal child processes, excluding the separate Codex management server.
- Search titles and folders across providers with ⇧⌘O → All. Search loaded messages within a conversation. ⌘K jumps to workspace tabs.
- In Edit Project, enter optional CLI model identifiers. Settings lets you customize prompt templates and the shortcuts for Jump and Grid.

See [workspace behavior and limitations](docs/workspace.md).

## What it does

- Runs Claude Code, Codex, Antigravity, custom commands and plain terminal sessions.
- Keeps each session's agent and conversation identity when project defaults change; resume or restart the same conversation. Session numbers stay unique within each project.
- Shows session activity, notifications, agent approvals and subagents where supported.
- Offers a project setting to skip permission prompts across Claude Code, Codex and Antigravity. Codex remote sessions resume with their configured permissions.
- Creates isolated Git worktrees for parallel tasks, with diffs, review notes and GitHub pull request status.
- Includes file preview, a local web preview, image/file attachments and recent conversations.
- Shows provider usage limits when available. No telemetry or automatic updater.

## Install or build

The 0.9.3 release is ad hoc signed without Apple notarization. macOS may block it on first launch. Download MultiCoding from this repository's Releases and move it to Applications. Or build locally (requires Xcode 26 / Swift 6.2 or later):

```sh
./build.sh
```

Supported on Apple Silicon and macOS 14+. Install the agent CLIs you want to use: `claude`, `codex`, or Google's Antigravity CLI (`agy`). A plain shell works without them. See [build instructions](docs/building.md).

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| New terminal / shell | ⌘T / ⇧⌘T |
| New project / worktree session | ⇧⌘N / ⌥⌘T |
| Open folder / recent conversations | ⌘O / ⇧⌘O |
| Close session / close window | ⌘W / ⇧⌘W |
| Rename / edit session | ⌘R / ⌘I |
| Restart / interrupt session | ⇧⌘R / ⇧⌘. |
| Start or continue session | ⇧⌘↩ |
| Jump to session | ⌘K |
| Switch project | ⇧⌘P |
| Previous / next session | ⇧⌘[ / ⇧⌘] |
| Select session 1–9 in project | ⌘1 … ⌘9 |
| Right panel / Files / Changes / Browser | ⌥⌘F / ⌥⌘1 / ⌥⌘2 / ⌥⌘3 |
| Increase / decrease / reset terminal font | ⌘+ / ⌘− / ⌘0 |

## Privacy

MultiCoding has no telemetry and does not check for or install updates. Integrations use each provider's own login; Codex management uses an authenticated local connection. See [privacy details](docs/privacy.md).

## Credits

Created by [Emre AYKUTALP](https://emreaykutalp.com). MultiCoding is independent and is not affiliated with Anthropic, Google or OpenAI. Licensed under [MIT](LICENSE).
