# AI assistants

StableBar uses the assistants you already have: your own Claude Code, Codex and Antigravity, with their own sign-ins and your own plans. **Settings → AI assistants** shows all of them in one place, and every feature that asks one goes through it.

## Connect an assistant

| Assistant | What it needs |
|---|---|
| **Claude Code** | [`claude`](https://claude.com/claude-code) and a paid Claude plan. The Claude app alone isn't enough |
| **Codex** | [`codex`](https://developers.openai.com/codex/cli) or the ChatGPT app, which brings a copy |
| **Antigravity** | [`agy`](https://antigravity.google), which the Antigravity app doesn't bring |

Each one says what it needs:

- **Ready** shows the account it's signed in to, when the tool says which. **Disconnect** stops StableBar from using it.
- **Install…** opens your terminal with its maker's own installer, then its sign-in.
- **Sign in…** opens your terminal with its own sign-in.
- **Check again** appears with the error of a tool that's on your Mac but doesn't run.

StableBar looks again each time you come back to it. It finds these tools the way your terminal does, including what you set in `.zshrc`, and in the folders their installers use. It asks each tool whether it's signed in and as whom; it never sees your password, and has no account or API key of its own.

## Disconnect an assistant

**Disconnect** takes an assistant out of Generate a widget, the command palette and **Send feedback**, and StableBar no longer runs it for them or checks it. If it was the default, the default goes back to **Automatic**. The assistant stays signed in, so your terminal and other apps keep working, and **Connect** brings it back with what you had chosen in Generate a widget.

[Coding agents](agents.md) has its own **Disconnect** for each agent, and a [Store widget](#widgets-from-the-store) keeps using an assistant until you turn it off in that widget or remove the widget. To sign out completely, use the assistant itself, such as `claude auth logout`.

## Choose a default

**Default** sets the assistant, and optionally its model and how much it thinks. More **Thinking** takes longer and uses more of your plan. **Automatic**, which StableBar starts with, uses the first one that's ready and leaves the model to the feature.

- [**Generate a widget**](describe-a-widget.md#who-writes-it) uses the default until you choose an assistant there. If you choose the same one as the default, it keeps the default's model and thinking until you change those there too. **Use the default from AI assistants** in its panel goes back to it.
- The [command palette](command-palette.md) can ask Claude Code and Codex, but not Antigravity. If one of the two is the default, it comes first under **Use “…” with** and uses the model and thinking you chose.

[**Coding agents**](agents.md) and **Investigate** in [Send feedback](settings.md) work with each agent you have, so the default doesn't change them.

## Have your agent configure StableBar

A coding agent that can run commands on your Mac, such as Claude Code or Codex, can change your bar for you. Paste this and say what you want:

```text
Configure my StableBar. First run: /Applications/StableBar.app/Contents/MacOS/StableBar guide
I want the clock on the left, with seconds.
```

The command prints where your configuration is, how to change and check it, and this guide, all for the version you have. The agent then edits the configuration file, and the bar follows as soon as it's saved. The guide tells it to show you a script before it adds one, and to ask before it installs something from the Store or removes something you didn't mention.

The agent asks for access its own way, and may need your permission to change a file outside its folder. Codex's sandbox also hides the running bar from it, so there it checks the file without asking the bar. You don't need to connect the agent in Settings or [install the command](command-line.md#install-the-command).

## Widgets from the Store

Widgets such as **AI usage** and **Quick ask** use the same sign-ins, for the assistants they support: AI usage shows all three, and Quick ask asks Claude Code or Codex. They keep their own settings, such as Quick ask's model.

A widget can open this page with the link `stablebar://assistants`, such as from a **Sign in** button in its popup. The link only opens the page.
