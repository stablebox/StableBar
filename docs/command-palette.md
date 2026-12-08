# Command palette and contextual HUD

## Command palette

The command palette searches everything StableBar can do from the keyboard: the menus of the app in front, the menu bar's items, open windows, running apps, docked apps, quick toggles, sound actions, widget popups and [Autopilot](autopilot.md) reflexes. Type a few letters of what you want, in order, such as `exp pdf` for **File › Export › PDF…**. Matches at the start of a word count most. What you ran lately comes first before you type, and counts for more as you type, so it can come before a closer match. **↑** and **↓** (or **⌃N** and **⌃P**) move through the results, **Return** runs one, a click or press-and-slide scrub across rows runs one too, and **Escape** or a click elsewhere closes the palette. Drag it by its footer, or by the search row beside the field, to carry, snap to center or throw it across the screen: it opens there from then on, at the same place on any screen. Double-click either to spring it back home.

The palette is off until you turn it on in **Settings → Labs → Command palette**, or with `"enabled": true`. Once it's on, open it with the shortcut you set, a modifier key pressed twice, **Command Palette…** in the menu-bar icon's menu, `StableBar --palette` from the [command line](command-line.md), or the contextual HUD's palette button. The palette takes the keyboard without bringing StableBar to the front, so the app you were in keeps its menus, and it closes before running a command, which goes to that app. Opened from StableBar's own windows, such as Settings, it lists the menus of the app you were in before, and a menu item chosen there brings that app to the front.

Each app is listed once. With `dockedApps` on, a docked app is listed only as docked: choosing it slides it out, opening it first if it's closed, brings it to the front when it's out behind another app, and tucks it away when it's already in front. With both `apps` and `windows` on, an app with a single window is listed by its name, with the window's title and workspace beneath, and choosing it focuses that window; an app with several windows lists each of them too. Choosing an app unhides it and, like a click on its Dock icon, asks it to open a window when it has none. With [macOS Spaces](widgets.md#macos-spaces-workspaces), which can't focus a particular window, choosing an app always brings it forward this way.

```json
{ "commandPalette": { "enabled": true, "hotkey": "cmd+shift+space", "doublePress": "right cmd", "limit": 60,
                      "sources": ["menus", "menuBarItems", "windows", "apps", "dockedApps", "toggles", "audio", "popups", "reflexes", "stableBar"] } }
```

- `enabled` turns the palette on. Off, nothing opens it: there's no shortcut, no menu item and no HUD button, `StableBar --palette` fails, and the clipboard history keeps nothing. When it's omitted, setting `hotkey` or `doublePress` turns the palette on.
- `hotkey` is modifiers and a key joined with `+`, such as `cmd+shift+space` or `ctrl+opt+p`, or written as symbols, such as `⌥⌘K`. A key other than F1 to F12 needs `cmd`, `ctrl` or `opt`. macOS needs no permission for it; a shortcut another app already holds isn't registered.
- `doublePress` opens the palette when a modifier key is pressed twice in quick succession on its own: `cmd`, `opt`, `ctrl`, `shift` or `fn`, with `left` or `right` before any but `fn` for one side, such as `right cmd`. It counts once the second press lets go, and another key, modifier or click in between doesn't count, so shortcuts such as ⌘C then ⌘V never open it. It works alongside `hotkey` and needs **Accessibility** access, since macOS shows other apps' keys only to an app that has it.
- `sources` chooses where commands come from, all of them when omitted. `menus` and `menuBarItems` need **Accessibility** access, as [App menus](widgets.md#app-menus) do; `windows` lists the windows of a connected [workspace manager](widgets.md#workspace-managers); `audio` mutes the app in front, ducks other sounds and replays the last seconds kept by [rewind](widgets.md#sound-boost-leveling-ducking-and-rewind); `toggles` turns the [Quick toggles](widgets.md#quick-toggles) on and off and runs their tools, except Empty Trash.
- `limit` is the most results the palette lists, 5 to 500.

Turn the palette on and set its shortcut, double press and limit in **Settings → Labs → Command palette**. Click the shortcut field and press the keys to record one; **Escape** stops recording and **Delete** removes the shortcut.

### Answers

Type a sum, a conversion, a number in another base or a color, and the palette works it out as you type, listing the answer above the commands. **Return** or a click copies it, and **⌘Return** pastes it into the app you were in, as the clipboard history does: that needs **Accessibility** access, and without it the answer is only copied. A number alone, such as `42`, stays a search.

- **Math**: `+`, `-`, `*` or `×`, `/` or `÷`, `^` for powers, `%` for the remainder, parentheses, and `2(3 + 4)` or `2pi` for products. Numbers can have decimals, an exponent such as `1.5e3`, and `_` or spaces between groups of three digits, such as `1 000 000`. It knows `pi` or `π`, `e`, and `sqrt`, `abs`, `round`, `floor`, `ceil`, `sin`, `cos` and `tan` in radians, `ln`, `log` in base 10 and `exp`. A percentage works as you'd say it: `15% of 240` is 36, and `240 + 15%` is 276. `ans` is the last answer you copied or pasted, kept until StableBar quits. Dividing by zero, or a result too large to show, gives no answer.
- **Units**: an amount, a unit, then `in`, `to` or `->` and another unit of the same kind, such as `5 km in mi`, `72f to c`, `72 °F to °C`, `3 cups in ml`, `100 lb in kg`, `90 min in h`, `60 mph in km/h` or `2 GB in MiB`. It converts length, mass, temperature, volume (US cups, pints and gallons), speed, time and digital storage, with SI prefixes such as `MB` and binary ones such as `MiB`, and `bit` or `Mb` for bits. `m` is meters, or minutes beside another unit of time.
- **Bases**: `0xff`, `0b1010` or `0o755` shows the number in decimal with its other bases below, and `255 in hex`, `bin`, `oct` or `dec` converts a whole number, up to 64 bits.
- **Colors**: `#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb(255, 136, 0)` or `hsl(32, 100%, 50%)` shows the color as a swatch with its hex, RGB, HSL and OKLCH notations; add `in hex`, `in rgb`, `in hsl` or `in oklch` to choose the one copied.

Type a keyboard shortcut to find the command it runs: `⌘⇧K`, `cmd shift k`, `cmd+shift+k` or `opt+cmd+e`, in any order, lists the commands with that shortcut first, and so does a function key on its own, such as `f5`. `cmd enter` finds both ⌘↩ and ⌘⌤, keypad Enter. A modifier's or a key's name on its own, such as `command`, `shift` or `enter`, is still a search, so `enter` finds **Enter Full Screen**.

### Clipboard history

The palette can keep the text and images you copy and paste them again. Open the history with its own shortcut or double press, **Clipboard History** in the palette, or `StableBar --palette --clipboard`. The newest copy comes first, an image with a thumbnail and its size; type words found anywhere in a copy to narrow the list, or `image` for the images, and **Return** or a click pastes the copy into the app you were in. Pasting presses ⌘V for you, which needs **Accessibility** access; without it the copy is put on the clipboard for you to paste. **Clear Clipboard History** forgets every copy.

```json
{ "commandPalette": { "clipboard": { "enabled": true, "hotkey": "cmd+shift+v", "doublePress": "right opt",
                                     "limit": 50, "hours": 24, "ignoreApps": ["com.tinyspeck.slackmacgap"] } } }
```

- `enabled` turns the history on; it's off when omitted.
- `hotkey` and `doublePress` open the history, written as the palette's own are. A double press of a key the palette's own `doublePress` already takes opens the palette only, and Settings says so.
- `limit` is the most copies it keeps, 5 to 500, and `hours` how long it keeps each, 1 to 168.
- `ignoreApps` lists the bundle identifiers of apps whose copies it leaves out.

The history keeps text and images, in memory: quitting StableBar, locking the screen or putting the Mac to sleep forgets it, and nothing is written to disk. An image, such as a screenshot or a browser's **Copy Image**, is kept as it was copied, up to 50 MB and 64 megapixels, and the oldest images go once they take 256 MB together. A copy with text beside its image, such as cells from a spreadsheet, is kept as text, and a file copied in Finder as its name. It leaves out what you copy from a password manager, such as Passwords, 1Password, Bitwarden or KeePassXC, what an app marks as secret or one-time, and what you copy while macOS's secure input is on, such as while you type a password. A terminal with **Secure Keyboard Entry** turned on keeps secure input on, so its copies aren't kept either. macOS doesn't say which app made a copy, so the history checks twice a second and counts every app in front in between: a copy is left out when any of them is an app it leaves out, and shows no app's name when there were several. For the same reason, what's on the clipboard when the history starts isn't kept. While you've told [Autopilot](autopilot.md) that your screen is shared, such as with `StableBar --sharing on`, the history shows nothing, even when it's already open, and the palette doesn't say how many copies it holds or offer to clear them.

On macOS 15.4 and later, macOS can ask before an app reads what another app copied; earlier versions don't ask. Until StableBar has a setting in **System Settings → Privacy & Security → Paste from Other Apps**, macOS may ask once, as the history first reads a copy. While that setting asks every time or denies StableBar, the history reads nothing and keeps no new copies; those it already kept stay until you clear them, they expire or it forgets them as above. StableBar tells you once, and Settings and the history show a button that opens that pane, where you choose **Always Allow** for StableBar. Once you do, the history keeps what's on the clipboard and what you copy next.

Once the palette is on, turn the history on and set its shortcut, double press, limits and ignored apps in **Settings → Labs → Command palette**.

## Contextual HUD

The **Contextual HUD** widget shows a strip of buttons for the app in front, once it has stayed in front a moment, and takes no room on the bar for other apps. Three strips come built in:

| Preset | Apps | Buttons |
| --- | --- | --- |
| `call` | Zoom, Teams, FaceTime, Slack, Discord and Webex | Microphone and camera in use, the microphone's level, mute the microphone, the camera mirror, the meeting's countdown, replay the last 15 seconds |
| `browser` | Safari and Safari Technology Preview, Chrome and Chrome Canary, Firefox, Edge, Arc, Dia, Brave, Opera, Vivaldi, Zen, Orion, Chromium and Ardia | Mute the browser, step its volume, step its boost, copy a clean link, Picture in Picture |
| `editor` | VS Code, Xcode, Zed, Cursor, Sublime Text, JetBrains IDEs, terminals such as Terminal, iTerm2, Ghostty, Warp, WezTerm, kitty and Alacritty, and other developer tools | The project's branch and changed files, its CI, open the command palette while it's on, tuck the docked apps away |

Your own rules come first. Each matches apps by bundle ID, with `*` at the end for any that begins so, or by the App Store category the app declares, such as `developer-tools`, and lists its buttons:

```json
{ "contextualHUD": { "presets": ["call", "browser"], "settle": 0.3,
    "rules": [{ "id": "figma", "apps": ["com.figma.Desktop"],
                "items": ["appMute", { "title": "Export", "symbol": "square.and.arrow.up", "menu": "File › Export…" },
                          { "title": "Sync", "symbol": "arrow.triangle.2.circlepath", "command": "~/bin/sync-designs" }] }] },
  "widgets": [{ "id": "hud", "type": "contextualHUD", "position": "right" }] }
```

- A button StableBar knows is named: `privacy`, `onAir`, `micLevel`, `micMute`, `cameraMirror`, `meeting`, `replay`, `appMute`, `appVolume`, `appBoost`, `cleanURL`, `pip`, `duck`, `git`, `ci`, `palette` or `tuckDocked`. `appVolume` steps the app's volume through 100%, 75%, 50% and 25%, and `appBoost` its boost through 100%, 150%, 200% and 300%. A value within a point of a step goes on to the next one, and a value between two steps to the later one. Both need **System Audio Recording**, as the [mixer](widgets.md#sound-boost-leveling-ducking-and-rewind) does.
- `git` shows the branch of the project in the front window and a dot with the number of files changed, staged or not, including new ones but not changes inside submodules; click it to copy the branch. A branch whose name has characters a shell would act on, such as `$` or `;`, isn't copied, so pasting it in a terminal can't run anything. The project is the folder of the file or folder the window names, as editors such as VS Code and Xcode and terminals such as Terminal and Ghostty do, or a path in the window's title, such as `~/code/app`; it follows tabs and `cd` every few seconds. It reads the front window through **Accessibility** access, and hides without it or outside a git repository. It runs your `git`, and stays hidden rather than offer to install the developer tools when there's none. Since any folder a window shows can be read, such as a project just downloaded, git runs without the repository's file monitor, and the button stays hidden for a repository whose own `.git/config` names a filter command, which `git status` would run, or a command for Git LFS in an `lfs.extension` or `lfs.customtransfer` setting. Git LFS's own `git-lfs clean -- %f`, `git-lfs smudge -- %f` and `git-lfs filter-process` filters are fine there, and anything in your own git config is.
- `ci` shows whether the GitHub Actions runs on the project's current commit pass, fail or still run, for a project whose `origin` remote is on GitHub, through the [GitHub CLI](https://cli.github.com) `gh`, signed in. It asks once a minute, or every 15 seconds while a run is going, and hides for a commit without runs, such as one not pushed yet. Click it to open the run it shows: the one running or failing, or one that passed.
- `cleanURL` copies the front tab's address without its tracking parameters, such as `utm_source`, `fbclid` or `gclid`, and `pip` puts the page's playing video, or its largest, in Picture in Picture, or takes it out. `cleanURL` asks the browser through AppleScript, which macOS asks once per browser to allow, in **Privacy & Security → Automation**; Firefox and Zen have no AppleScript. `pip` presses the browser's own Picture in Picture menu item when it has one that's enabled, which needs **Accessibility** access, and otherwise runs a line of JavaScript in the page through AppleScript, which needs Automation too and **Allow JavaScript from Apple Events** in Safari's Develop menu or in a Chromium browser's **View → Developer** menu. A page can still refuse Picture in Picture without a click in it.
- `micLevel` shows the microphone's level as five bars while another app records from it, such as during a call, and hides otherwise; it needs **Microphone** access, which macOS asks for the first time, and macOS 14.2 or later. StableBar listens only while the other app does, records nothing, and doesn't count itself among the apps using the microphone.
- `meeting` shows the time to the next meeting within the hour, or left in the one going on, such as `in 5m` or `12m left`, from the calendars the bar's calendar widgets read through their [provider](providers.md#calendar), or all of them without one, and hides when there's none or without Calendars access, which a calendar widget asks for when it's added. Click it to join a meeting that has a Zoom, Google Meet or Teams link.
- A button of your own has a `title`, an optional SF Symbol `symbol`, and either a `command`, which runs with `HUD_APP` set to the app's bundle ID, or a `menu`, the path of a menu item of the app in front, written with `›` or `>`, which needs **Accessibility** access.
- `presets` chooses the built-in strips, all three when omitted, and `settle` is how many seconds an app stays in front before its strip shows, 0 to 5.

`StableBar --hud RULE` shows a rule's strip whatever app is in front, `--hud --clear` goes back to the rules, and `--hud --dismiss` hides the strip until another app comes to the front. The strip shows only on a bar with a Contextual HUD widget. [Autopilot](autopilot.md) shows its own strip the same way during a call. Choose the presets and the settle delay in **Settings → Labs → Contextual HUD**.
