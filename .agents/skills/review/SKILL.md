---
name: review
description: Use before opening or merging a StableBar pull request to run an independent cross-model review of the diff against StableBar's rules, architecture and edge cases.
---

# Review

Run an independent, read-only code review of the current branch before opening a pull request or
after a substantial fix. Catching concurrency races, state-machine edge cases, trust-boundary bugs
and missing surfaces locally saves review rounds on GitHub and gives a second model's perspective
without waiting on CodeRabbit's hourly limit.

## 1. Scope the diff

Find what the branch changes against the branch its pull request targets, `main` when there's no
pull request yet; set `base_ref` by hand for a stacked branch without one. Include uncommitted
edits and new files, which `git diff` leaves out until they're staged:

```sh
git fetch origin
base_ref=origin/$(gh pr view --json baseRefName --jq .baseRefName 2>/dev/null || echo main)
base=$(git merge-base "$base_ref" HEAD)
git status --short
git ls-files --others --exclude-standard
git diff --stat "$base"
git log --oneline "$base"..HEAD
```

Identify whether the diff touches any high-risk area in `.github/deep-review-paths` (private API,
updates, iCloud sync, uninstall, configuration loading, package secrets/fetching, `Info.plist`,
entitlements, workflows, scripts, release or package files) or changes more than 400 lines outside
`Tests/`, `scenes/`, `docs/` and `examples/`.

## 2. Delegate to an independent reviewer

Launch a fresh, **read-only** review agent with **no shared conversation history** from the session
that wrote the code.

- **Prefer a different model family** from the agent that authored the branch (for example, if
  Claude wrote the changes, delegate to Codex or Gemini; if Codex or Gemini wrote them, delegate to
  Claude or another family). Model diversity catches blind spots that a second pass from the same
  model repeats.
- **Keep the reviewer isolated and read-only.** Give it only the repository path, the base commit
  or branch, a one-sentence summary of the intended behavior, and the checklist below. Do not pass
  the authoring agent's reasoning or rationalizations.
- **Fallback when only one provider is available:** launch a fresh read-only subagent on the same
  model with no parent history, and note in the final report that the same model family was used.

## 3. Reviewer checklist

Instruct the reviewer to inspect the full diff (`git diff "$base"`), every new file that
`git ls-files --others --exclude-standard` lists, and the surrounding files and callers of every
modified symbol—not just the changed hunks. Check every category that applies:

1. **Correctness, concurrency and lifecycle**
   - Races across `async` suspension points or actor hops, stale completions arriving after state
     changes, cancellation or teardown, and ordering during quit, sleep, wake or screen changes.
   - Reference cycles and ownership: back-references to `BarStore` or another owner must be `weak`
     (never `unowned`).
   - Blocking I/O or system lookups must run through `BlockingWork.run`, never on Swift's shared
     cooperative pool.
2. **Security, privacy and workflow safety**
   - Private macOS API lives only in `Sources/StableBar/System/PrivateAPI.swift`, looked up at
     runtime without `@_silgen_name` or force-unwraps, turning off cleanly when absent.
   - Package, theme-link and bar-link trust boundaries hold (credentials, `url`/`headers`, numeric
     and payload bounds, protected wallpaper paths).
   - Workflows triggered by `pull_request_target` or `workflow_run` never check out or run the pull
     request's code, and no workflow interpolates a pull request's title, description or branch
     name into a shell command.
3. **Architecture and state machines**
   - No new stored properties on `BarStore`.
   - New or bug-fixed stateful decisions live in a type that conforms to `StateMachine`
     (`Sources/StableBar/System/StateMachine.swift`), usually a struct: one enum for its mode
     instead of separate `Bool`s, and a `mutating handle(_:)` that returns effects. Its file imports
     no UI framework and starts no tasks or timers; its owner performs the effects.
4. **Configuration compatibility and every surface**
   - Configuration changes are additive (or carry a migration and a test loading the old form).
   - Every surface in the "Hit every surface" section of `AGENTS.md` is updated: coding key and
     `stablebar.schema.json`, layers (includes, templates, profiles, package overrides), Settings
     and `ConfigurationEdits.swift`, plus `docs/` and `examples/`.
5. **Physical interactions (UI and motion changes)**
   - Targets react before the pointer arrives; dragged items lift and settle or glide back on
     cancel; user-driven motion uses interruptible springs (`Springs.swift` or SwiftUI springs),
     not fixed-length timers; Reduce Motion swaps movement for a short fade or highlight instead of
     dropping the cue; work the user waits for shows progress and failures appear on screen.
6. **Tests and comments**
   - Tests on the main actor never bound scheduling with wall-clock sleeps or short timeouts (use
     poll counts such as `awaitCondition`); git fixtures use a timeout of 60 seconds or more;
     purely visual changes rely on before/after scenes rather than UI tests.
   - Added or edited comments explain *why* in a line or two—never the story of the bug, issue or
     fix, never repeating the code or signature, and never using an issue/PR number in place of an
     explanation.

### Reviewer output bar

- Report only real bugs, broken invariants, security or trust-boundary flaws, missing surfaces, or
  CI/flakiness traps. Skip style preferences, speculative refactors, and checks already enforced by
  the compiler or `ArchitectureRulesTests`.
- Every finding must include `path:line`, severity (`critical`, `major`, or `minor`), the concrete
  failure scenario (trigger → broken state), and the minimal fix.
- If nothing meets that bar, say `No findings.` instead of inventing nits.

## 4. Triage findings and verify

Back in the authoring session, verify every finding against the actual code before editing:

- **Fix** each confirmed issue and add or extend a unit test when behavior is non-visual.
- **Decline** false positives with a concise code-grounded reason; do not apply changes blindly.
- **Re-check** after fixing: run `scripts/check.sh` (or `node --test .github/scripts/*.test.mjs`
  when only `.github/scripts` changed). If fixes were substantial or touched
  `.github/deep-review-paths`, run one more fresh review pass on the fix diff only.

## 5. Report

Summarize the review in chat (never commit review notes or scratch files to the repository):

- **Reviewer:** model and isolation mode (cross-model or same-model fallback).
- **Verdict:** clean, or `N` findings (`X` fixed, `Y` declined).
- **Findings table:** `path:line`, severity, short summary, and resolution (`fixed` or reason
  declined).
- **Verification:** checks and tests run after the final edit.
