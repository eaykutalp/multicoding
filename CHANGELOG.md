# Changelog

## 0.9.3

- Switch projects with a click or ⇧⌘P. Search by name or path, favorite projects and see running work and pending requests.
- Choose Recent or Manual in each project's settings. Existing projects inherit the previous sidebar preference.
- Open session alerts directly in their project, including from Grid. Choose macOS and in-app alerts, sound and privacy in Settings → Notifications.
- Distinguish completion, failure, input, approval and quota alerts. Interrupted Codex turns no longer report success.
- Long-command alerts are optional and require OSC 133 shell integration. Agent and quota reporting depends on the provider.

## 0.9.2

- Find files and folders with @, insert prompt shortcuts and skills with /, preview image attachments and export conversations to Markdown.
- Choose reasoning and permissions per session. Review inline diffs and see timing, model and context information where available.
- Queue follow-up messages. Codex advances on a confirmed successful turn. Claude Code and Antigravity keep queued messages for manual review.
- Customize project icons and colors, group sessions by date or drag to reorder, and use ⌘K to find sessions by project, agent, status or title.
- Improve saved Codex session recovery, filter Antigravity transcript metadata and simplify the layout switcher to Chat and Terminal.

## 0.9.0

- Reopen stopped conversations from history, coordinate Codex shutdown by thread, and report startup and persistence errors.
- Add Chat, Split and Grid views, project favorites, session pins and archive, combined history, templates, per-project models, and connection diagnostics.

## 0.8.10

- Fix resuming long Codex conversations by avoiding full history downloads during management requests.
- Increase the Codex WebSocket message limit for large responses.

## 0.8.9

- Keeps the Dock attention badge in sync and marks blocked sessions when you leave the app or switch sessions, even if they began waiting while selected.

## 0.8.8

- Repairs stale Antigravity statusline paths from earlier app bundles while preserving custom statusline commands. Antigravity conversation IDs can now be collected again for exact session resume.
- Bounces the Dock icon once when an unattended session newly needs attention; the existing badge count remains.

## 0.8.7

- Removes leftover compatibility code for the former internal app name.
- Updates the README with the current feature set and app screenshot.

## 0.8.6

- Fixes Codex remote session resume when the project setting to skip permission prompts is enabled. Remote resume no longer passes an unsupported CLI permission override.

## 0.8.5

- Generates unique session numbers per project, repairs duplicate app-generated names on launch and covers standard, recent and worktree session creation.
- Adds a project setting to skip permission prompts for Claude Code, Codex and Antigravity. Codex uses `never` approvals with `danger-full-access`; the setting is off by default.

## 0.8.4

- Starts the local Codex TUI client from the home directory while keeping the remote thread attached to its project workspace. This avoids local config refreshes probing macOS-protected Desktop/Documents project paths.

## 0.8.3

- Adds the latest DMG/ZIP release links to the top of the README.
- Selecting Play on a session now selects and reveals its terminal.
- Shows Codex root and subagent permission requests under their session with per-request Allow/Deny actions.
- Updates Codex resume commands to use the MultiCoding token environment variable (fixes the stale 0.8.0 command when the app is updated).

## 0.8.2

- Consolidates previous-install session, preference and worktree-command migration in one compatibility file.
- Uses MultiCoding names throughout source, tests, resources and user-facing docs.

## 0.8.1

- Renamed the Swift package, app target, source and test folders to MultiCoding.
- Migrates existing projects and sessions into the MultiCoding support folder on first launch.
- Updated Antigravity and Codex integration labels and internal identifiers.

## 0.8.0

- Initial MultiCoding release with Claude Code, Codex and Antigravity sessions.
- Project sidebar, session resume, Git worktrees, change review, file preview and local browser panel.
