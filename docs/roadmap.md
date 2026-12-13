<!--
Dayline's public roadmap. This file is the source: website/roadmap.html is generated from it.

After every edit run

    python3 scripts/release/roadmap.py

and commit docs/roadmap.md and website/roadmap.html together. A test fails while the page
differs from this file, so a stale page can't be merged. Never edit website/roadmap.html by hand.

What the generator understands: one "# " title, "## " sections, "### " sub-headings, paragraphs,
"- " list items (one line each), **bold** and [text](https://… or /path) links. Anything else
(tables, nested lists, images) stops it with an error. HTML comments like this one are never
shown on the website; text that looks like HTML is shown as text.

Rules for the words (the page is public, the repository is not):
- Now, Next, Later. Short lines a user understands. No dates except "v1: early 2027".
- No issue numbers, work package names, pull requests or github.com links outside comments
  (the generator refuses them). The one exception is the public feedback tracker,
  https://github.com/Olli0103/dayline-feedback: links to it, its issue list and its two forms
  are allowed.
- An item that came from a request in the tracker links it at its end, with the word
  "requested" as the link text, before the item's comment if it has one:

      - Saved filters. ([requested](https://github.com/Olli0103/dayline-feedback/issues/12))

  Only "- " items may link an issue, only issues of that repository, and the text must be
  "requested". Several requests: one link each. Label the issue on-roadmap there.
- Nothing is called done that isn't merged. When an item ships, remove it here; the changelog
  tells that story. Move items between sections as plans change.
- Items that need something from the OpenTodo server say so.
- Every item under "From the OpenTodo web app" ends with a comment naming the upstream version
  that introduced the feature and its row in docs/research/gap-analysis.md.
- When OpenTodo releases a new version, compare again and update the "Compared with" line
  (docs/release.md, "Roadmap").

Compared with OpenTodo v1.18.0 (released 2026-12-10), the latest release when checked on
2026-12-11 against its CHANGELOG.md and releases page. Baseline: docs/research/gap-analysis.md.

State on 2026-12-11 (evening): selecting several tasks on iPhone, Trash and the notes preview in
task rows are merged on main and in TestFlight build 20261211.2019. "Now" lists what version 1
contains, so they stay there until version 1 is released. Background sync improves what "Now"
already lists and gets no line of its own; the changelog tells it.

Added 2026-12-12 from TestFlight feedback (owner: version 1): sorting tasks by hand in lists and
Today, and formatted notes in task details. Added the same day at the owner's request: profile
pictures from the server.
-->

# Roadmap

What we’re building for Dayline, and in which order. Plans change, so this is a direction and not a promise. What has already shipped is in the [changelog](/changelog).

Missing something? Suggest a feature, or vote for one with a 👍, in the [public feedback tracker](https://github.com/Olli0103/dayline-feedback/issues?q=is%3Aissue+is%3Aopen+sort%3Areactions-%2B1-desc).

Dayline is a client for your own OpenTodo server. Some items need something from the server first, and say so. The lists headed “From the OpenTodo web app” were compared with OpenTodo 1.18.0, the latest release when we last checked.

## Now

**Version 1, planned for early 2027.** Most of this is already in the TestFlight beta. The rest is in progress.

- iPhone (including iPhone Duo), Mac and Apple Watch.
- Today, Upcoming, Inbox and projects.
- Quick Add that recognises dates, priorities, projects and repeat rules as you type.
- Repeating tasks.
- Reminders, including when you arrive at or leave a place.
- Teams: shared projects, assigning tasks and comments.
- A Today widget, a Control Center button, a Share extension and a Watch complication.
- Your calendar’s events in Today and Upcoming.
- Drag and drop for tasks, including sorting them by hand in your lists and in Today.
- Selecting several tasks at once on iPhone.
- Trash: look through deleted tasks and projects and restore them.
- A preview of a task’s notes in the list.
- Notes shown formatted (bold, lists, links, headings) in a task’s details.
- Profile pictures from your server for you and your team.
- A welcome that gets you connected to your server.

## Next

After version 1.

- An iPad app.
- A Focus timer and time tracking, using the time entries of your OpenTodo server. <!-- OpenTodo v0.6.0; gap analysis: "Advanced project and planning tools" -->
- Push notifications from your server while the app is closed. This needs the OpenTodo server’s Apple push relay to accept Dayline. <!-- OpenTodo v1.12.0; gap analysis: "End-to-end encryption, assistant, closed-app push" and "Per-device push categories and repeat/habit reminders" (v1.17.0) -->
- A full Apple Watch app with more lists, and complications that show your tasks.
- More options for repeating tasks, such as changing a single occurrence while offline. <!-- OpenTodo v0.19.0; gap analysis: "Repeating tasks and occurrence exceptions" -->
- A place to manage your saved places. <!-- OpenTodo v0.10.0; gap analysis: "Locations, saved places and arrival/departure"; also "Home Assistant zones as saved places" (v1.17.0) -->

### From the OpenTodo web app

Things the OpenTodo web app can do and Dayline can’t yet. Until then, they keep working in the web app next to Dayline.

- Quick Add that recognises everything the web app does, such as reminders and the person a task is for. <!-- OpenTodo v0.10.0, v1.17.0 and v1.18.0; gap analysis: "Quick Add with preview and an editable draft" and "Broader Quick Add grammar" -->
- Full editing of time reminders, with your account’s default reminder. <!-- OpenTodo v0.17.0; gap analysis: "Time reminders, account defaults and snooze" -->
- Archiving projects, moving a project under another one and merging labels. <!-- OpenTodo v0.1.0 and v0.2.0; gap analysis: "Project, section and label management" -->
- Replies, edits, mentions and reactions in comments, and one place for your notifications. <!-- OpenTodo v0.1.0; gap analysis: "Comments and team notifications" -->
- All workspaces together in Today and Upcoming. Needs OpenTodo 1.17 or later to follow the server’s setting. <!-- OpenTodo v1.17.0; gap analysis: "All workspaces in Today, Upcoming and Calendar" -->
- Sections in the Inbox. Needs OpenTodo 1.17 or later. <!-- OpenTodo v1.17.0; gap analysis: "Inbox sections" -->
- Completed tasks that stay in their place in a project. <!-- OpenTodo v1.18.0; gap analysis: "Completed rows in place, note previews, priority circles and combined activity" -->
- Your account’s display settings, such as 12 or 24-hour time and the style of the priority circles. Needs OpenTodo 1.18 or later. <!-- OpenTodo v1.18.0; gap analysis: "Account time format, settings regrouping and official mobile beta" and "Completed rows in place, note previews, priority circles and combined activity" -->

## Later

Ideas we’re exploring. Nothing here is decided.

- Ramble: say what’s on your mind and get proposed tasks to check before they’re saved.
- Near-live updates in shared projects.

### From the OpenTodo web app

Also in the OpenTodo web app today and not in Dayline. These are further out.

- Templates, reusable lists, a weekly review and statistics. <!-- OpenTodo v0.5.0, v0.6.0 and v0.21.0; gap analysis: "Templates, reusable lists, guided review, statistics" -->
- Saved views and filters. <!-- OpenTodo v0.1.0; gap analysis: "Inbox, Today, Upcoming, projects, labels, Completed, local search" -->
- Boards, dependencies between tasks and estimates. <!-- OpenTodo v0.1.0 and v0.5.0; gap analysis: "Advanced project and planning tools" -->
- Habits with streaks, objectives and custom fields. <!-- OpenTodo v0.6.0; gap analysis: "Advanced project and planning tools" and "Global custom fields and synced calendar colours" (v1.17.0) -->
- Goals with a pace tracker. Needs OpenTodo 1.18 or later. <!-- OpenTodo v1.18.0; gap analysis: "Goals and pace trackers" -->
- A calendar view with time blocking, calendar accounts connected through your server, and your tasks as a calendar feed. <!-- OpenTodo v0.1.0, v0.5.0 and v0.14.0; gap analysis: "Calendars and time blocking" and "Global custom fields and synced calendar colours" (v1.17.0) -->
- Editing rich notes that were written in the web app, standalone notes and attachments. <!-- OpenTodo v0.5.0 and v0.19.0; gap analysis: "Task notes opened on the web" -->
- The history of changes to a task, and an activity timeline. <!-- OpenTodo v0.1.0 and v1.18.0; gap analysis: "Trash, restore and per-entity history" and "Activity, public links and guest pages" -->
- Reading and editing end-to-end encrypted content. <!-- OpenTodo v0.1.0; gap analysis: "End-to-end encryption, assistant, closed-app push" -->
- The OpenTodo assistant. <!-- OpenTodo v0.3.0; gap analysis: "End-to-end encryption, assistant, closed-app push" -->
- Inviting people, managing members and sharing a project with its sub-projects. <!-- OpenTodo v0.1.0 and v1.17.0; gap analysis: "Shared projects, viewers, assignment and Assigned to me" and "Share and remove access across sub-projects" -->
- Creating workspaces and groups. <!-- OpenTodo v0.10.0; gap analysis: "Workspace switching" -->
- Public links to a project. <!-- OpenTodo v0.5.0; gap analysis: "Activity, public links and guest pages" -->
- Your email-to-task address in Settings. <!-- OpenTodo v0.1.0; gap analysis: "Email, shared URLs and voice capture" -->
- Billable work and invoice text. Needs OpenTodo 1.16 or later. <!-- OpenTodo v1.16.0; gap analysis: "Billable work and reusable invoice text" -->
- Service desk requests. Needs OpenTodo 1.17 or later. <!-- OpenTodo v1.17.0 and v1.18.0; gap analysis: "Service desks, request forms and public replies" -->
- Handing tasks to agent accounts. Needs OpenTodo 1.18 or later. <!-- OpenTodo v1.18.0; gap analysis: "Agent accounts and A2A delegation" -->
- Import and export, integrations and routines. Server administration stays in the web app. <!-- OpenTodo v0.1.0 and v0.20.0; gap analysis: "Integrations, import/export, automation and instance administration" -->

