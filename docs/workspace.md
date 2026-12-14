# MultiCoding workspace beta

## Sessions and projects

Choose a project from the sidebar to see its pinned, active, recent and archived sessions. Stars move favorite projects to the top. Remaining projects follow the last session selection. Use All Projects for manual ordering and moving sessions. Archiving hides a stopped session from normal navigation and startup without deleting its provider history. Restore from Archived or open it from Recent Conversations.

Selecting a tab respects the launch preference. Explicitly opening a conversation in Recent Conversations requests a resume. A stopped Codex tab reuses its exact thread ID. Only saved threads get an automatic retry after a temporary transport error. If another server owns the thread, close that client before retrying. Select Terminal View to inspect CLI prompts. Connection diagnostics stay in memory for up to 100 events. They may include filenames and server errors.

## Conversation views

Terminal View is the initial default. Changing layouts keeps the terminal process alive. Plain shells and custom commands stay in Terminal View. The grid shows up to four terminal sessions per page. CPU and RSS are estimates for descendants of each terminal shell.

- Codex reads structured items in pages of 50 and receives updates from the existing app-server. Live replies, command output, changes, approval and interrupt actions use the selected thread. Context figures appear when the server reports them.
- Claude Code reads completed messages and tool records incrementally from the pinned local JSONL file. The initial read is bounded to 4 MB and the view keeps up to 300 entries. Partial text may only appear after Claude writes a record.
- Antigravity reads supported JSONL records from the exact conversation folder. When that log is absent or unrecognized, the view mirrors the live terminal and may include CLI decorations. Use Terminal View for CLI-specific interactions.
- Claude and Antigravity require a recognized interactive process and bracketed paste for the composer. If input is unavailable use the terminal. Keep the CLI input empty when sending from Chat.
- Editing a previous user message copies it to the composer for a new turn. Drafts and pending file references are kept in memory per tab. Drag local files or use the attachment button. Review file diffs in the Changes panel.
- Recent Conversations searches titles, previews and folders across up to 300 recent items per provider. In-chat search filters loaded content. Provider-side history and account limits remain controlled by the installed CLIs.

## Verification

Use swift test. For exact-ID resume, install Codex CLI 0.166.0 and run MULTICODING_CODEX_INTEGRATION=1 swift test --filter CodexConnectionTests. The local smoke script also checks real TUI attachment, approvals, interruption and the bracketed paste signal.

For manual testing, use zsh build.sh --beta to keep the release workspace separate. Open a saved conversation, stop it, reopen it from history, then switch layouts mid-response. Check multiple project notifications, drag a file, switch tabs with a draft, and verify archive/restore after relaunch. A beta built by CI is ad hoc signed and has not been notarized.
