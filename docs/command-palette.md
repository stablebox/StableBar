# Command palette and contextual HUD

## Command palette

The command palette searches everything StableBar can do from the keyboard: the menus of the app in front, the menu bar's items, open windows, running and installed apps, docked apps, quick toggles, sound actions, widget popups, [Autopilot](autopilot.md) reflexes, [files](#files), [system commands and window arrangements](#system-and-windows), [coding agents](#coding-agents), and [your own commands](#your-own-commands) and [snippets](#snippets). Results are grouped into **Apps & Windows** and **Commands**, ordered by whichever group holds the best match, then **Files**, then **Use “…” with**, which offers what you typed to the commands that take it, such as **Search Google**; the card sizes itself to what's shown. With nothing typed, the palette lists your [favorites](#favorites-aliases-and-hotkeys), then under **Suggestions** the commands you run often and lately; until you have either, it lists everything. A world clock strip under the search field shows the time here and in a few other places; click any place to copy its time. The strip also shows the meeting going on, or the next one within the hour, with **Join** when it has a Zoom, Google Meet or Teams link; it reads the same calendars as the contextual HUD's [`meeting`](#contextual-hud) button and needs Calendars access too.

Type a few letters of what you want, in order, such as `exp pdf` for **File › Export › PDF…**; case and accents don't matter, so `reglages` finds **Réglages**. Matches at the start of a word count most. What you run often and lately is suggested before you type, and counts for more as you type, so it can come before a closer match; a run counts for less as it ages, and switching to a window or an agent's session, or a run from **Use “…” with**, doesn't count. Type `:` and a word, such as `:thumbs` or `:flag swi`, to find an emoji by its English name, or a flag by its country; **Return** pastes it, which needs **Accessibility** access, and without it the emoji is only copied.

**↑** and **↓** (or **⌃N** and **⌃P**) move through the results, **Page Up** and **Page Down** a page at a time, and **Home** and **End** (or **⌘↑** and **⌘↓**) to the first and last; **Return** runs one, as the footer says: it switches to an app or a window, opens one, flips a switch in place without closing the palette, or runs a command. A command that needs text first, such as **Resize…**, shows its name in the search field when you press **Return** or **Tab** on it, and the field says what to type; type it and press **Return**. **Escape**, or **Delete** in the empty field, goes back. A switch whose change fails snaps back and says why on its row (or in a notification once the palette has closed). **⌘K** lists more [actions](#actions) for the selected row. The selection moves at once and follows the pointer: moving the pointer over a row selects it, but a row that scrolls under a resting pointer doesn't. A click or press-and-slide scrub across rows runs one too, and **Escape** or a click elsewhere closes the palette; in the [clipboard history](#clipboard-history) opened from the search, **Escape** goes back to the search. Opened again within a minute of closing, or the time `keepSearch` sets, the palette shows your last search, selected: **Return** runs its first result, and typing replaces it. Drag it by its footer, or by the search row beside the field, to carry, snap to center or throw it across the screen: it opens there from then on, at the same place on any screen. Double-click either to spring it back home. The palette wears your theme as the bar's popups do: their background, border, corner radius and typeface from `popupDefaults` and `defaults`, the theme's accent for the selection, glass when `bar.glass` covers popups, and `bar.appearance` when it sets light or dark.

The palette is off until you turn it on in **Settings → Labs → Command palette**, or with `"enabled": true`. Once it's on, open it with the shortcut you set, a modifier key pressed twice, **Command Palette…** in the menu-bar icon's menu, `StableBar --palette` from the [command line](command-line.md), or the contextual HUD's palette button. The palette takes the keyboard without bringing StableBar to the front, so the app you were in keeps its menus, and it closes before running a command, which goes to that app. Opened from StableBar's own windows, such as Settings, it lists the menus of the app you were in before, and a menu item chosen there brings that app to the front.

Each app is listed once. With `dockedApps` on, a docked app is listed only as docked: choosing it slides it out, opening it first if it's closed, brings it to the front when it's out behind another app, and tucks it away when it's already in front. With both `apps` and `windows` on, an app with a single window is listed by its name, with the window's title and workspace beneath, and choosing it focuses that window; an app with several windows lists each of them too. Choosing an app unhides it and, like a click on its Dock icon, asks it to open a window when it has none. With [macOS Spaces](widgets.md#macos-spaces-workspaces), which can't focus a particular window, choosing an app always brings it forward this way.

With `apps` on, the palette also finds the apps that aren't running, in **/Applications**, **~/Applications**, **/System/Applications** and **/System/Library/CoreServices/Applications**, and one folder down, such as in **Utilities**, and Safari, which macOS keeps in a folder of its own. They're listed once you type, by the name Finder shows or by the app's other names, such as its English name, and choosing one opens it; when it can't open, a message says why. What you opened lately comes first before you type, whether it's running or not. An app added or removed shows the next time the palette opens, without restarting StableBar. Apps that run only in the background, such as helpers, aren't listed.

StableBar's own commands open Settings, reload the configuration, edit the bar, hide or show the bar, open the shelf or paste onto it, open the clipboard history or the [floating notes](#floating-notes), and quit StableBar; **Quit StableBar** is listed only once you type, so **Return** on an empty search never quits.

What's on the [shelf](drop-zone.md#shelf) is listed under **Shelf** once you type part of its name, or `shelf` for all of it: **Return** opens a file or a link and copies text, and **⌘K** lists a few [actions](#actions), with **Show on Shelf** for the rest. While the shelf is masked, such as during a screen share, the palette lists nothing of it.

```json
{ "commandPalette": { "enabled": true, "hotkey": "cmd+shift+space", "doublePress": "right cmd", "limit": 60,
                      "sources": ["menus", "menuBarItems", "windows", "apps", "dockedApps", "toggles", "audio", "popups", "reflexes",
                                  "stableBar", "files", "system", "agents"],
                      "suggestions": 8, "keepSearch": 60, "webSearch": "duckduckgo" } }
```

- `enabled` turns the palette on. Off, nothing opens it: there's no shortcut, no menu item and no HUD button, `StableBar --palette` fails, and the clipboard history keeps nothing. When it's omitted, setting `hotkey` or `doublePress` turns the palette on.
- `hotkey` is modifiers and a key joined with `+`, such as `cmd+shift+space` or `ctrl+opt+p`, or written as symbols, such as `⌥⌘K`. A key other than F1 to F12 needs `cmd`, `ctrl` or `opt`. macOS needs no permission for it; a shortcut another app already holds isn't registered.
- `doublePress` opens the palette when a modifier key is pressed twice in quick succession on its own: `cmd`, `opt`, `ctrl`, `shift` or `fn`, with `left` or `right` before any but `fn` for one side, such as `right cmd`. It counts once the second press lets go, and another key, modifier or click in between doesn't count, so shortcuts such as ⌘C then ⌘V never open it. It works alongside `hotkey` and needs **Accessibility** access, since macOS shows other apps' keys only to an app that has it.
- `sources` chooses where commands come from, all of them when omitted. `menus` and `menuBarItems` need **Accessibility** access, as [App menus](widgets.md#app-menus) do; `windows` lists the windows of a connected [workspace manager](widgets.md#workspace-managers); `audio` mutes the app in front, ducks other sounds and replays the last seconds kept by [rewind](widgets.md#sound-boost-leveling-ducking-and-rewind); `toggles` turns the [Quick toggles](widgets.md#quick-toggles) on and off and runs their tools, except Empty Trash; `files`, `system` and `agents` add [files](#files), [system commands and window arrangements](#system-and-windows) and [coding agents](#coding-agents). A list leaves out the sources it doesn't name, including those added in later versions. Your own `commands` and `snippets` are listed whatever `sources` says.
- `limit` is the most results the palette lists, 5 to 500.
- `suggestions` is how many of the commands you run often and lately are listed before you type, after your favorites, 0 to 20; 8 when omitted.
- `keepSearch` is how many seconds after closing the palette still opens on your last search, 0 to 600; 60 when omitted, and 0 always opens it empty.
- `webSearch` is the search offered under **Use “…” with** while none of [your own commands](#your-own-commands) is a fallback: `google`, `duckduckgo`, `bing`, `brave`, `kagi`, `ecosia`, or `none` for no web search; `google` when omitted.

Turn the palette on and set its shortcut, double press, limit, sources, suggestions, how long it keeps your last search, its web search and **Expand snippets** in **Settings → Labs → Command palette**. Click the shortcut field and press the keys to record one; **Escape** stops recording and **Delete** removes the shortcut.

### Answers

Type a sum, a conversion, a time somewhere else, a date, a number in another base or a color, and the palette works it out as you type, pinning a large answer card above the commands. **Return** or a click copies it, and **⌘Return** pastes it into the app you were in, as the clipboard history does: that needs **Accessibility** access, and without it the answer is only copied. When an answer offers several notations — other bases or hex, RGB, HSL and OKLCH for a color — each appears as a chip with its value: **Tab** and **⇧Tab** (or **⌥←** and **⌥→**) cycle them while the answer is selected, and clicking any chip copies it directly. A number alone, such as `42`, stays a search. Type `=` alone to list the answers you copied or pasted lately, up to 20, the latest first, kept until StableBar quits; **Return** copies one and **⌘Return** pastes it.

- **Math**: `+`, `-`, `*` or `×`, `/` or `÷`, `^` for powers, `%` for the remainder, parentheses, and `2(3 + 4)` or `2pi` for products. Numbers can have decimals, an exponent such as `1.5e3`, and `_` or spaces between groups of three digits, such as `1 000 000`. It knows `pi` or `π`, `e`, and `sqrt`, `abs`, `round`, `floor`, `ceil`, `sin`, `cos` and `tan` in radians, `ln`, `log` in base 10 and `exp`. A percentage works as you'd say it: `15% of 240` is 36, `240 + 15%` is 276, `20% off 80` is 64, `15 as % of 60` or `15 is what % of 60` is 25%, and `64.50 + 18% tip` is 76.11. `ans` is the last answer you copied or pasted, kept until StableBar quits. Dividing by zero, or a result too large to show, gives no answer.
- **Units**: an amount, a unit, then `in`, `to` or `->` and another unit of the same kind, such as `5 km in mi`, `72f to c`, `72 °F to °C`, `3 cups in ml`, `100 lb in kg`, `90 min in h`, `60 mph in km/h` or `2 GB in MiB`. It converts length, mass, temperature, volume (US cups, pints and gallons), speed, time and digital storage, with SI prefixes such as `MB` and binary ones such as `MiB`, and `bit` or `Mb` for bits. `m` is meters, or minutes beside another unit of time.
- **Currencies**: `100 usd in chf`, `$100 to €`, `100 dollars in euros`, `Fr. 40 in pounds` or `1 btc in usd` converts money at current exchange rates. A currency is its code, a symbol (`$` for US dollars, `€`, `£`, `¥` for yen, `₿` or `fr.`) or a name: dollars, euros, pounds, yen, francs, yuan, rupees, bitcoin or ether. It knows the crypto currencies BTC, ETH, SOL, DOGE, USDC and USDT. The palette fetches the rates from Coinbase's `api.coinbase.com` only once you type a conversion, sends nothing of what you typed, and keeps them for an hour while StableBar runs. When it can't fetch them, such as offline, a message says so, and rates it fetched before still apply.
- **Times**: `3pm tokyo in zurich`, `15:30 new york to london` or `9am pst in cet` converts a time from one place to another, and `5pm in tokyo` from where you are; `time in tokyo`, `tokyo time` or `now in sf` tells the time there now. A time needs minutes or `am` or `pm`. A place is a city with its own time zone, such as Zurich or São Paulo, one of a few others, such as NYC, SF, LA, Boston, Seattle, Geneva, Beijing or Mumbai, or a time zone's abbreviation, such as `PST`, `CET` or `UTC`. The answer names the day when it's another day there.
- **Dates**: `in 10 days`, `3 weeks ago`, `today + 3 weeks`, `dec 25 + 2 weeks` or `2027-03-01 + 1 day` gives the date, and `days until dec 25` or `weeks until 2027-03-01` counts the days or weeks to it. It adds and takes away days, weeks, months and years. A date is `today`, a date such as `2027-03-01`, or a month in English and a day, such as `dec 25` or `march 3, 2027`; without a year, it's the next one.
- **Bases**: `0xff`, `0b1010` or `0o755` shows the number in decimal with its other bases below, and `255 in hex`, `bin`, `oct` or `dec` converts a whole number, up to 64 bits.
- **Colors**: `#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb(255, 136, 0)` or `hsl(32, 100%, 50%)` shows the color as a swatch with its hex, RGB, HSL and OKLCH notations; add `in hex`, `in rgb`, `in hsl` or `in oklch` to choose the one copied.
- **Later**: while a [Later](widgets.md#later) widget is on the bar and `sources` includes `stableBar`, a sentence that can only be a timer, a reminder or an idea, such as `2hr`, `tom 9 invoice`, `dem 14h deploy`, `remind me at 4pm to call Alex` or `idea: a bar for the bar`, shows what it becomes, and **Return** keeps it. One about something you keep there, such as `push the call to friday` or `cancel the pasta timer`, shows the change, and **Return** makes it; `what did I do last week` opens the widget with what it finds. **Save for Later**, under **Use “…” with**, keeps anything else you typed.

Type a keyboard shortcut to find the command it runs: `⌘⇧K`, `cmd shift k`, `cmd+shift+k` or `opt+cmd+e`, in any order, lists the commands with that shortcut first, and so does a function key on its own, such as `f5`. `cmd enter` finds both ⌘↩ and ⌘⌤, keypad Enter. A modifier's or a key's name on its own, such as `command`, `shift` or `enter`, is still a search, so `enter` finds **Enter Full Screen**.

### Actions

**⌘K** lists what else the selected row can do. **↑** and **↓** move through the list, **Return** chooses an action, and **Escape** or **⌘K** closes the list. The shortcut beside an action works while its row is selected, without opening the list.

- A running app: **Show in Finder** (**⌘Return**), **Copy Path** (**⇧⌘C**), **Hide** (**⌘H**), **Quit** (**⌘Q**) and **Force Quit**, which quits it at once, losing unsaved changes. An app that isn't running has the first two.
- A window: **Close Window** (**⌘W**) and **Minimize** (**⌘M**), which need **Accessibility** access.
- A file: **Show in Finder** (**⌘Return**), **Quick Look** (**⌘Y**) and **Copy Path** (**⇧⌘C**).
- An item on the [shelf](drop-zone.md#quick-actions-on-shelf-items): **Show on Shelf**, which opens the shelf at the item, where all its other quick actions are; the action its row there offers when you hover it, such as **Remove Background** or **Reduce PDF Size**, which opens the shelf to show its progress; **Quick Look** (**⌘Y**), **Reveal in Finder** (**⌘Return**), **Copy File**, **Copy Path** (**⇧⌘C**), **Pin to Top** (**⇧⌘P**) and **Remove** (**⌃X**). A link or text has those that fit it. While an action runs on the item, there's only **Show on Shelf** and **Cancel Action**.
- A copy in the [clipboard history](#clipboard-history): **Paste as Plain Text**, **Copy**, **Pin** and **Delete**.
- A snippet: **Copy**, which copies it filled in, without pasting it.
- A [floating note](#floating-notes): **Copy** (**⇧⌘C**) and **Delete Note** (**⌃X**).
- A saved window layout: **Delete Layout**.

Every row but windows, agents' sessions, files, items on the shelf, copies, answers, emoji and the rows under **Use “…” with** also has **Add to Favorites** (**⇧⌘F**), **Set Alias…** and **Set Hotkey…**, or **Remove from Favorites** (**⇧⌘F**), **Remove Alias “…”** and **Remove Hotkey** once they're set, and a command you've run, unless it's a favorite, has **Remove from Suggestions**, which forgets how often you ran it. These, Quick Look, pinning or deleting a copy, and pinning or removing an item on the shelf keep the palette open; the other actions close it first.

### Favorites, aliases and hotkeys

**Add to Favorites**, **Set Alias…** and **Set Hotkey…**, in a row's [actions](#actions), make a command quicker to find or run:

- A favorite is listed first, under **Favorites**, before you type, and ranks higher as you type.
- An alias is a word that lists its command first when you type it, such as `vs` for Visual Studio Code. For a command that asks for text, type the alias, a space and the text. Type the word and press **Return** to set it. Case doesn't matter, and a command has one alias.
- A hotkey runs its command from any app without opening the palette: it runs a command, flips a switch, or opens the palette on a command that asks for text. Press the keys, then **Return**, to set it. A menu item's hotkey works while its app is in front; otherwise a message says there's nothing to run. A shortcut another app or macOS already holds doesn't work, and the palette says so when you set it.

They're saved in your configuration file:

```json
{ "commandPalette": { "favorites": ["app:com.apple.Safari", "script:Search GitHub"],
                      "aliases": { "vs": "app:com.microsoft.VSCode", "gh": "script:Search GitHub" },
                      "hotkeys": { "toggle:darkMode": "ctrl+opt+d", "snippet:Sign-off": "ctrl+opt+s" } } }
```

- `favorites` lists the ids of your favorites, in the order they show.
- `aliases` gives each alias, one word, the id of its command.
- `hotkeys` gives a command's id its shortcut, written as `hotkey` is. Hotkeys work while the palette is on.

The actions write a command's id for you. To write one yourself, use `app:` and an app's bundle identifier, such as `app:com.apple.Safari`; `script:` and the `title` of [your own command](#your-own-commands); `snippet:` and a [snippet](#snippets)'s `name`; `shortcut:` and the name of a shortcut from the Shortcuts app; `toggle:` or `tool:` and a [quick toggle](widgets.md#quick-toggles)'s tile, such as `toggle:darkMode` or `tool:lockScreen`; or `menu:`, the app's bundle identifier, `:` and the menu path joined with `›`, such as `menu:com.apple.Safari:File›New Window`. A window or an agent session keeps its id only while it's open.

### Your own commands

`commands` adds your own commands to the palette. Each runs a shell command, opens an address, or opens a file, folder or app:

```json
{ "commandPalette": { "commands": [
    { "title": "Search GitHub", "url": "https://github.com/search?q={query}", "symbol": "magnifyingglass", "fallback": true },
    { "title": "Projects", "open": "~/Projects", "keywords": ["code"] },
    { "title": "Count Words", "command": "printf %s {selection} | wc -w" } ] } }
```

- `title` is the command's name in the palette. Its id is `script:` and the title, so give each command its own: a title used twice, in one file or across files, packages and profiles, stops the configuration from loading, as a widget id used twice does.
- `command` runs through `/bin/zsh -c` with your login shell's environment and the top-level `environment`, for up to five minutes. What it prints shows in a message, and so does why it failed.
- `url` opens an address, such as a search, in the app that handles it.
- `open` opens a file, folder or app, such as `~/Projects`, as a double-click in Finder does.
- A command has exactly one of `command`, `url` and `open`.
- `symbol` is the SF Symbol its row shows. Without it, an address shows a link, a path its file's icon and a shell command a terminal.
- `keywords` are other words that find it.
- `fallback` offers it under **Use “…” with**, below the results of any search, which it then runs with as `{query}`. While none of your commands is a fallback, a web search is offered there, **Search Google** unless `webSearch` names another.

`{query}` makes the command ask for text: **Return** or **Tab** on its row puts its name in the search field, and **Return** runs it with what you type. `{selection}` is the text selected in the app you were in, read through **Accessibility** access, and empty without it. In `command`, each becomes a quoted shell variable, `"$QUERY"` or `"$SELECTION"`, so don't quote them yourself; a quote in what you typed or selected can't end the command early. In `url` they're encoded for the address, and in `open` they go into the path as typed, before `~` becomes your home folder. A command with `{query}` is listed before you type only once you've used it lately.

Commands from [included files](configuration.md#modules-templates-and-overrides) and [packages](packages.md), and snippets from included files, join the main file's `commands` and `snippets` instead of replacing them. Of the palette's settings, a package can bring only `commands`; the clipboard history, snippets, `expandSnippets`, `aliases`, `favorites` and `hotkeys` stay yours to set. A package's review lists the shell command of each palette command it brings, and the address or path each one opens, before you add it. To bring over Raycast's quicklinks, use `StableBar --import` from the [command line](command-line.md).

### Snippets

`snippets` are text you paste from the palette by name, or, with `expandSnippets`, by typing a keyword in any app:

```json
{ "commandPalette": { "expandSnippets": true,
                      "snippets": [{ "name": "Address", "text": "1 Main Street\nSpringfield", "keyword": ";addr" },
                                   { "name": "Sign-off", "text": "Thanks,\n{cursor}\nSam" },
                                   { "name": "Stamp", "text": "{date}, {time}", "keyword": ";now" }] } }
```

- `name` finds the snippet in the palette. Its id is `snippet:` and the name, so give each snippet its own: a name used twice, in one file or across files and profiles, stops the configuration from loading.
- `text` is what it pastes. `{date}`, `{time}` and `{datetime}` become today's date, the time or both, written as your Mac writes them, `{clipboard}` becomes the text on the clipboard, and the text cursor ends up at the first `{cursor}`. Any other word in braces stays as written.
- `keyword` is one word that also finds it, and that `expandSnippets` replaces as you type it.
- `expandSnippets` turns keywords on in every app. It's off when omitted.

**Return** on a snippet pastes it into the app you were in, then puts back what the clipboard held a second later, unless you copied something else meanwhile. Clipboard histories, StableBar's own included, leave the snippet out. Pasting needs **Accessibility** access; without it, the snippet is put on the clipboard for you to paste. Snippets are listed before you type only once you've used them lately.

With `expandSnippets` on, typing a snippet's keyword anywhere, such as `;addr`, deletes it and pastes the snippet in its place. A keyword matches as written, case included, and when two match, the longer one wins. Expansion needs **Accessibility** access, since it watches the keys you press, and watches nothing while macOS's secure input is on, such as in a password field. A click, a shortcut with ⌘ or ⌃, **Return**, **Tab**, **Escape**, an arrow key or a switch to another app starts it over, so a keyword counts only when typed in one go; **Delete** takes back the last character. It works while the palette is on. Turn it on with **Expand snippets** in **Settings → Labs → Command palette**.

`StableBar --import FILE --persist` adds the snippets and quicklinks of a Raycast export, or the snippets of an Alfred `.alfredsnippets` file, to your main file, and skips those you already have, including those a package, an included file or a profile brings; see [Command-line controls](command-line.md).

### Files

With `files` in `sources`, the palette asks Spotlight for files and folders in your home folder once you've typed two characters, and lists up to eight under **Files**, the ones you used last first, each with its folder. Every word you type must be in the name; case and accents don't matter. It leaves out `~/Library` and hidden files and folders. **Return** opens one in its app. **⌘Y** shows it in Quick Look, which then follows the selection from file to file; **⌘Y** again, or closing the palette, closes it.

### System and windows

With `system` in `sources`, the palette also lists:

- **Restart…**, **Shut Down…** and **Log Out…**, which show macOS's own confirmation, as the Apple menu's items do. macOS may first ask to let StableBar control loginwindow, in **Privacy & Security → Automation**.
- **Sleep**, and **Quit All Apps**, which quits every app in the Dock except Finder, as **Quit** in each would, so an app with unsaved changes can ask first.
- Each pane of System Settings by its name, such as **Wi-Fi** or **Keyboard**. A pane that only some Macs have, such as **Mouse**, isn't listed.
- Each of your shortcuts from the Shortcuts app, which runs for up to ten minutes; a message says why one failed. The palette reads the list again each time it opens.
- **Left Third**, **Center Third**, **Right Third**, **Left Two Thirds**, **Right Two Thirds**, **Center**, which keeps the window's size, and **Almost Maximize**, which place the front window of the app you were in on its screen, and **Move to Next Display**, which moves it to the same place on the next display.
- **Resize…**, which asks for a width and a height, such as `1280x800`, and keeps the window's top-left corner, moving it only to keep it on its screen.
- **Save Window Layout…**, which asks for a name and saves where the windows of your open apps are, and **Restore Layout “…”**, which puts them back, matching windows by title and then by order, and skips apps that aren't running. Saving under a name used before replaces that layout, and **Delete Layout** in the [actions](#actions) removes one. Layouts are kept on this Mac, not in your configuration.

Arranging, saving and restoring windows needs **Accessibility** access. **Sleep** and **Quit All Apps** are listed only once you type, so **Return** on an empty search never runs them; the rest are listed before you type only once you've used them lately.

### Coding agents

With `agents` in `sources`, the palette lists your [coding agents](agents.md)' sessions under **Apps & Windows**, with each one's agent, status and task, and **Return** brings its terminal tab or app to the front. It lists them while an [Agents](widgets.md#agents) widget is on the bar.

When StableBar finds `claude` or `codex`, as [your terminal does](ai-assistants.md#connect-an-assistant), **Ask Claude Code** and **Ask Codex** ask it a question and show the answer in the palette; both are also offered under **Use “…” with** for any search. The palette runs your own `claude` in plan mode, or `codex` in its read-only sandbox, so the agent can read but not change anything, and saves no session. StableBar holds no API key and sends nothing itself, so the account, model and limits you set up for the tool apply. If one of them is your [default assistant](ai-assistants.md#choose-a-default), it comes first in that list and uses the model and thinking you chose there. **Thinking…** shows while it works, for up to five minutes. Then **Return** copies the answer and **⌘Return** pastes it into the app you were in; **Escape** goes back to the search, and stops a question that's still running. When the tool fails, the palette says why in place of the answer; when it isn't signed in, **Return** opens **Settings → AI assistants**.

### Clipboard history

The palette can keep the text, images and files you copy and paste them again. Open the history with its own shortcut or double press, **Clipboard History** in the palette, or `StableBar --palette --clipboard`; opened from the palette, **Escape** goes back to the search. Pinned copies come first, then the newest, an image with a thumbnail and its size, and the selected copy shows whole beside the list. Type words found anywhere in a copy to narrow the list, or press **Tab** and **⇧Tab** to list only **Text**, **Links**, **Images** or **Files**; a link is a copy that is one address, such as `https://example.com`. **Return** or a click pastes the copy into the app you were in and moves it to the top. Pasting presses ⌘V for you, which needs **Accessibility** access; without it the copy is put on the clipboard for you to paste. A copy's [actions](#actions):

- **Paste as Plain Text** (**⌥Return**) pastes text without its formatting.
- **Copy** (**⇧⌘C**) puts it on the clipboard without pasting it.
- **Pin** (**⇧⌘P**) keeps it at the top until you unpin it or delete it.
- **Delete** (**⌃X**) forgets it.

**Clear Clipboard History** forgets every copy but the pinned ones.

```json
{ "commandPalette": { "clipboard": { "enabled": true, "hotkey": "cmd+shift+v", "doublePress": "right opt",
                                     "limit": 50, "hours": 24, "persist": true, "ignoreApps": ["com.tinyspeck.slackmacgap"] } } }
```

- `enabled` turns the history on; it's off when omitted.
- `hotkey` and `doublePress` open the history, written as the palette's own are. A double press of a key the palette's own `doublePress` already takes opens the palette only, and Settings says so.
- `limit` is the most copies it keeps, 5 to 500, and `hours` how long it keeps each, 1 to 168. Pinned copies count toward neither.
- `persist` keeps the history on disk, in `~/Library/Application Support/StableBar/Clipboard`, which only your account can read, so it outlasts quitting StableBar, locking the screen and sleep. It's off when omitted. Turning it off, or turning off the history or the palette, deletes what was saved, and so does [Uninstall](getting-started.md#uninstall).
- `ignoreApps` lists the bundle identifiers of apps whose copies it leaves out.

Without `persist`, the history stays in memory: quitting StableBar forgets it, and locking the screen, putting the Mac to sleep or switching to another user forgets all but the pinned copies. With `persist`, it's saved after each change and read back when StableBar starts, and copies still go after `hours`. Text is kept up to 256 KB, with its formatting. An image, such as a screenshot or a browser's **Copy Image**, is kept as it was copied, up to 50 MB and 64 megapixels, and the oldest images that aren't pinned go once they take 256 MB together. A copy with text beside its image, such as cells from a spreadsheet, is kept as text, and files copied in Finder as files, which paste as files. It leaves out what you copy from a password manager, such as Passwords, 1Password, Bitwarden or KeePassXC, what an app marks as secret or one-time, and what you copy while macOS's secure input is on, such as while you type a password. A terminal with **Secure Keyboard Entry** turned on keeps secure input on, so its copies aren't kept either. macOS doesn't say which app made a copy, so the history checks twice a second and counts every app in front in between: a copy is left out when any of them is an app it leaves out, and shows no app's name when there were several. For the same reason, what's on the clipboard when the history starts isn't kept. While you've told [Autopilot](autopilot.md) that your screen is shared, such as with `StableBar --sharing on`, the history shows nothing, even when it's already open, and the palette doesn't say how many copies it holds or offer to clear them.

On macOS 15.4 and later, macOS can ask before an app reads what another app copied; earlier versions don't ask. Until StableBar has a setting in **System Settings → Privacy & Security → Paste from Other Apps**, macOS may ask once, as the history first reads a copy. While that setting asks every time or denies StableBar, the history reads nothing and keeps no new copies; those it already kept stay until you clear them, they expire or it forgets them as above. StableBar tells you once, and Settings and the history show a button that opens that pane, where you choose **Always Allow** for StableBar. Once you do, the history keeps what's on the clipboard and what you copy next.

Once the palette is on, turn the history on and set its shortcut, double press, limits, **Save on disk** and ignored apps in **Settings → Labs → Command palette**.

### Floating notes

**Floating Notes** in the palette shows a small window to jot things down in, and hides it again; **New Note** opens it on an empty note. The window stays above other windows, on every Space and over full-screen apps, and you type in it without leaving the app you're in. Drag its top or bottom strip to move it and its edges to resize it; it opens where you left it. It wears the palette's look. To open it from anywhere, give **Floating Notes** a hotkey with **Set Hotkey…** in its [actions](#actions).

A note is plain text, so Markdown stays as you typed it, and its first line is its title. In the window:

- **⌘N** starts a new note.
- **⌘[** goes to the next newer note and **⌘]** to the next older one.
- **⇧⌘Delete** deletes the note shown; deleting the last one leaves an empty note.
- **Escape** hides the window.

Each note with text is also a row in the palette, with its title and the start of its text. **Return** opens it, and its [actions](#actions) copy or delete it.

Notes are saved once you pause typing and when the window hides, each as a Markdown file of its own in `~/Library/Application Support/StableBar/Notes`, which only your account can read; an empty note isn't saved. StableBar reads them when it starts and writes only the notes you change, so a change made elsewhere to a note's file while StableBar runs is replaced when you next change that note in StableBar. A note that couldn't be saved is saved again when the window hides and before StableBar quits. [Uninstall](getting-started.md#uninstall) keeps your notes.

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
