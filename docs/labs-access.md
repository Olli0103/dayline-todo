# Labs in Dayline

Labs holds internal experiments. It exists in **Debug builds only**, the ones you run from Xcode. TestFlight and App Store builds contain no Labs code, strings or help.

On iPhone or Mac, open Settings → About and tap or click **Version** five times quickly. Turn on **Multi-Server Lab** and choose **Open Multi-Server Lab**. See the [test walkthrough](multi-server-labs.md).

The section and switch remember their state on this device. **Hide Labs** closes the lab, turns off the experiment and hides the section. Test accounts and sidebar preferences remain available when you reveal Labs again. The gesture grants no server credentials. Connecting a server still requires normal sign-in.

## Guides

| English | Deutsch |
| --- | --- |
| [What Labs is](labs/en/labs.md) | [Was Labs ist](labs/de/labs.md) |
| [Several servers in Labs](labs/en/labs-servers.md) | [Mehrere Server in Labs](labs/de/labs-servers.md) |

They are not part of Dayline Help in the app.

## How Labs stays out of Release builds

- `project.yml` excludes `App/Shared/Labs` and `App/Shared/LabsAccess` from the Release configuration (`EXCLUDED_SOURCE_FILE_NAMES`), String Catalogs included.
- `LabSidebarModel.swift` and `AccountCoordinator.swift` in OpenTodoFeatures, and the two uses in Settings › About, are inside `#if DEBUG`. Code that uses Labs elsewhere doesn't compile in Release.
- `scripts/release/verify_archive.py` fails an archive with a trace of Labs.

## Devices that used Labs in an earlier TestFlight build

Earlier builds had the gesture too. Updating removes the screen but not what Labs stored: its own Keychain items, `Application Support/OpenTodo/MultiServerLabs` and a few preferences. The current build never reads them. Remove test servers with **Remove from Labs** before updating, or revoke their API tokens on the server.
