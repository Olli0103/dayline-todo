# Dayline 1.0 delivery plan

Agreed 15 December 2026. This is the working sequence for the [1.0 development plan](v1-plan.md).
The [roadmap](roadmap.md) defines public scope. Use [the release checklist](https://github.com/OpenTodoApp/dayline-todo/issues/33) for evidence against the selected commit. Early 2027 remains a target.

## 1. Protect edits and integrate recovery

- [ ] Land [#64](https://github.com/OpenTodoApp/dayline-todo/pull/64) first. Check nested subtasks, text size, offline creation followed by completion, restart and ordered replay (#14, #31).
- [ ] Bring [#50](https://github.com/OpenTodoApp/dayline-todo/pull/50) onto the merged base. Preserve independent sessions and database recovery. Review the local integration tests for Watch queues and unknown unsent counts. Check refused structure edits, concurrent notes and upgrades (#25–28). Verify reconnect version checks separately (#31).
- [ ] Prepare a capture PR in parallel (#39, #4, Quick Add cases of #23 and core local recognition in #42). Keep the last valid file and current text on failure. Distinguish unreadable and missing drafts. Test retry, discard, account changes, delayed writes and relaunch. Immediate submission must match the final local input, including German times, without waiting for the server.

### Next bundle · Project navigation and capture

Ship the capture work above together with project navigation, help and the list performance work in one PR, separate from #64.

- [ ] Mac and iOS show project sections in server order including empty sections (#23). Fold each independently. Add inline below the tasks, keep the target through draft recovery, respect read-only access and test undo.
- [ ] In Multi-Server Labs, show cross-server favorites above collapsible server trees, allow multiple workspace selections per server, preserve project nesting and keep favorites reachable when folded.
- [ ] Open the project root to search and manage projects, filter archived projects, and show each project's completed share with a bar and percentage. Keep empty or unknown totals distinct from 100%. Check Mac and iOS.
- [ ] Add archive and restore on both platforms with role checks, offline replay and preserved tasks. Make archived projects discoverable.
- [ ] Put Filters & Labels and Reporting near the top of each sidebar. Summarize personal and team events by day, without inferring an actor from the assignee.
- [ ] Place a notification bell by the sidebar toggle. Include All, Unread, individual read state and Mark All as Read. Preserve entries and isolate each account. Keep Help at the bottom of the sidebar.
- [ ] Ship searchable offline help on macOS and iOS, with the same English and German articles readable in Git. Link first steps, capture, projects, sync recovery and shortcuts. Labs guides stay in Git, because [Labs is in Debug builds only](labs-access.md). Check links and search as part of CI.
- [ ] Verify all changes together with the same project IDs on different servers, English/German, keyboard, VoiceOver and large type.

### Integration order and acceptance tests

Each row names the owner of the change and the checks required before it can ship. A local commit or a type check alone does not close a row. Integration owns cross-feature cases and the final runs on one commit.

| Order | Workstream and handoff | Required automated checks |
| --- | --- | --- |
| 1 | Capture and section UI tests. Use the same grouped list and editor on Mac and iOS. | With the Work fixture, fold two sections independently. Add in empty Planning, check its count and placement, undo, cancel and reopen. Check stale sections, interrupted writes, restored drafts, parsing on Return and denied writes. |
| 2 | Project overview. Integrate navigation before archive actions touch the same menus. | Check root to child navigation, search, active versus archived, create and edit permissions, unknown and empty progress, 0%, partial and complete. A child's tasks must not inflate its parent's total. |
| 3 | Archive and restore. Reconcile structure writes with recovery from #50. | Owner and admin versus editor and viewer. Archive offline, restart, replay, restore. Verify unchanged task IDs, reminder eligibility, exclusion from Today, no Trash entry and a rejected write. Test both platforms via the project menu and overview. |
| 4 | Labs sidebar. Keep team and personal workspaces distinct from the main app. | Same IDs on two servers, nested projects, star and unstar, move siblings, hide, filter, relaunch, remove one account. Verify a folded server keeps its favorites and a tree filter leaves Today and Inbox alone. |
| 5 | Filters and labels. Integration places the entry near the top and routes task taps. | Check real label counts and results, empty search, overdue boundary, archived projects, permissions and workspace changes. Open a row on both platforms and verify the owner. |
| 6 | Reporting. Integration connects the destination and checks incoming events. | Check day boundaries with a fixed clock, person, project and period filters, duplicate events, offline and permission errors. Show a personal result without a team. Never use an assignee as evidence of who performed an action. |
| 7 | Notifications. Integration places the bell by the sidebar toggle. | Deliver two events in A and one in B. Mark one read, then mark all read in A. Expect badge zero, Unread empty, both entries still in All and B unchanged. Relaunch, repeat the action, deliver another event and check its link. Verify a removed project cannot reveal content. |
| 8 | Help. Integrate after navigation labels and permissions are settled. | Keep one source for Git and offline app content. Check German and English parity, broken links, lookup and zero matches. Verify the fixed sidebar footer, compact entry and Mac Help menu. Confirm instructions against actual shipped actions. |
| 9 | Today and Upcoming performance (#5). Build the reorder index once per list state. | Compare step and drop results with the original list traversal, including subtasks, permissions, changed rows, day parts, time zones and team visibility. Measure the first lookup separately from subsequent lookups. Keep device scrolling measurements open. |

**CI evidence.** Run the real Swift package tests on Linux and macOS. Run the iOS section suite in editing and the Labs suites in remaining. Check the Mac UI class list and test results. Exercise new flows twice on independent fixture state, with no sleeps or retries hiding failures. Review affected English and German snapshots on the pinned simulator, including wide and folded layouts. Run Watch and extension regressions for shared model changes. Keep real-device and VoiceOver checks separate. Capture the commit, test selectors, pass counts, skips and any unresolved failures.

## 2. Make everyday actions dependable

- [ ] Completion and Undo PR (#36, #37, #7). Confirm success only after local persistence. Test partial child writes, intentional open children, replay and Undo across lists, widgets and Shortcuts. Verify explicit times in Shortcuts and Siri (#43).
- [ ] Accessibility and interface PR (#2, #3, #6, #38, #40). Start with Today widget counts at the largest text sizes. Verify VoiceOver, onboarding and demo persistence, regular width, and project sections against the web client. Recheck existing fixes before adding code.
- [ ] Recheck restoration and snapshot failures (#41). Preserve meaningful assertions. Record unresolved defects before freezing features.

## 3. Freeze features and qualify one release candidate

- [ ] Check a real OpenTodo 1.20.0 server (#25). Keep 1.15.0 as the tested baseline until verified. Exercise Mac, iPhone, Watch and web sync, interrupted transfers, workspace access and unsupported protected fields (#13, #14, #16, #32).
- [ ] Run English and German core flows, VoiceOver, keyboard, launch and scroll measurements. Verify folding on a real Duo, WidgetKit, Watch, notifications and location reminders on hardware (#5, #6, #12, #18). Simulator runs do not establish device behavior.
- [ ] Verify a clean demo, changelog, localized store copy, screenshots, privacy answers and known limitations (#15, #17, #33). Keep credentials and review account details private.
- [ ] Record the exact SHA, full CI, Release CI, unsigned archive checks and device results in #33. Follow [release decisions](workflow.md#release-decisions) for separate approval of signing, TestFlight, review and publication.

## Parallel work and integration

| Owner | First assignment | Boundary |
| --- | --- | --- |
| Fable 1 | Draft recovery and local recognition | Quick Add only. Coordinate task-detail changes after #50. |
| Fable 2 | Today widget, large text and VoiceOver | Widget presentation and tests. Leave completion logic to #37. |
| Fable 3 | Large list performance | Base on #64. Avoid editing shared row views or changing ordering semantics. |
| Integration | #64, then #50, review and release evidence | Review each isolated commit, reconcile with main and run affected tests before publishing. |

Keep parallel work in separate worktrees. Use the private iPhone pool for reviewed internal changes. Mac, Watch and snapshots stay on Clawmac. Public contributions stay on hosted runners.
Keep public 1.0 single-server and additional accounts in Labs, which ships in Debug builds only. Revisit combined views for 1.1. iPad ships with the universal app in 1.0. Defer Ramble, AI planning, time tracking, expanded Watch surfaces, command palette and advanced offline recurrence until after 1.0.
