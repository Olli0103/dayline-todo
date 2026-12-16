# Dayline 1.0 development plan

[Working agreement](workflow.md) · [Roadmap](roadmap.md) · [Open issues](https://github.com/OpenTodoApp/dayline-todo/issues)

The goal for 1.0 is a dependable daily task list on iPhone, Mac and Apple Watch. A user should be able to add a task offline, change it on a second device and find the same result in OpenTodo on the web. If a change cannot be saved, the user needs to know what happened and how to recover the input.

## OpenTodo comparison

Reviewed on 14 December 2026 against the two published tags below. The [client version check](../Packages/OpenTodoKit/Sources/OpenTodoAPI/ServerVersion.swift) sets a **1.6.0 minimum** and records **1.15.0 as tested**. The public feature comparison now reaches **1.20.0**. Runtime verification of that release is tracked in [#25](https://github.com/OpenTodoApp/dayline-todo/issues/25).

### What changed in [OpenTodo 0.20.0](https://github.com/OpenTodoApp/OpenTodo/releases/tag/v0.20.0)

This historical release gives us a feature checklist. It predates the minimum server version the app accepts.

| Upstream feature | Dayline scope |
| --- | --- |
| Today in Upcoming, timed tasks and the Today count | Compare ordering, visibility and the app icon count with the web client. Test a task with a time across midnight and a time-zone change. Track device evidence in [#12](https://github.com/OpenTodoApp/dayline-todo/issues/12) and [#13](https://github.com/OpenTodoApp/dayline-todo/issues/13). |
| Routines, previews and run history | Keep authoring in the web app. Verify that server-created tasks appear correctly after sync. |
| Themes, custom palettes and imports | Preserve the native appearance and accessibility settings. Treat imported themes as a later design question. |
| Outlook and Microsoft 365 calendars | Dayline displays events from device calendars. Server account setup stays on the web. Check for duplicate events when the same calendar is available twice. |
| Obsidian capture and folder sync | The upstream plugin owns import. Check that tasks it creates arrive like other server changes. A native plugin is outside the 1.0 scope. |

### What changed in [OpenTodo 1.20.0](https://github.com/OpenTodoApp/OpenTodo/releases/tag/v1.20.0)

The earlier roadmap compared features through 1.18.0. Upstream folded the unreleased 1.19 changes into 1.20.0. Compare the [server contract](server-contract.md) and actual fixtures before updating the tested baseline.

| Area | Acceptance for 1.0 | Further work |
| --- | --- | --- |
| Note comments, presence, shelving and resurfacing | Keep note-only comments out of task threads. Accept unfamiliar fields and events without losing unrelated changes. Verify in [#25](https://github.com/OpenTodoApp/dayline-todo/issues/25). | Standalone notes, voice notes, collaborative editing and comments on passages. |
| Membership and account changes | Verify that revoked access takes effect across subprojects and queued edits have an understandable outcome. Use [#16](https://github.com/OpenTodoApp/dayline-todo/issues/16) and [#26](https://github.com/OpenTodoApp/dayline-todo/issues/26). | Managing members and workspace administration stay on the web. |
| Protected content | Keep unsupported values intact and make editing limits clear. Assess [#32](https://github.com/OpenTodoApp/dayline-todo/issues/32) before a release candidate. | Full editing of encrypted content needs a separate design. |
| Mobile screens and extensions | Test narrow and wide layouts, handoff and recovery on supported devices. On iPad, also check the sidebar and inspector, a hardware keyboard, a pointer and two windows. Keep a real fold and unfold in [#2](https://github.com/OpenTodoApp/dayline-todo/issues/2). | Additional Watch lists and richer complications are follow-ups. |

## Account isolation before 1.0

Keep the shipping interface on one server. Prepare storage [#53](https://github.com/OpenTodoApp/dayline-todo/issues/53), routing [#54](https://github.com/OpenTodoApp/dayline-todo/issues/54) and independent sync sessions [#55](https://github.com/OpenTodoApp/dayline-todo/issues/55) before adding more account-dependent features. New work that outlives a view must retain its owning account or an account-bound repository. Test with identical object IDs on two servers and change the foreground selection before completion.

Keep additional sign-ins disabled until upgrades, interrupted removal, downgrades and legacy extension commands preserve account boundaries. Follow [#51](https://github.com/OpenTodoApp/dayline-todo/issues/51) for the later picker, sidebar and combined views.

## Parallel work

Start independent work from the same reviewed base. Use [the queue](https://github.com/OpenTodoApp/dayline-todo/issues?q=is%3Aissue+is%3Aopen+label%3Aready) and assign one owner per overlapping change. The rows below describe ownership boundaries. They do not require four simultaneous builds.

| Area | First work | Dependencies and evidence |
| --- | --- | --- |
| Sync and storage | [#26](https://github.com/OpenTodoApp/dayline-todo/issues/26) refused edits, [#28](https://github.com/OpenTodoApp/dayline-todo/issues/28) opening and migrating the store | Coordinate with [#25](https://github.com/OpenTodoApp/dayline-todo/issues/25) and [#32](https://github.com/OpenTodoApp/dayline-todo/issues/32) before changing the contract. Follow with [#31](https://github.com/OpenTodoApp/dayline-todo/issues/31) retry policy. Verify interrupted handoff in [#14](https://github.com/OpenTodoApp/dayline-todo/issues/14). |
| iPhone and shared editing | [#27](https://github.com/OpenTodoApp/dayline-todo/issues/27) note drafts and the typing cases in [#23](https://github.com/OpenTodoApp/dayline-todo/issues/23) | Check recognition in [#4](https://github.com/OpenTodoApp/dayline-todo/issues/4), drag and Undo in [#7](https://github.com/OpenTodoApp/dayline-todo/issues/7), and large text in [#3](https://github.com/OpenTodoApp/dayline-todo/issues/3) and [#6](https://github.com/OpenTodoApp/dayline-todo/issues/6). Keep simultaneous edits to the same editor together. |
| Mac, Watch and extensions | The project-section case in [#23](https://github.com/OpenTodoApp/dayline-todo/issues/23) and the core interface in [#12](https://github.com/OpenTodoApp/dayline-todo/issues/12) | Test real devices through [#18](https://github.com/OpenTodoApp/dayline-todo/issues/18). Keep expanded Watch scope in [#8](https://github.com/OpenTodoApp/dayline-todo/issues/8). |
| Compatibility, CI and release | [#25](https://github.com/OpenTodoApp/dayline-todo/issues/25) server fixtures and [#29](https://github.com/OpenTodoApp/dayline-todo/issues/29) wide simulator coverage | Coordinate workflow edits with [#30](https://github.com/OpenTodoApp/dayline-todo/issues/30). Collect [#5](https://github.com/OpenTodoApp/dayline-todo/issues/5) performance results and [#17](https://github.com/OpenTodoApp/dayline-todo/issues/17) changelog checks for [#33](https://github.com/OpenTodoApp/dayline-todo/issues/33). |

## What has to pass

1. **Integration.** Check [the combined changes](https://github.com/OpenTodoApp/dayline-todo/pull/24) against the full matrix. Record compact, regular-width and real Duo results separately. A landscape simulator can establish regular width. Folding and unfolding still require hardware.
2. **Data safety.** Reproduce the important failure paths with fictional data. Keep refused values and note drafts recoverable where permitted. Upgrade without losing pending edits. Verify a reconnect does not apply the same change twice.
3. **Daily use.** Exercise German and English Quick Add, edit a time in the middle of a title, compare Mac project sections with the web app, and verify large text, keyboard navigation and VoiceOver. Record remaining limitations in the relevant issue.
4. **Release candidate.** Verify cross-client sync ([#13](https://github.com/OpenTodoApp/dayline-todo/issues/13)), a clean demo workspace ([#15](https://github.com/OpenTodoApp/dayline-todo/issues/15)), access boundaries ([#16](https://github.com/OpenTodoApp/dayline-todo/issues/16)), release notes ([#17](https://github.com/OpenTodoApp/dayline-todo/issues/17)) and hardware ([#18](https://github.com/OpenTodoApp/dayline-todo/issues/18)). Link full CI for the selected commit in [#33](https://github.com/OpenTodoApp/dayline-todo/issues/33). Use the [release process](workflow.md#release-decisions) for distribution.

iPad is part of 1.0: the universal app runs there with the sidebar, the inspector, menu commands and several windows. After 1.0, reconsider what iPad still lacks ([#9](https://github.com/OpenTodoApp/dayline-todo/issues/9)), advanced offline recurrence ([#10](https://github.com/OpenTodoApp/dayline-todo/issues/10)), additional Watch surfaces ([#8](https://github.com/OpenTodoApp/dayline-todo/issues/8)) and spoken capture ([#11](https://github.com/OpenTodoApp/dayline-todo/issues/11)) against user feedback. Keep [the public roadmap](roadmap.md) focused on what users will see.
