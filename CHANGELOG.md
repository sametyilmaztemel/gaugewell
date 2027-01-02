# Changes

## 1.4.0
- The chart can show a limit over time: pick one above it to see the highest share used on each day, in red where it was used up. The history starts with this version. On macOS, readings that the Claude app has noted are added.

## 1.3.0
- A notification and a dot on the icon say once that a newer version is out. A click on the notification opens the panel, on Windows while it is on the screen.
- Settings has a new switch, off at first: "Install them by itself while this panel is closed". Gaugewell then updates in the background and tells you afterwards. Where an update needs a password, as with the Linux `.deb`, it always asks.

## 1.2.2
- macOS: the app is signed with an Apple certificate and notarized, so it opens without a detour through System Settings. macOS may ask once more for access to saved API keys: choose "Always Allow".

## 1.2.1
- Server: a lead that works with a Claude account instead of an API key is shown as "Lead", with its email and limits. Its tokens count with the other accounts on the server, and the API cost stops growing.

## 1.2.0
- Gaugewell for Linux, as a `.deb` for Ubuntu and Debian and as an AppImage for others. Both update themselves. The panel is a normal window there, and the tray menu shows the main numbers.
- On Linux, tools installed with npm, nvm, Volta or Bun are found.

## 1.1.0
- One app for Windows and macOS, from the same code. On macOS it takes the place of version 1.0.0 and can update itself from now on. It starts its own history from the records that are still on the Mac.
- macOS: the total in the menu bar, and Claude Desktop profiles: open, close and update them, and add new ones.
- Worker accounts and API use on an SSH host can be part of the total, with the cost and the balance left.
- An account without a known email can be named by its email. Names, hidden accounts and known emails follow an account when it changes.
- On macOS only tools with their vendor's signature are run.

## 0.2.1
- A limit that is on the way to run out early is a clear orange in light mode too. It was a dark brown.

## 0.2.0
- Gaugewell looks for a newer version once a day and installs it when you press Update. Settings has "Check for updates", and a switch for the daily look.
- After an update the panel opens once and says which version runs.

## 0.1.0
- First trial version for Windows.
