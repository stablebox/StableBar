# Configure StableBar

StableBar draws a bar on this Mac, and you're changing it for the person who uses it. This guide comes with their version, {{version}}. Follow it rather than what you remember or find online: a property this version doesn't know is an error.

- Command: `{{command}}`. The guide's pages call it `StableBar`.
- Configuration: `{{configuration}}`
- {{bar}}

## Change something

1. **See what's there.** Read the configuration file. `{{command}} --query --brief` lists the bar's widgets, each with the file that defines it: the configuration, a file it includes or a package. One with `"enabled": false` is turned off.
   - A combination of screens can have a bar of its own, in a file such as `setup-laptop+monitor.json` beside the configuration. While it does, the bar follows that file instead: `configuration` in the list names the file in use.
2. **Look it up.** `{{command}} guide TOPIC` prints one of the [topics](#topics), `{{command}} guide TOPIC SECTION` a section of it, and `{{command}} guide schema NAME` the properties of one part of the configuration, such as `widget`, `bar` or `rule`. A link in a page works too: `{{command}} guide styling.md#states`.
3. **Edit the file.** Change only what they asked for and leave the rest as it is, including its order. Never edit a package's own files: change its widgets with `widgetOverrides` in the configuration.
4. **Check it.** `{{command}} --validate` exits with status 0 when the file is valid. Otherwise it exits with status 1 and names what's wrong. It reads the configuration above, so add the path when you edited a `setup-….json`.
5. **Say what you changed** and where on the bar to look. A valid file can still look wrong.

StableBar applies the file as soon as you save it. While it has an error, the last working bar stays.

## Ask first

- Before you add a script or anything else that runs a command, show it to them. It runs as them, for as long as it's on the bar. Scripts go in the `widgets` folder beside the configuration.
- Before you install something from the Store, remove what they didn't mention, or quit StableBar.

Keep tokens and passwords out of the configuration, which people share and sync.

## When something doesn't work

- **"StableBar is not running", with status 3.** A sandbox, such as Codex's, hides a running bar from you. Don't open StableBar again: edit the file and use `--validate`, which need no running bar, or ask to run the command outside the sandbox.
- **The file changed, but the bar didn't.** `--query --brief` shows why in `error`. When its `sessionEdits` isn't 0, changes made on the command line without `--persist` lie on top of the file. Ask before `--reset` discards them.
- **Too much output.** `--query` without `--brief`, and every command that changes the bar, print the whole configuration. Add `> /dev/null`: errors still show.

## Topics

{{topics}}

To search all of them, look in `{{pages}}`.
