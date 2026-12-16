# iPad: keyboard, pointer and windows

The commands of Dayline on iPad, with the English and German menu wording. They are in the menu bar
and in the list that appears while you hold `⌘`. A command that needs a task acts on the open one and
is dimmed while no task is open or a sheet covers the window.

Source of truth for the menus: `App/iOS/Pad/PadCommands.swift`; strings: `App/macOS/Mac.xcstrings`,
shared with the Mac, and `App/iOS/Pad/Pad.xcstrings`.

## Menu commands

| Command (EN) | Befehl (DE) | Shortcut | What it does |
|---|---|---|---|
| New Task | Neue Aufgabe | ⌘N | Quick Add in the list on screen. |
| New Window | Neues Fenster | ⇧⌘N | Another window with its own list, search and undo history. |
| Find… | Suchen … | ⌘F | Opens Search with the cursor in its field. |
| Inbox, Today, Upcoming, Completed, Projects | Eingang, Heute, Demnächst, Erledigt, Projekte | ⌘1 to ⌘5 | Shows the list. |
| Close Task | Aufgabe schließen | ⌥⌘I | Closes the task beside its list. |
| Complete | Erledigen | ⌘↩ | Completes the open task, or marks it as not done. The next row opens. |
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
task, `Space` completes it, `Return` edits its title and `Delete` deletes it. While you type in a
field, these keys belong to the text.

## Windows

Touch and hold a task and choose **Open in New Window** to keep it beside another list or app. A
reminder you tap, a Spotlight result and a widget open in the window you used last.

A narrow window, such as in Slide Over, shows the tabs of the iPhone app and opens a task over its
list. Making the window wider brings back the sidebar with the same list and task.
