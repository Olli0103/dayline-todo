<!-- keywords: not syncing, sync problem, stuck, missing tasks, refused change, error, retry, old data, failed -->

# Fix sync problems

When something isn't synced, Dayline shows a message above your list. Start with the status in the settings.

## Check the status

1. Open **Settings** › **Sync**.
2. Look at **Status** and **Last problem**.
3. Choose **Sync Now**.

| Status | What to do |
| --- | --- |
| **Offline** | Connect to the internet. Your changes are kept. |
| **Server unreachable** | Check whether OpenTodo opens in your browser. Dayline keeps trying. |
| **Waiting for sign-in** | [Sign in again](fix-sign-in.md). |
| **Not synced** | Choose **Retry Failed Changes**. |

## The server version is too old

Dayline checks the OpenTodo version again when you reconnect. If the server reports a version earlier than 1.6.0, your pending changes stay on this device. Ask the server owner to update OpenTodo, then choose **Retry** in the message or **Sync Now** in Settings.

## Name change not synced

If a project, section or label now has an encrypted name, Dayline keeps the name from the server. Choose **Show…**, then **Copy Name**. You can paste your change in the unlocked OpenTodo web app.

## The server refused a change

This can happen when your role in a shared project changed. Open the message to compare your change with the server's version. Copy anything you need, then choose **Keep Server's Version…**.

## A task is missing on one device

- Sync both devices, first the one where you made the change.
- Check that both use the same account and **Workspace**.
- Look in **Completed** and in the **Trash**.

## Changes arrive late

**Live updates** should say **Connected** while Dayline is open. If it doesn't, Dayline checks every 30 seconds instead. Some proxies in front of a server prevent live updates.

> [!IMPORTANT]
> Don't delete the app or sign out to fix a sync problem while changes are waiting. You would lose them.
