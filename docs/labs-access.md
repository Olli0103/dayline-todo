# Labs access

Labs are experimental features for testers the owner invites, hidden in Settings › About on iPhone and Mac. The first one is the Multi-Server Lab.

There is no shared password. Each installation shows its own **request code**; the owner signs an **unlock code** for exactly that request code, offline; the app checks the signature on the device with the owner's public key. An unlock code works on one installation only and ends at its expiry.

A build made from a clean clone has no public key and therefore no Labs: nothing is shown, nothing reacts to taps and nothing is stored.

## How it works

| Piece | Where | What it is |
| --- | --- | --- |
| Signing key | The owner's Mac, outside every checkout: `~/Library/Application Support/DaylineLabs/labs-signing-key.pem` | ECDSA P-256 private key. Never in the repository, never in a build |
| Public key | `Config/Labs.xcconfig` (git-ignored) → Info.plist key `DaylineLabsPublicKey` | 33 bytes, 66 hexadecimal digits. Not a secret, but only builds that have it have Labs |
| Request code | Made on the device at the first reveal, kept in the app's preferences | 10 random bytes, shown as `ABCD-EFGH-IJKL-MNOP` |
| Unlock code | Made by `scripts/labs/labs-sign issue`, sent to the tester | Expiry, granted features and the signature over them and the request code: 112 characters |

The app re-checks the stored unlock code at every launch, whenever it comes to the front, at the expiry and before the lab opens. It locks when the code is malformed, signed with another key, made for another request code or expired. Setting the device's clock back does not revive an expired code: the app remembers the latest time it has seen.

Code: [`App/Shared/LabsAccess`](../App/Shared/LabsAccess) (format and signature check in `LabsUnlockCode.swift`, state in `LabsAccessGate.swift`, the Settings section in `LabsAccessSection.swift`, texts in `LabsAccess.xcstrings`). Tests: [`Tests/OpenTodoTests/LabsAccessTests.swift`](../Tests/OpenTodoTests/LabsAccessTests.swift).

## Set up, once (owner)

Needs a Mac with Xcode. All commands run from the repository root. The tool uses no network.

1. **Make the signing key.**

   ```sh
   scripts/labs/labs-sign keygen
   ```

   It writes `~/Library/Application Support/DaylineLabs/labs-signing-key.pem` (mode 600, folder 700), refuses to overwrite an existing key and refuses any path inside a git checkout. It prints the line for step 2. To keep the key elsewhere (an encrypted volume, for example), pass `--key <path>` to every command or set `DAYLINE_LABS_SIGNING_KEY`.

2. **Give builds the public key.** Create `Config/Labs.xcconfig` with the printed line and nothing else:

   ```
   DAYLINE_LABS_PUBLIC_KEY = 03…   (66 hexadecimal digits)
   ```

   `scripts/labs/labs-sign public-key` prints the line again at any time. The file is git-ignored; `Config/Base.xcconfig` includes it when it exists, for Debug and Release alike.

3. **Build.** Every build from this checkout now has Labs, including archives from `scripts/release/archive.sh`. Check a built app:

   ```sh
   /usr/libexec/PlistBuddy -c 'Print :DaylineLabsPublicKey' <path to>/OpenTodo.app/Contents/Info.plist   # Mac
   /usr/libexec/PlistBuddy -c 'Print :DaylineLabsPublicKey' <path to>/OpenTodo.app/Info.plist            # iPhone
   ```

   An empty value means the build has no Labs.

4. **Back up the signing key offline.** Whoever has it can unlock every build made with its public key. Without it, no new unlock codes can be made for those builds.

Xcode Cloud archives do not have `Config/Labs.xcconfig`, so they have no Labs. To change that, `ci_scripts/ci_pre_xcodebuild.sh` would have to write `DAYLINE_LABS_PUBLIC_KEY` into `Config/XcodeCloud.xcconfig` from a workflow variable; that is not done.

## Invite a tester

1. The tester opens Settings › About and taps the **Version** row five times quickly. A Labs section appears with the request code and Copy Request Code. They send you the request code.
2. Sign an unlock code for it:

   ```sh
   scripts/labs/labs-sign issue --challenge ABCD-EFGH-IJKL-MNOP             # 30 days
   scripts/labs/labs-sign issue --challenge ABCD-EFGH-IJKL-MNOP --days 7
   scripts/labs/labs-sign issue --challenge ABCD-EFGH-IJKL-MNOP --expires 2027-01-31   # end of that day, your time zone
   scripts/labs/labs-sign issue --challenge ABCD-EFGH-IJKL-MNOP | pbcopy
   ```

   The unlock code is the only thing on standard output; the request code and expiry it was made for go to standard error. At most 366 days.
3. Send the unlock code to the tester. They paste it into **Unlock code** and choose **Unlock**. Case, spaces, line breaks and dashes do not matter.
4. The section now shows until when the access lasts, the **Multi-Server Lab** switch (off at first) and, once it is on, **Open Multi-Server Lab**.

To check a code as the app would: `scripts/labs/labs-sign verify --challenge <request code> --code <unlock code>`.

See [the multi-server walkthrough](multi-server-labs.md) for the sample and connected test cases.

## Ending access

- **The tester locks.** Lock Labs in the section forgets the unlock code and the switch, closes the lab and hides the section. The same unlock code works again until its expiry.
- **Expiry.** At the expiry the lab closes and the section shows that access has expired, with the request code for a new unlock code.
- **Deleting the app** makes a new request code on the next install; an old unlock code no longer fits.
- **You cannot withdraw a single unlock code before its expiry.** Issue short codes to people you may want to cut off. To end everyone's access, make a new signing key (move the old file away, `keygen` again), update `Config/Labs.xcconfig` and ship a build: every earlier unlock code fails on it.

## What it does not protect against

The check runs on the tester's device, in an app they control. It keeps Labs away from everyone without an unlock code, and it gives no one a secret they could pass on to another installation. It does not stop someone who modifies the app's binary. Nothing a lab feature can reach should be dangerous on its own.

## For code that adds a lab feature

- Ask `LabsAccessGate.shared` (main actor, `@Observable`). `isMultiServerLabAvailable` is true only while Labs is unlocked, the code grants the feature and the tester's switch is on. Check it before doing lab work, not only before showing a view: it turns false at expiry and on Lock Labs.
- Settings presents `MultiServerLabView()` (`App/Shared/Labs/MultiServerLabView.swift`) as a sheet from the Labs section. The gate names one presenter at a time (`multiServerLabPresenter`), so there is one lab window; it closes on expiry, on Lock Labs and when the switch goes off. On the Mac the sheet adds a Done button below the view.
- A new feature gets a bit in `LabsFeatures`, a switch in `LabsAccessSection` and its strings, English and German, in `LabsAccess.xcstrings`. `labs-sign issue` grants `LabsFeatures.all`.
- The signing tool compiles `App/Shared/LabsAccess/LabsUnlockCode.swift` itself, so the tool and the app share one format. That file imports only Foundation and CryptoKit, and it verifies only.

## Tests

```sh
scripts/ci/xcodebuild.sh test -scheme OpenTodo -destination "platform=macOS,arch=$(uname -m)" -only-testing:OpenTodoTests/LabsUnlockCodeTests -only-testing:OpenTodoTests/LabsAccessGateTests
python3 -m unittest discover -s scripts/labs -p 'test_*.py'    # the signing tool; macOS only
```

Every key in the tests is made for one test and thrown away. The one fixed vector in `LabsAccessTests.swift` came from a key that was deleted after signing it.
