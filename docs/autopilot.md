# Autopilot

Autopilot runs **reflexes**: while something holds, such as a call, a reflex changes your Mac, and once it stops holding, Autopilot puts everything back as it was. Before a reflex first changes something, Autopilot notes how it is; after, it restores it only if it's still as Autopilot left it. Unmute an app yourself during a call, and it stays unmuted after. When StableBar quits, it stops any reflex's `command` still running, then puts back what its reflexes changed, `revertCommand` included, waiting up to 30 seconds for that.

## Presets

Four built-in reflexes are off until you list them in `presets`, or turn them on in **Settings → Labs → Autopilot**, where a preset that's on also shows whether it runs, with a button to run or stop it. A preset that a reflex of your own replaces says so, and your reflex has a row of its own:

- **In a Call** (`inCall`) runs while a call app, such as Zoom, Teams, FaceTime or Slack, runs and the microphone or camera is in use. It pauses the music that plays, [ducks](widgets.md#sound-boost-leveling-ducking-and-rewind) the other apps, keeps the Mac awake, hides the desktop's icons, keeps the call's last seconds for a replay, as many as `audio.rewind.seconds` says, and shows an **On Air**, **Mute** and **Replay** strip on a [Contextual HUD](command-palette.md#contextual-hud) widget. After the call, the music plays again and the call's sound is forgotten, unless you keep rewind on for the call app yourself.
- **Screen Share Shield** (`screenShield`) runs while the screen is shared. It hides the desktop's icons, tucks [docked apps](widgets.md#docked-apps) away, masks the [shelf](drop-zone.md#shelf) and uses the profile named `presentation`, if there is one.
- **At the Desk** (`desk`) runs on power with an external display, and uses the profile named `desk`.
- **On the Go** (`portable`) runs on battery, uses the profile named `portable` and sets the built-in display to 70% brightness.

## Reflexes of your own

```json
{
  "autopilot": {
    "presets": ["inCall", "screenShield"],
    "reflexes": [
      { "id": "focus", "name": "Focus", "when": { "frontApp": ["com.apple.dt.Xcode", "com.jetbrains.*"] },
        "actions": { "muteApps": ["com.tinyspeck.slackmacgap"], "hideWidgets": ["mail"] } },
      { "id": "office", "when": { "wifiSSID": ["Office"], "externalDisplayConnected": true },
        "actions": { "audioOutput": "Studio Display Speakers", "command": "open -g raycast://focus", "revertCommand": "open -g raycast://unfocus" } },
      { "id": "inCall", "name": "Call", "priority": 30, "when": { "callActive": true },
        "actions": { "duck": true, "rewind": ["callApp"], "hud": ["onAir", "micMute", "replay"] } }
    ]
  }
}
```

A reflex has an `id`, which can't start with `-`, an optional `name`, its triggers in `when` and its `actions`. A reflex with a preset's id, such as `inCall` here, replaces the preset. Set `"enabled": false` on `autopilot` to turn every reflex off and put everything back.

### Triggers

| Trigger | Holds while |
| --- | --- |
| `micActive`, `cameraActive` | An app uses the microphone or a camera. |
| `callActive` | A call app runs while the microphone or camera is in use. The call apps are those of `audio.ducking.priorityApps`. |
| `screenSharing` | You said the screen is shared, below. |
| `onBattery`, `externalDisplayConnected` | The Mac runs on battery, or an external display is connected. |
| `wifiSSID` | The Wi-Fi network is one of these, which needs Location access, as for a [`wifi` profile condition](configuration.md#theme-tokens-and-automatic-profiles). |
| `frontApp` | One of these apps is in front, by bundle identifier; `com.jetbrains.*` matches any that begins so. |
| `meetingInProgress` | A calendar event with attendees or a link to join is on now. It needs the calendar access the Calendar widget asks for. |
| `manual` | Never: the reflex runs only when you turn it on. |

A trigger that holds or doesn't takes `true` or `false`, such as `"onBattery": false` for power; `wifiSSID` and `frontApp` take a list of names. Every trigger must hold, or any of them with `"match": "any"`. Autopilot follows only what some reflex checks.

### Actions

| Action | While the reflex runs |
| --- | --- |
| `pauseMedia` | Pauses the music app that Now Playing follows while it plays, and plays it again after, unless another music app plays by then or Now Playing has moved on to another app. A reflex that starts by then keeps it paused until it stops. |
| `duck` | Ducks the apps `audio.ducking.apps` lists, even while ducking is off. |
| `muteApps` | Mutes these apps in the mixer. |
| `rewind` | Keeps these apps' last seconds for a replay; `callApp` is the call app that runs. With `clearRewind`, the sound is forgotten after. |
| `keepAwake` | Keeps the Mac awake, as **Keep awake** does. |
| `hideDesktopIcons` | Hides the desktop's icons. |
| `hud` | Shows this strip on the Contextual HUD widget, with the same buttons a [HUD rule](command-palette.md#contextual-hud) takes. |
| `profile` | Uses this [profile](configuration.md#theme-tokens-and-automatic-profiles), even when it's turned off or its conditions don't match. A profile that doesn't exist is an error. |
| `hideWidgets` | Hides these widgets. |
| `tuckDocked` | Tucks every docked app away as the reflex starts, and slides those that were out back out after. |
| `maskShelf` | Hides the shelf and keeps the drop zone closed. |
| `audioOutput` | Plays sound on this output, named as **System Settings → Sound** names it. |
| `brightness` | Sets the built-in display's brightness, from 0 to 1. |
| `command`, `revertCommand` | Runs `command` with `/bin/sh` as the reflex starts and `revertCommand` as it stops, with its id in `STABLEBAR_REFLEX`. |

Muting, ducking, rewind and pausing music go through the [mixer](widgets.md#sound-boost-leveling-ducking-and-rewind), so they need **System Audio Recording** and macOS 14.2 or later. Without it, Autopilot can't tell what plays and leaves the music alone. Rewinding `$callApp` routes the call app's audio through a StableBar process tap for the duration of the reflex.

### Priority

When two running reflexes change the same thing, such as the output or the brightness, the one with the higher `priority` wins, and among equals the one listed first. When it stops, the other's value applies, and once neither runs, the value from before the first comes back. If you change that value yourself meanwhile, Autopilot leaves it to you while those reflexes run; a reflex that starts after takes it, and your value comes back once none asks for it. Changes that are only on or off, such as muting an app, last until the last reflex that asks for them stops. Every running reflex's profile and hidden widgets apply together: the profiles on top of those whose conditions match, the higher priority's last, so its values win.

A profile that Autopilot uses can't change `autopilot` itself. A profile you pin with `profile` wins over Autopilot's.

## Running reflexes by hand

The [command palette](command-palette.md) lists **Run** or **Stop** for each reflex, and **Settings → Labs → Autopilot** shows each one's state with a button. From the command line:

- `StableBar --reflex` lists the reflexes, whether each runs and how you set it.
- `StableBar --reflex ID --on` runs a reflex, `--off` stops it, `--auto` leaves it to its triggers again, and `--toggle`, or no option, does the opposite of what it does now.

Your choice lasts until the triggers come to agree with it: stop **In a Call** during a call, and it runs again for the next call; run it before a call, and it stops when that call ends. A `manual` reflex, or one with `"enabled": false`, runs only when you turn it on, until you turn it off. While `autopilot` is turned off, no reflex runs, even by hand, and turning it off forgets what you chose.

## Screen sharing

macOS doesn't tell other apps when you share your screen, so tell Autopilot: `StableBar --sharing on` and `--sharing off`, **Start Screen Sharing** in the command palette, or **Screen is shared** in Settings. Reflexes that wait for `screenSharing`, such as **Screen Share Shield**, run meanwhile.

## Packages

A package can bring reflexes. Like any package with commands, one whose reflexes run a `command` or `revertCommand` lists them and asks before it installs. A widgets package can't add reflexes.
