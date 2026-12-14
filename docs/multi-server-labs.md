# Multi-server test for Dayline 1.0

The Labs screen is a read-only task browser for internal testing. Use dedicated test accounts. Connecting runs the real sign-in and sync clients. Normal Dayline windows, widgets, Watch, reminders and shortcuts keep using the normal account.

## Offline walkthrough

1. Open the multi-server test in Labs and choose **Try two sample servers**. This mode needs no credentials or network.
2. Open **Launch** under Alpha, then under Beta. Both projects and their tasks have identical IDs. Check that the task title always contains the correct server name.
3. Switch Beta to **Team**. **Today** should show Alpha's Launch task and Beta's Plan task. **Inbox** still shows Alpha's personal inbox. The project list deliberately includes all active projects across workspaces.
4. Pin both Launch projects, move one above the other, hide one, then show hidden projects and restore it. Use the context menu if dragging is unavailable.
5. Create a view with an empty filter and add a project from each server via the context menu. A saved filter also includes matching projects. Check the source label when opening either row.

## Connected walkthrough on macOS and iOS

1. Choose **Change test mode**, then **Connect test servers**. Add two distinct OpenTodo origins with confirmed user IDs. Verify duplicate enrolment and a different user during renewal are rejected.
2. Refresh, change one workspace, close and reopen Labs. Check the saved selection and pins. Disconnect one server and check the other can still refresh. Expire one test token and renew only that account.
3. Put the app in the background, then resume. Check that polling and live updates pause and resume. Try opening a second Labs session in another window. Only one should run at once.
4. Remove one server and reopen Labs. Verify the other account and the everyday account are intact. Remove remaining test accounts before ending the test if their local data should be deleted.

Closing the screen stops its sessions. Locking Labs does not erase stored accounts. Labs uses a dedicated Keychain service and keeps its registry and databases in Application Support/OpenTodo/MultiServerLabs. Local sidebar preferences include saved names, filters and account-scoped references. Device backups may include preferences. Never paste tokens, invitations or private server data into a bug report.
