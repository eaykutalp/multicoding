# MultiCoding workspace

## Sessions and projects

Choose a project from the sidebar to see its pinned, active, recent and archived sessions. Stars move favorite projects to the top. Remaining projects follow the last session selection. Use All Projects for manual ordering and moving sessions. Archiving hides a stopped session from normal navigation and startup without deleting its provider history. Restore from Archived or open it from Recent Conversations.

Selecting a tab respects the launch preference. Explicitly opening a conversation in Recent Conversations requests a resume. A stopped Codex tab reuses its exact thread ID. Only saved threads get an automatic retry after a temporary transport error. If another server owns the thread, close that client before retrying. Select Terminal View to inspect CLI prompts. Connection diagnostics stay in memory for up to 100 events. They may include filenames and server errors.

Click the project name and arrows together or use ⇧⌘P. Filter by name or path, move with the arrow keys and press Return to switch. Escape dismisses the picker. Use Add Project to choose a folder. Switching leaves existing processes running. The running count uses explicit working events and a sample of active shell or custom command descendants while the picker is open. An idle connected agent does not count as working. Some CLIs provide no work status.

## Notifications

Use Settings → Notifications to choose events, delivery style, sound, privacy and in-app alerts. Test Notification sends an explicit macOS notification independently of the regular filters. macOS permissions, Focus and banner settings affect delivery. Session alerts appear inside the active workspace or in macOS when it is in the background. Selecting an alert focuses its project and existing session, leaving Grid. A stale alert cannot reopen a deleted session. Quota alerts apply to the provider account and do not select an arbitrary session.

MultiCoding uses Codex protocol events and supported terminal status records. Coverage depends on the agent. Programs can send notifications with OSC 9 or OSC 777. Optional long-command alerts require a shell that reports OSC 133 C and D with an exit code after at least 30 seconds. No shell configuration is installed. Quota alerts depend on available usage data reaching 100% and reset when usage drops. System banners hide session titles, project names and message text by default. Turning off that privacy setting can expose command details on the lock screen.

## Conversation views

Terminal View is the initial default. Changing layouts keeps the terminal process alive. Plain shells and custom commands stay in Terminal View. The grid shows up to four terminal sessions per page. CPU and RSS are estimates for descendants of each terminal shell.

- Codex reads structured items in pages of 50 and receives updates from the existing app-server. Live replies, command output, changes, approval and interrupt actions use the selected thread. Context figures appear when the server reports them.
- Claude Code reads completed messages and tool records incrementally from the pinned local JSONL file. The initial read is bounded to 4 MB and the view keeps up to 300 entries. Partial text may only appear after Claude writes a record.
- Antigravity reads supported JSONL records from the exact conversation folder. Only conversation records are rendered. CLI banners and account details stay in Terminal View. Use Terminal View for CLI-specific interactions.
- Claude and Antigravity require a recognized interactive process and bracketed paste for the composer. If input is unavailable use the terminal. Keep the CLI input empty when sending from Chat.
- Editing a previous user message copies it to the composer for a new turn. Drafts and pending file references are kept in memory per tab. Drag local files or use the attachment button. Review file diffs in the Changes panel.
- Recent Conversations searches titles, previews and folders across up to 300 recent items per provider. In-chat search filters loaded content. Provider-side history and account limits remain controlled by the installed CLIs.

## Composer and navigation

- Open the gear next to a project and choose **Project settings → Session order**. Select **Recent** to group stopped sessions by their last opened date or **Manual** to drag sessions into order. Click **Save**. Each project remembers its own choice. All Projects keeps its existing drag order.
- Use ⌘K to match a combination of project, agent, status and title, then navigate with arrow keys and Return.
- At the end of the draft, type @ to find a project path or / to find prompt shortcuts and local skills. Use Tab for the first match, arrows and Return for a selected match, or Escape to dismiss. Picking an item inserts text for review. File search skips hidden entries, generated folders and symlinks, and stops after 30,000 entries. It skips the home directory and filesystem root.
- Use the sliders next to the model for reasoning, permissions, queue and Markdown export. Model selection applies to the project. Reasoning applies to this session on supported Codex and Claude models. Permission changes require a confirmed restart. Claude and Antigravity use their plan modes. Codex uses its read-only sandbox with approvals disabled in restricted mode.
- While a Codex turn is running, Return queues the next message. Only a confirmed successful completion of the same conversation advances the queue. Stop, errors and a changed conversation pause automatic delivery. Use the queue button to review or remove items. Use Edit next to restore a paused item into an empty draft. Claude and Antigravity require manual review and sending. Pending items are in memory and disappear when the session is removed or the app quits.
- Export reads the recorded history, including older pages. As in Chat View, it omits unsupported records and limits individual tool outputs and patches. Review the file for private information before sharing.

## Verification

Use swift test. For exact-ID resume, install Codex CLI 0.166.0 and run MULTICODING_CODEX_INTEGRATION=1 swift test --filter CodexConnectionTests. The local smoke script also checks real TUI attachment, approvals, interruption and the bracketed paste signal.

For manual testing, use zsh build.sh --beta to keep the release workspace separate. Open a saved conversation, stop it, reopen it from history, then switch layouts mid-response. Check multiple project notifications, drag a file, switch tabs with a draft, and verify archive/restore after relaunch. A beta built by CI is ad hoc signed and has not been notarized.
