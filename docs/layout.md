# Displays and layout

## Displays and notch placement

`notchLeft` ends before the notch and `notchRight` starts after it. `bar.notchSpacing` controls the gap on each side (16 by default). The notch comes from the screen's unobscured top areas; `bar.notchWidth` can override its width. Screen shares, screenshots and recordings leave the notch out, so widgets that blend into it, such as black groups beside it, show a gap there. `bar.fillNotch: true` paints the notch black behind the widgets: the notch hides it on the display, and captures show the bar as you see it. On screens without a notch, `notchLeft`, `center` and `notchRight` form one centered group, measured from the visible content. Hidden groups leave no gap. With a notch, `center` joins the right side, between `notchRight` and `right`.

Each widget accepts `display`: `"all"` (default), `"active"`, `"main"`, `"builtIn"`, `"external"`, `"monitor"` (landscape external screens), `"vertical"` (screens taller than they are wide), `"notched"`, `"unnotched"`, an array of these to show the widget on any of them, for example `["builtIn", "vertical"]`, or an array of screen numbers, for example `[1, 2]`. Numbers are one-based positions in `NSScreen.screens`, matching AeroSpace and SketchyBar; they can change when displays are rearranged. `active` follows the configured workspace source's focus. With AeroSpace, use `aerospace list-monitors --format '%{monitor-name}|%{monitor-appkit-nsscreen-screens-id}'` to list them. yabai and OmniWM display IDs are mapped to these screen numbers, independently of the window manager's display ordering, and so are macOS Spaces displays.

Use these selectors in [`bar.revealOnHover`](getting-started.md#auto-hide-stablebar) to auto-hide the whole bar on selected displays. For example, `"bar": { "revealOnHover": "external" }` leaves the laptop bar in place.

`bar.displayScale`, which scaled the whole bar on built-in or external displays, is retired: Settings no longer shows it, and files that set it keep their scale. To return to the normal size, remove `displayScale` from wherever it's set: the main file, an included file, a profile or a screen setup's own bar. To size the bar on one kind of screen, give that screen its own height under `screens` (see [Screen setups](#screen-setups)).

`bar.style` accepts `background`, `cornerRadius`, `borderColor`, `borderWidth` and `borderEdges`. The border defaults to `"bottom"`; `"all"` draws all four edges just inside the visible strip, following its corners. The outline does not change panel size, window clearance or clicks. A notch or the system menu bar can obscure part of the top edge. `bar.margin` (0 by default) insets the bar's background and widgets from every edge of the bar, so a rounded `bar.style` floats below the top of the screen and in from its sides. `bar.marginHorizontal` and `bar.marginVertical` set its sides and its top and bottom apart. The bar keeps its height, so the visible strip is `height` minus twice the vertical margin. Scripts can return `barStyle` to change those properties; later widgets override earlier widgets when they set the same property.

`bar.divider` draws a line in the middle of the gap between two widgets or groups that sit side by side: among the left ones, the ones in the middle (`notchLeft`, `center` and `notchRight`) or the right ones. Beside a notch, `center` widgets join the right ones, and `notchLeft` and `notchRight` each stand alone. No divider sits before the first, after the last or next to a spacer. Its `background` sets its color and turns it on; `width` (1 by default), `height` (16 by default), `cornerRadius` and `opacity` shape it, and `bar.spacing` sets the gap. Dividers don't show while you edit the bar in place.

```json
"bar": { "spacing": 12, "divider": { "background": "#8080804d", "height": 14 } }
```

`bar.picture` draws image files behind the widgets, on top of the bar's background:

```json
"bar": {
  "height": 40,
  "picture": { "left": "hills-left.png", "middle": "hills-middle.png", "right": "hills-right.png", "bank": "hills-bank.png" }
}
```

- `left` ends at the notch and `right` starts after it, or at the widgets beside the notch. On a screen without a notch, they meet around the widgets in the middle, or in the middle of the bar when there are none. Make them as wide as half of your widest screen: past an image's end, the bar's background shows.
- `middle` repeats between the two, under the notch and the widgets beside it, or behind the widgets in the middle.
- `bank` ends the picture beside the left widgets, and mirrored beside the right ones, which then sit on the bar's plain background. Without it, the picture runs behind them.

Leave out the parts you don't need. Each is an image such as a PNG, JPEG or HEIC, not an SVG. One at least as tall as the bar shrinks to its height. A shorter one is pixel art: it grows by a whole number, with sharp pixels, and stands on the bar's lower edge, so a 20-pixel image fills a 40-point bar exactly. Paths are relative to the file that names them, and can't come from a token or a setting. A picture that changes, as when a [profile](configuration.md#theme-tokens-and-automatic-profiles) starts to match, fades into the new one. Settings doesn't edit it.

## Screen setups

A screen setup is a combination of connected screens: the laptop only, a monitor only, the laptop with a monitor, the laptop with a monitor and a vertical monitor, and so on. A vertical monitor is a screen taller than it is wide. Each setup can have its own bar, with its own widgets on each screen, size, theme and placement. StableBar switches bars when you connect or disconnect a screen.

Each setup starts with the shared bar, your main configuration. In **Settings → Screens**, select a setup and click **Create separate bar**. StableBar copies your shared bar into a file beside it, such as `setup-laptop+monitor.json`. Use **Copy from** to start with another setup’s bar instead. Changes in **Layout & widgets** now apply only to this setup. **Use shared bar…** asks before moving the separate bar to the Trash.

Appearance and Position & visibility changes go to the shared bar and every setup's own bar, so they still show after you connect or disconnect a screen. To change one bar only, choose **This setup only**, or **Shared bar only** while editing the shared bar, under **Screen setups** in the page's **Editing** menu. One **Undo** reverses a change in every bar. While you edit a profile, these changes stay in the bar you're editing.

**Screens** lists the connected setup, each connected kind of screen on its own, such as **Laptop only**, and every setup with its own bar. You can also switch between them in **Layout & widgets** under **Editing**. Choosing a setup that isn’t connected previews it: the bar on your screens shows that setup's bar and Settings edits it, so you can change the laptop alone while docked. Choosing the connected setup again, using the shared bar for the previewed setup, closing Settings, or connecting or disconnecting a screen returns to the connected setup. Each file is a normal configuration file: includes, packages and `$CONFIG_DIR` work as in the main file, and command-line changes go to the bar on the screens. Switching bars discards temporary command-line changes and clears Undo. Uninstalling a package version that another setup's bar uses is refused until you remove it from that bar.

Within a setup, select a screen-kind thumbnail in **Layout & widgets**, then use a widget’s eye control to show or hide it on that kind of screen. A widget's **Shows on** menu also offers the laptop, landscape monitors and vertical monitors, plus display rules. Screens of the same kind remain grouped and show the same widgets; the thumbnails do not select individual monitors of that kind. Specific display IDs remain editable as JSON. While editing the bar in place, a widget's context menu offers the same choices under **Shows On**.

Each kind of screen can also have its own layout, bar size and look. While another kind of screen is connected, moving a widget in **Layout & widgets** or on the bar itself moves it only on the selected kind of screen. In **Appearance**, choose the kind of screen in **Editing**, connected or not, to give it its own theme, appearance, colors, widget, popup and bar styles, the bar's size and margin, Liquid Glass, presentation roles, workspace look and AeroSpace mode names. In **Position & visibility**, its **Editing** menu does the same for the bar's edge, **Below the menu bar**, offset and full-screen behavior. StableBar saves these under `screens`:

```json
"screens": {
  "laptop": {
    "theme": { "id": "slim" },
    "tokens": { "accent": "#ff9f0aff" },
    "defaults": { "fontSize": 14 },
    "popupDefaults": { "cornerRadius": 10 },
    "bar": { "height": 32, "style": { "cornerRadius": 0 } },
    "layout": { "left": ["apple", "workspaces"], "center": [], "right": ["wifi", "clock"] }
  }
}
```

`theme` replaces the shared theme on that kind of screen, and `tokens`, `defaults`, `popupDefaults`, `groupDefaults`, `roles`, `workspaceDefaults` and `modeAliases` merge over the shared ones; active profiles still apply on top. `bar` accepts `height`, `offset`, `belowMenuBar`, `showOnFullScreen`, `margin`, `marginHorizontal`, `marginVertical`, `inset`, `spacing`, `background`, `notchWidth`, `notchSpacing`, `fillNotch`, `style`, `divider`, `glass`, `flow`, `appearance`, `followsWallpaper`, `textFollowsBackground` and `popupOffset`, merged over the shared `bar`. Each `layout` list names widget IDs, in order, for that position: `left`, `notchLeft`, `center`, `notchRight` or `right`. Widgets the layout doesn't list keep their own position after the listed ones, and IDs that are not present are skipped. Once a kind of screen has a layout, moves on it keep changing that layout, even when it is the only screen connected. A widget's own settings and content stay shared.

Right-click a screen thumbnail, or use its **⋯** button, to split or copy that screen's bar. **Own layout and size for this screen** saves the order it shows now as its layout; turning it off removes its `screens` entry so it follows the shared bar again. **Copy from** gives the screen another screen's widgets, order and bar size in one Undo step.

## Adaptive layout and groups

Widgets keep their configured order within `left`, `notchLeft`, `center`, `notchRight`, and `right`. The center cluster shifts within the free space before anything overflows. On a notched screen, `center` widgets join the right side of the notch; neither side can use the other side's space.

Set `priority` on a widget to keep it visible longer; higher numbers win. The default is `0`. When space runs out, lower-priority widgets move behind a **More widgets** button (**⋯**), drawn like the other widgets. On a notched screen, each side has its own button beside the widget nearest the notch, and among equal priorities the widgets next to the notch go first. Widgets in `notchLeft` and `notchRight` stay against the notch, and the button goes on their far side. Elsewhere one button follows the last widget, and equal priorities overflow from the end of the configuration first. Click the button to show those widgets in a popup, drawn as on the bar: their clicks, popups, workspaces and app menus work there, and app menus show all their titles. A popup opened there replaces the list under the button. Hover popups, tooltips and hover controls don't open in it. Widgets return automatically when space becomes available, and the bar animates them in and out with its motion. A widget that grows under the pointer, such as app menus that expand on hover, only takes free room: nothing hides or moves to make room for it. App menus that don't fit first move their last menus behind **»**, down to the app name, and move behind **⋯** only after the other widgets of their priority.

Use `"overflow": "never"` for essential widgets. If these alone exceed the available width, their containers scroll horizontally so the full content remains reachable. This is useful for a required workspace list on a narrow display.

```json
{
  "groups": {
    "system": {
      "style": {
        "background": "#202027",
        "paddingHorizontal": 4,
        "paddingVertical": 3,
        "borderColor": "#484850",
        "borderWidth": 1,
        "cornerRadius": 12,
        "spacing": 4
      }
    }
  },
  "widgets": [
    { "id": "app", "type": "activeApp", "position": "left", "style": { "minWidth": 80, "maxWidth": 200 } },
    { "id": "space", "type": "spacer", "position": "left" },
    { "id": "status", "type": "text", "text": "Ready", "position": "right", "group": "system" },
    { "id": "time", "type": "clock", "position": "right", "group": "system", "priority": 10 }
  ]
}
```

A named group has one shared background, padding, border and spacing. Members must use the same `position`; their first appearance places the group. To make one without editing the file, right-click a widget in [**Settings → Layout & widgets**](settings.md) or while editing the bar in place and choose **Group With** the widget beside it. In Settings, the new group opens so you can choose its look; on the bar, choose **Edit Group…** for that. Such a group's ID is `group`, `group-2` and so on; give it a `name`, such as `"groups": {"group-2": {"name": "Status"}}`, or type one in the group's **Name** field in Settings, or choose **Rename…** in its context menu. Settings shows the name instead of the ID under every theme; the bar doesn't draw it. Clearing the field removes the name. A group overflows as one unit, takes its highest member priority, and stays visible if any member sets `overflow` to `never`.

Every group starts from `groupDefaults`, then its own `style`, property by property. A theme drawn as pills sets its pill look there once, and the groups you make follow it too. Set it in **Settings → Appearance → All groups**. **Group With** gives a new group its faint backdrop only while `groupDefaults` has no background; otherwise the group takes the shared look. A `null` in a group's style inherits the shared value, as a widget's does from `defaults`; for no background on one group, give it a transparent color such as `#00000000`.

```json
"groupDefaults": { "background": "#8080802e", "cornerRadius": 14, "paddingHorizontal": 4 }
```

A group can also list its `members`, so widgets join it without a `group` of their own. A theme drawn as pills uses them to fill its pills while it's selected; under another theme, the widgets leave them.

```json
"groups": {
  "clock":  { "style": { "background": "@token.accent" },        "members": [{ "type": "clock" }] },
  "status": { "style": { "background": "@token.surfaceRaised" }, "members": [{ "type": "battery" }, { "type": "network" }] },
  "media":  { "style": { "background": "@token.surfaceRaised" }, "members": [{ "id": "now-playing" }] }
}
```

Each selector names a widget `type` (`aerospace` counts as `workspaces`), a `role`, an `id`, or several of them, and a widget matches when it has every one. Use `id` for a package's widgets, whose IDs the package sets, such as `now-playing`; an `id` that matches no widget isn't an error, since the package may not be installed.

`{ "others": true }` takes the widgets no selector names, such as a Store widget, a script or one of your own, so a theme drawn as pills can put them in a pill too. Spacers stay out. Unlike other groups, a group that takes others draws one pill in each position, with the widgets it takes there, and moving a widget moves only its pill.

```json
"groups": { "more": { "style": { "background": "@token.surfaceRaised" }, "members": [{ "others": true }] } }
```

- A widget's own `group` always wins, and the widgets that set one decide where their groups sit.
- Each enabled widget without a `group` then joins the group that matches it best, in list order. If that group's widgets are in another position, it stays out, unless the group takes others. On a kind of screen with its own [layout](#screen-setups), the positions there decide.
- A selector naming `id` beats one that doesn't, then the selector naming more keys wins, and `others` comes last: it never takes a widget another selector names, even one that stays out of that selector's group. On a tie, the group whose ID sorts first wins.

Members gather where the first one appears, as in any group. Moving one moves the whole group, and StableBar saves only positions and order, never the membership. To keep widgets out of a theme's group, set its `members` in your main file or in a [profile](configuration.md#theme-tokens-and-automatic-profiles) with `"when": { "theme": "<id>" }`: your list replaces the theme's. Narrow it, as with `[{ "type": "clock", "role": "time" }]`, or empty it with `[]` or `null`. **Ungroup** on a theme's group empties it this way, in the profile that keeps your [edits of that theme](themes.md). **Add to Group** and **Leave Group** on a theme's group are edits of the theme too: under another theme, the widget stays out of the group.

To keep one widget out of every group whose members would take it, give it `"autoGroup": false`; a `group` of its own still applies. **Break Out** on a widget that a group's members took in sets it there, as an edit of the theme for a theme's members, and **Rejoin**, or **Add to Group** back into that group, removes it again. `"themeMembers": false` pauses the members of the selected theme's groups, in its file and its profiles, until you set it back to `true` or remove it, as **Pause Grouping** and **Resume** do in the toolbar of [**Settings → Layout & widgets**](settings.md). **Reset Grouping…** takes back every change you made to the theme’s grouping. While paused, the groups keep their look and the widgets you put in them, and the members you set yourself, in your main file or your edits of the theme, still apply. A paused group that took others still draws a pill in each position for the widgets you put in it. **Save as Theme…** and [bar links](themes.md) save a paused theme without its members, and refuse while such a group holds widgets in more than one position.

Set `flare` in a group's style to square its top corners and curve them outward past its sides with that radius, the way the MacBook notch meets the top of the screen. `cornerRadius` then rounds only the bottom corners; `0` keeps the top corners square without a curve. Use it on a group that reaches the top of the bar, such as a black group beside the notch or a notch of your own on another display. The curves draw into the spacing beside the group. A flared group draws no border.

```json
"groups": { "notch": { "style": { "background": "#000000", "cornerRadius": 10, "flare": 8 } } }
```

A group's `foreground` is the text color of its widgets, such as a clock pill's or a tag's. It wins over `defaults` and the widgets' roles; a widget's own `style`, its states and its data states win over it:

```json
"groups": { "clock": { "style": { "background": "@token.accent", "foreground": "@token.onAccent" }, "members": [{ "type": "clock" }] } }
```

A group's `shadowColor` draws a shadow behind its shape, as a widget's does, with `shadowRadius` (2 by default) and the [shadow offsets](styling.md#widget-styles). A hard shadow 3 points down and right:

```json
"groups": { "status": { "style": { "background": "#ffffff", "shadowColor": "#000000", "shadowRadius": 0, "shadowOffsetX": 3, "shadowOffsetY": 3 } } }
```

A `spacer` uses the remaining width. Place it between widgets to separate them without choosing a fixed gap. Widget styles accept `minWidth` and `maxWidth` in addition to a fixed `width`.

The [interactive example](../examples/interactive/config.json) combines groups, an expanding spacer, constrained text that rolls to the new app's name, and all popup controls. Copy both files from `examples/interactive` into your configuration directory. Its controls keep demo state in the bar's [state folder](create-a-widget.md#keep-state-on-this-mac); they do not alter macOS settings. The app list opens the selected application.
