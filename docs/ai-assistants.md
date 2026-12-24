# AI assistants

StableBar uses the assistants you already have: your own Claude Code, Codex and Antigravity, with their own sign-ins and your own plans. **Settings → AI assistants** shows all of them in one place, and every feature that asks one goes through it.

## Connect an assistant

| Assistant | What it needs |
|---|---|
| **Claude Code** | [`claude`](https://claude.com/claude-code) and a paid Claude plan. The Claude app alone isn't enough |
| **Codex** | [`codex`](https://developers.openai.com/codex/cli) or the ChatGPT app, which brings a copy |
| **Antigravity** | [`agy`](https://antigravity.google), which the Antigravity app doesn't bring |

Each one says what it needs:

- **Ready** shows the account it's signed in to.
- **Install…** opens your terminal with its maker's own installer, then its sign-in.
- **Sign in…** opens your terminal with its own sign-in.
- **Check again** appears with the error of a tool that's on your Mac but doesn't run.

StableBar looks again each time you come back to it. It finds these tools the way your terminal does, including what you set in `.zshrc`, and in the folders their installers use. It asks each tool whether it's signed in and as whom; it never sees your password, and has no account or API key of its own.

## Choose a default

**Default** sets the assistant, and optionally its model and how much it thinks. More **Thinking** takes longer and uses more of your plan. **Automatic**, which StableBar starts with, uses the first one that's ready and leaves the model to the feature.

- [**Describe a widget**](describe-a-widget.md#who-writes-it) uses the default until you choose an assistant there. **Use the default from AI assistants** in its panel goes back to it.
- The [command palette](command-palette.md) lists **Ask Claude Code** and **Ask Codex**, the default first, and asks the default with its model and thinking.

[**Coding agents**](agents.md) and **Investigate** in [Send feedback](settings.md) work with each agent you have, so the default doesn't change them.

## Widgets from the Store

Widgets such as **AI usage** and **Quick ask** use the same sign-ins, so an assistant that's ready here is ready for them too. They keep their own settings, such as Quick ask's model.

A widget can open this page with the link `stablebar://assistants`, such as from a **Sign in** button in its popup. The link only opens the page.
