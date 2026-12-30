# Describe a widget

**Settings → Labs → Describe a widget** builds a widget from plain words. Type what it should show, such as "The next train from Zürich HB to Bern, and the next five when I click it", and choose **Build widget**. **Ideas for this Mac** fill the field with something to start from. It's an experimental feature.

## Who writes it

The button under the field says who writes your widgets. Its panel stays open while you choose the assistant, its model and how much it thinks. More **Thinking** can give a better widget, but takes longer and uses more of your plan. Your choice also counts for changes and fixes. Until you choose, the default from [AI assistants](ai-assistants.md) writes them.

| Assistant | What it needs | Where your words go |
|---|---|---|
| **Claude Code** | [`claude`](https://claude.com/claude-code), signed in | Anthropic |
| **Codex** | [`codex`](https://developers.openai.com/codex/cli) or the ChatGPT app, signed in | OpenAI |
| **Antigravity** | [`agy`](https://antigravity.google), signed in | Google |
| **Chat app** | Any app or website you can chat with, such as the Claude app | Wherever you paste them |

An assistant that can't write shows a warning sign, and choosing it says why and offers **Install…**, **Sign in…** or **Check again**, as the [AI assistants](ai-assistants.md#connect-an-assistant) page does.

With only the ChatGPT app, choose **Codex**: the app brings its own copy. The Claude app and the Antigravity app don't bring a tool that StableBar can use, so install Claude Code or `agy` from the panel and sign in with the same account. Claude Code needs a paid Claude plan; without one, choose **Chat app**.

StableBar runs your own tool with your description and its guide to widgets, without tools, so it can't read your files or run anything. Antigravity keeps these requests in its own list, `agy conversations list`; the others save nothing. When you name an app that's on your Mac, such as a browser, StableBar adds what that app offers to AppleScript. StableBar has no API key and doesn't read your sign-in: what you ask counts toward your plan. Codex also reads your own `~/.codex/AGENTS.md`, which it doesn't let other apps turn off.

With **Chat app**, choose **Copy request**, paste it into the app, copy its whole answer and choose **Paste** in StableBar. When StableBar can't use the answer, it copies what's wrong for you to paste into the same chat.

## While it's written

The steps show what the assistant plans, where the values will come from and what it assumed, and beside them runs the text it's writing. The preview shows the widget's layout with dashes, then sample values.

An assistant can think for minutes before it writes. So with Claude Code and Antigravity, StableBar also asks the assistant's quickest model what to expect, and shows that as the plan within seconds, until the plan itself is there. Claude Code also says how much it has thought. With **Thinking** on **Low**, Antigravity starts much sooner. StableBar stops waiting after 15 minutes.

Going back to the list doesn't stop it, and **Watch** shows it again. **Cancel** stops it.

StableBar checks the widget it gets. When something is wrong, the assistant gets the error and one more try; after that, the error shows under what you typed, which stays there to change and send again.

### When it answers instead

Sometimes a new version wouldn't help: you still have to enter a token, or the assistant needs to know something first. Then it says so under **Changes**, and nothing is built or changed. Type your answer there, and the assistant gets it with what was said before. You can also ask it something about the widget, such as "Where do these numbers come from?".

## Before it's on your bar

The preview shows the new widget on your bar, drawn from sample data that the assistant made up. Nothing it wrote has run yet. **What it runs** says what it can do:

- A widget that **runs no commands** shows StableBar's own data, or reads a website through an [`http` provider](providers.md#http), which reaches only the hosts listed there. Pictures it shows can come from other websites.
- A widget with a script **can do anything you can on this Mac**. **Read the script** shows it. The websites listed are what the assistant says it contacts, which StableBar can't check.

**Add to bar**, at the top, adds it. A widget that needs an API token has a field for it under **Settings**, below the preview, which StableBar keeps in your Keychain like any [package's secret](packages.md#local-widget-packages). The assistant never gets the token, only that it's missing. Don't put a token in your description.

## Its settings

**Settings**, below the preview, holds what you can change without the assistant:

- What the assistant made a setting, such as a station or how many rows to show. When something you'd like to change is missing, ask for it under **Changes**, such as "Make the station a setting".
- **Refresh**, for a widget whose script runs at an interval, and **Place**, once it's on your bar. When you use a version that you asked to refresh more or less often, its interval replaces the one you chose.
- **More settings…** goes to its colors, clicks and screens in **Layout & widgets**.

### How often it refreshes

StableBar limits how much a widget you described works, whatever you ask for:

- Nothing in it refreshes more often than every second, or every 10 seconds when it contacts a website. What macOS reports by itself, such as the volume from an `audio` provider, still shows at once. For a script, StableBar goes by the websites the assistant lists, since it can't see what a script contacts.
- A script that works hard waits longer between runs, until it uses at most 5% of one processor core on average. **What it runs** says when that happens.
- It can't use a [`stream` provider](providers.md), which would run all the time.
- [Events](create-a-widget.md#script-events), such as a change of volume, wait for these limits too. What you do yourself, such as a click or **Try again**, refreshes it at once.

These limits hold only for widgets described here, not for those you write yourself.

## Change it

Type a change under **Changes**, such as "Red when it leaves in less than 10 minutes". Or click a part of the preview, such as a time or the icon:

- A color, **B** for bold and **Hide** change it at once, without the assistant. Click a color again to go back. In a list, the change applies to every row.
- What you type there goes to the assistant with the part you clicked, so "make it shorter" is enough.

Each change makes a new version from the one you're looking at. When it's ready, a banner at the top says so, with **Use this version**: your bar keeps the version it has until you choose that. If you're in another app by then, a note under the bar tells you. In the script, **+** and **−** mark the lines a change added and took out. Hold **⌥** to see the version on your bar in place of the one you're looking at.

### Go back

**Changes** lists every version, the newest first, by what you asked for. Choose one to see it, with what the assistant said about it and what it runs. Your bar keeps its version until you say otherwise:

- **Go back to this version**, or **Use this version** for a later one, puts it on your bar. It's at the top and in the version's **…** menu.
- Ask for a change while you look at an earlier version to continue from there. The new one says which version it came from.
- **Delete this version…** in the **…** menu deletes only that one. The version on your bar can't be deleted, nor the one that's being changed.

While a version is on your bar, the preview switches between **On your bar**, what the widget shows right now, and **Sample**.

## When it stops working

A widget whose script fails keeps showing what it knew, with a red mark on the bar. Its popup says what went wrong and how old its data is. A widget without a popup opens one for this, unless a click on it does something else.

- **Try again** runs it once more.
- **Fix with…** and the name of your assistant sends the widget and the error, and what the script printed when StableBar couldn't read that. Your saved tokens are replaced with •••. The fix is a new version, marked **Fix**, with the changed lines of its script open to read. Your bar changes when you choose **Use this version**. When the cause is yours to fix, such as a missing token, the assistant says that instead.
- To add something, such as what you already tried, type it under **Changes**: the error goes along.

## Share it

The share button at the top of a widget's page puts the version you're looking at in a `.stablebarwidget` file. **Send…** opens the macOS share menu, with AirDrop, Messages and Mail, and **Save…** keeps the file for anywhere else, such as a team chat.

The file holds the widget's package: its layout, sample values and script. Those can name what you did, such as a place or a server, so read the script before you send it to someone you don't know. Your saved tokens, the settings you chose and what you typed stay on your Mac.

Opening the file shows the widget in **Describe a widget**, with its script open to read. Nothing in it runs until **Add to bar**, and the [same limits](#how-often-it-refreshes) hold. A widget whose ID you already have isn't opened, since it would get the tokens saved for yours: delete that one first. It needs a StableBar that has **Describe a widget**.

## Offer it in the Store

Under **Offer it in the Store**, the same button prepares a pull request for the [Store's repository](https://github.com/stablebox/stablebar-packages), so everyone can add your widget. It needs [`gh`](https://cli.github.com), GitHub's own command, signed in to your account. StableBar opens your terminal to sign in, or to install it with Homebrew; without Homebrew, it links to `gh`'s website.

1. Choose the category the Store lists the widget in, then **Prepare pull request**. StableBar puts the version you're looking at in a branch on GitHub, in your fork of the repository, or in the repository itself if you can push to it, with a picture of its sample and its lines in the Store's lists. From then on, anyone can see it there.
2. Your browser opens with the pull request filled in. Read it through, change what you like and choose **Create pull request**. The pull request isn't sent before that.
3. A maintainer reads the widget before it's in the Store.

What you typed, your settings and your saved tokens stay on your Mac. In the Store, the widget's ID loses its `my-`, and gets your account's name in front when someone else's package has that ID. Preparing a later version changes the open pull request, or updates the widget once it's in the Store.

The Store takes scripts for `bash`, which it can check for mistakes. A widget with a `zsh` script, as assistants wrote them before, shows **Rewrite in bash**, which asks your assistant for a new version.

## Keep it or delete it

**Your widgets** lists everything you built, on your bar or kept for later.

- **Remove from bar** keeps the widget with its versions, settings and saved tokens. **Add to bar** puts it back.
- **Delete…** asks first, then deletes every version, its settings, its saved tokens and the files its script keeps in [`STABLEBAR_STATE_DIR`](create-a-widget.md#keep-state-on-this-mac), which is a folder of its own for each of these widgets. It can't be undone. A script that saves files elsewhere leaves them there.

Each widget is an ordinary [package](packages.md) in `packages/<id>/<version>` beside your configuration, with an ID that starts with `my-`. It's also in the Store under **Installed**, marked **Described by you**. **Uninstall…** there keeps its settings and saved tokens; **Delete…** in Labs doesn't.
