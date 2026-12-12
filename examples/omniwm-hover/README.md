# Toggle a top bar with OmniWM

This example binds **Hyper+J** to switch a top StableBar between hover reveal and always visible
on one display. When the bar is always visible, OmniWM makes room below it. When hover reveal is
on, the top gap returns to zero and the bar overlays the windows on hover.

1. In StableBar, select the display by name under **Settings → Appearance → Bar → Position →
   Reveal on hover** while editing **All screens**. This puts the display UUID in the shared bar's
   `revealOnHover.displays` list. Keep that property in the shared bar when using this shortcut.
2. In OmniWM, save an explicit top gap of 0 for that display under **Settings → Layouts → Spacing**.
   Find its UUID with `omniwmctl query displays --fields name,uuid`. Enable OmniWM IPC if needed.
3. Copy [toggle.py](toggle.py) to `~/.config/omniwm/toggle-stablebar.py` and add this binding to
   `~/.config/omniwm/init.luau`. Replace the Python 3.9+ executable path, script path and display UUID
   with your own, and pick a free shortcut. Set the pinned gap to the distance from the display's
   top edge to the bottom of the bar. For example, a 22-point bar with a 5-point top offset uses 27.

   ```lua
   omniwm.keymap.set("Hyper+J", omniwm.act.launch({
       "/path/to/python3", "/Users/you/.config/omniwm/toggle-stablebar.py",
       "11111111-2222-3333-4444-555555555555", "27",
   }))
   ```

The script updates the selected display UUID in StableBar's shared configuration and the matching
`outerGapTop` in OmniWM's `settings.luau`. Both settings persist. OmniWM reloads the changed gap
and tiles its windows again. Use `--config` for a running bar opened with a custom configuration,
`--stablebar` for a different StableBar executable, or `--settings` for a different OmniWM settings
path. The example expects the flat per-display override written by OmniWM Settings. To remove the
shortcut, delete its binding and set the display's top gap and reveal mode in the two Settings windows.
