# iPad: keyboard, pointer and windows

The commands of Dayline on iPad, with the English and German menu wording. They are in the menu bar
and in the list that appears while you hold `⌘`. While a sheet covers the window, such as the When
picker, the actions of a row or a project's editor, every command but New Window is dimmed. A command
that needs a task acts on the open one and is dimmed while no task is open.

Source of truth for the menus: `App/iOS/Pad/PadCommands.swift`; strings: `App/macOS/Mac.xcstrings`,
shared with the Mac, and `App/iOS/Pad/Pad.xcstrings`.

## Menu commands

| Command (EN) | Befehl (DE) | Shortcut | What it does |
|---|---|---|---|
| New Task | Neue Aufgabe | ⌘N | Quick Add in the list on screen. |
| New Window | Neues Fenster | ⇧⌘N | Another window with its own list, search and undo history. |
| Find… | Suchen … | ⌘F | Opens Search with the cursor in its field. |
| Inbox, Today, Upcoming, Completed, Projects | Eingang, Heute, Demnächst, Erledigt, Projekte | ⌘1 to ⌘5 | Shows the list. |
| Close Task | Aufgabe schließen | ⌥⌘I | Closes the task beside its list. `Esc` in the list does the same. |
| Complete | Erledigen | ⌘D | Completes the open task, or marks it as not done. The next row opens. |
| Skip | Überspringen | – | Skips the current occurrence of a repeating task. |
| When… | Wann … | ⌘S | Opens the When picker. |
| Move to Project… | In Projekt verschieben … | ⇧⌘M | Opens the list of projects. |
| Priority 1 to 3, No Priority | Priorität 1 bis 3, Keine Priorität | ⌥⌘1 to ⌥⌘4 | Sets the priority. |
| Edit Title | Titel bearbeiten | – | Puts the cursor into the title. |
| Open in New Window | In neuem Fenster öffnen | – | Opens the task in a window of its own. |
| Delete | Löschen | ⌘⌫ | Deletes the task with its subtasks. In a text field it deletes text instead. |

Undo is `⌘Z`.

## In a list

In a wide window the open task is selected in its list. The arrow keys move to the next or previous
task, `Space` completes it, `Return` edits its title, `Delete` deletes it and `Esc` (`⌘.` on a keyboard
without an Esc key) closes it, as Close Task does. While you type in a field, these keys belong to the
text.

In the title, `Return` saves it and `Esc` (`⌘.` on a keyboard without an Esc key) puts back the saved
title. Either way the keyboard goes back to the list, and the arrow keys go on from the open task.

After a command such as Complete, the next row opens only if the list changes within a few seconds;
a list that changes later leaves the open task alone.

While you select several tasks, the list shows one bar, the selection's own. The Add Task bar comes
back after Done.

## In the sidebar

The arrow keys move through the sidebar's lists and stop on the Labels and Archived headings, which
leave the list on screen as it is. On a heading, `→` opens its group, `←` closes it, and `Space` or
`Return` opens or closes it. On Projects, `→` and `←` show and hide the projects.

## Windows

Touch and hold a task and choose **Open in New Window** to keep it beside another list or app. The
window is named after the task. A reminder you tap, a Spotlight result and a widget open in the window
you used last.

The task beside its list grows wider with larger text, as far as the window leaves room for the list.

A narrow window, such as in Slide Over, shows the tabs of the iPhone app and opens a task over its
list. Making the window wider brings back the sidebar with the same list and task, and a sheet that
was open, such as the task's When picker, stays open.
