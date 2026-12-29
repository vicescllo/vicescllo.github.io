---
title: "The Octopus: one AI agent with many arms (Claude Code, Codex and Antigravity)"
description: My "octopus" setup. How I let Claude Code hand work to Google Antigravity (agy) through a skill, why Codex is my backup worker, and how to flip the setup so Antigravity is the boss and Claude does the work.
pubDatetime: 2026-12-17T08:30:00Z
ogImage: ../../assets/images/post_octopus/octopus-image.png
tags:
  - ai
  - claude-code
  - antigravity
  - codex
  - agents
---

I pay for more than one AI coding tool. For a long time I used them one at a time: open Claude Code, work, close it, maybe open Antigravity later for a second look.

Then I saw that each of these tools can run **without a chat window**, from one shell command. That means one agent can call another one, like a manager handing a ticket to a teammate. This post explains how I set that up, and how you can mix the tools in any direction.

The short version:

- **One agent is the orchestrator.** It reads the plan, splits the work, and checks the results.
- **The other agents are workers.** They get one small, clear task, do it, and report back.
- **Any of the three can play either role.** Claude Code, Codex and Antigravity all have a headless mode.

I call this setup **the Octopus**. The head is the orchestrator: it does the thinking. Each arm is a worker that reaches into a different pool of tokens: one arm into my Gemini quota through Antigravity, one into my OpenAI quota through Codex, one into my Claude quota. When one arm runs dry, the head just uses another.

![An orange octopus labeled Claude as the head. Its blue arms, labeled Antigravity, and green arms, labeled Codex, each hold a terminal, a task list, code or a git branch.](@/assets/images/post_octopus/octopus-image.png)

## Table of contents

## Why bother?

Three reasons made this worth it for me:

1. **Save tokens where they are expensive.** Planning and reviewing need the strongest model. Typing out boilerplate does not. I let Claude do the thinking and hand the typing to Antigravity, which uses a different quota.
2. **A second pair of eyes.** A model from another company makes different mistakes. When Gemini reviews code that Claude wrote (or the other way around), it catches things the first model missed.
3. **A backup when one tool is down.** Quotas run out. When Antigravity stops for the day, the same task goes to Codex and work continues.

This idea is not mine alone. Flavio Copes wrote a [detailed guide on calling `agy -p` from Claude Code or Codex](https://flaviocopes.com), with benchmarks and gotchas. I recommend reading it. Here I focus on how I use it day to day, and on the combinations beyond "Claude calls Gemini".

## The key trick: every CLI has a headless mode

"Headless" means you give the tool one prompt on the command line, it does the job, prints the answer, and exits. No chat, no clicking "approve". That is what lets one agent call another.

Here is the same idea in all three tools:

| Tool        | Read-only (just look and answer)         | Allowed to edit files                           |
| ----------- | ---------------------------------------- | ----------------------------------------------- |
| Antigravity | `agy -p "..." --mode plan`               | `agy -p "..." --mode accept-edits`              |
| Claude Code | `claude -p "..." --permission-mode plan` | `claude -p "..." --permission-mode acceptEdits` |
| Codex       | `codex exec "..." --sandbox read-only`   | `codex exec "..." --sandbox workspace-write`    |

And how to continue the same conversation with a follow-up:

| Tool        | Follow up on the last run                                 |
| ----------- | --------------------------------------------------------- |
| Antigravity | `agy -p "..." --continue` (or `-r <conversation-id>`)     |
| Claude Code | `claude -p "..." --continue` (or `--resume <session-id>`) |
| Codex       | `codex exec resume --last "..."`                          |

All three can also print JSON (`--output-format json` for agy and Claude, `--json` for Codex), so the orchestrator can read the answer like data instead of guessing from text.

Once you know these six commands, every combination in this post is just "agent A runs agent B's command in its shell".

## My setup: Claude Code is the boss, Antigravity does the work

I spend most of my day in Claude Code, so it is my orchestrator. The setup has two parts: a few lines in my global `CLAUDE.md` that say **when** to delegate, and a skill that says **how**.

### Part 1: the rules in CLAUDE.md

`~/.claude/CLAUDE.md` is loaded into every Claude Code session. Mine has a short section like this:

```markdown
# Delegating work to Antigravity (`agy`)

`agy` runs headlessly with its default model; delegating implementation
to it saves Claude tokens. The how-to is in the `agy-delegate` skill:
load it before delegating.

## When to delegate

- The user says "use agy" / "use antigravity" for a task.
- While executing an approved plan: delegate the mechanical tasks
  (code from a clear spec, boilerplate, repetitive edits, tests from
  a defined behavior, renames) to agy.
- Keep for Claude: reading the plan, deciding what to delegate,
  unclear design decisions, reviewing agy's diff.

## Don't delegate

Destructive or outward-facing actions (git push, deploys, deleting
data), secrets, and anything I asked Claude to do itself.
```

The important line is the split of jobs. Claude keeps the parts that need judgment. Agy gets the parts that are clear enough to write down in one prompt.

### Part 2: the `agy-delegate` skill

A skill is a Markdown file that Claude loads only when it needs it. Mine lives in `~/.claude/skills/agy-delegate/SKILL.md`. These are the parts that matter most.

**Write a self-contained prompt.** Agy does not see the Claude conversation. So the prompt must include everything: the task, the files to touch, the relevant part of the spec, the project rules, and the command to check the work (tests or lint).

**Keep token use low.** This was the biggest lesson. Each agy step re-sends the whole conversation so far, and every file it opens stays in that conversation. My early runs reached 150k–300k tokens per step and up to 2.5 million tokens for one task. The Gemini quota is a daily pool, and when it runs out, agy stops for about a day. So the skill tells Claude to:

- Paste the exact code agy needs (with paths and line numbers) and name the only files it may open. Add: _"Do not explore the repo; read only these files."_
- Keep each task small: one clear change in 1–3 files, about 5 steps.
- Use `--effort low` for simple edits like renames.
- Not let agy run the whole test suite in a loop. Claude runs the tests afterwards.

**One task at a time** is a single command from the repo root:

```bash
agy -p "<self-contained prompt>" --mode accept-edits
```

**Several tasks in parallel** is where it gets fun. If two tasks touch different files and do not depend on each other, they can run at the same time. But two agents editing the same folder will step on each other. So I wrote a tiny script, `agy-run`, that gives each task its own [git worktree](https://git-scm.com/docs/git-worktree) (a separate copy of the repo on its own branch):

```bash
agy-run 1.2-add-endpoint /path/to/prompts/1.2-add-endpoint.md
```

The script:

1. Creates a worktree on a branch called `agy/<task-id>`, starting from my current code (including uncommitted changes).
2. Runs `agy -p ... --mode accept-edits --output-format stream-json` inside it.
3. Writes a log file per task to `/private/tmp/agy-runs/`.

A second script, `agy-status -w`, reads those logs and shows one live line per task: running or done, how long, and the last tool it used. I keep it open in a terminal tab while Claude starts up to three tasks at once.

**Always review.** When a task finishes, Claude looks at the diff in the worktree. If it is good, it applies the diff to the main folder and deletes the worktree. If not, it fixes it, sends a tighter prompt, or does the task itself. Then it runs the tests in the main folder. Only after that does it tick the task off.

This is the rule I care about most: **the worker's "done" is not the same as "done"**. Agy can exit with success and still have done the wrong thing. The orchestrator always checks.

### Codex as the backup worker

The same skill has a fallback. If agy is not installed, hits a quota or login error, or fails twice on the same task, Claude sends the same prompt to Codex instead:

```bash
codex exec "<same prompt>" --sandbox workspace-write \
  -o /path/to/codex-last.md < /dev/null
```

Two details that cost me some time:

- `< /dev/null` closes the input. Without it, Codex can add whatever is piped into it to your prompt.
- `-o` saves Codex's final message to a file, so Claude can read the summary.

For read-only work it is `--sandbox read-only`, and `codex exec resume --last "..."` is the follow-up. Claude also tells me in its report when a task went to Codex, so I know which quota was used.

### Bonus: reviewers on Antigravity

Some of my review skills start several "reviewer" agents, each looking at the code or a design doc from a different angle (structure, style, simplicity, and so on). By default these would be more Claude sub-agents. I changed that: each reviewer is now a read-only `agy -p` call with a fast model, up to five in parallel. Claude then does the final step itself: it merges the findings, removes duplicates, and writes the report.

This works well because reviews are read-only. There is no diff to merge, so there is nothing that can go wrong in my repo. As a safety check, Claude compares `git status` before and after.

## Flip it: any agent can be the head

Nothing in this setup is special to Claude. The orchestrator just needs a shell and a set of instructions. So all of these work:

| Orchestrator | Worker(s)   | When I would use it                                                     |
| ------------ | ----------- | ----------------------------------------------------------------------- |
| Claude Code  | Antigravity | My default. Claude plans and reviews, Gemini writes the code.           |
| Claude Code  | Codex       | Fallback when Antigravity is out of quota, or for a GPT second opinion. |
| Antigravity  | Claude Code | You live in Antigravity but want Claude to review a tricky diff.        |
| Antigravity  | Codex       | Same, with a GPT model as the reviewer.                                 |
| Codex        | Antigravity | Flavio's guide covers this one with real runs.                          |
| Codex        | Claude Code | You live in Codex and want Claude's opinion before merging.             |

The recipe is the same every time:

1. Put the "when to delegate" rules where the orchestrator reads them (`CLAUDE.md` for Claude, `AGENTS.md` for Codex, your rules or `GEMINI.md` for Antigravity).
2. Put the "how" in a skill the orchestrator can load (`~/.claude/skills/` for Claude, `~/.agents/skills/` for Codex, `~/.gemini/skills/` or the project's `.agents/` folder for Antigravity).
3. Use the worker's headless command from the table above.

### Example: Antigravity calls Claude Code for a review

Here is a small skill you could drop into Antigravity's skills folder. It asks Claude Code for a read-only review and returns JSON:

````markdown
---
name: ask-claude
description: Get a read-only second opinion or code review from Claude Code. Use before merging a risky change, or when stuck on a bug.
---

# Ask Claude Code for a review

Run from the repo root:

```bash
claude -p "<question, the files to read, and: do not edit files or run commands>" \
  --permission-mode plan \
  --output-format json
```

## Rules

- The prompt must stand on its own: Claude Code cannot see this conversation.
- Read the answer from `.result`. If `.is_error` is true, report it instead of guessing.
- Never ask Claude Code to edit files from here. Apply changes yourself, then ask again if needed.
````

And the Codex version, as a worker for either Claude or Antigravity:

```bash
codex exec "<question, files to read, do not edit>" \
  --sandbox read-only \
  -o /tmp/codex-review.md < /dev/null
```

## Rules that work for any combination

After a few weeks of this, these are the rules I would give anyone:

- **The worker knows nothing.** It does not see your conversation, your plan or your earlier decisions. Write every prompt like an email to a smart new colleague.
- **Small tasks.** One clear change in a few files. Big vague tasks burn tokens and come back wrong.
- **Read-only by default.** Only give edit rights when the task is to edit. Never give push, deploy or delete rights to a worker.
- **Do not trust the exit status.** A worker can say "success" and still have done nothing useful. Flavio found that agy even reports success when it was blocked from running a command it wanted. Check the diff, the JSON and the tests.
- **Separate copies for parallel work.** Use git worktrees (or separate clones) so workers never edit the same files.
- **Sandboxes can get in the way.** Agy needs to open a local port and write logs in `~/.gemini/`, so it fails inside a locked-down shell. Allow it to run outside the sandbox, but only for that command.
- **Watch the clock.** High-effort models can take minutes. Set a timeout that fits (for agy, `--print-timeout`) instead of letting the orchestrator wait forever.
- **Keep the orchestrator in charge.** Do not let workers call more workers. One level is easy to follow; three levels is a mess you cannot debug.

## A word on the terms of service

Each of these tools comes with a subscription and its own rules. The safe pattern is the one in this post: call the **unmodified** official CLI and let it run its own loop, its own login and its own tools. Do not pull login tokens out of a tool or use it as a raw model API for another agent. Google says this clearly for Antigravity, and Flavio's guide links to the exact clause. Check the current terms of each tool before you automate around your account.

## Wrapping up

The tools are not competing for my attention anymore. They work as one octopus: the head plans and checks, the arms do focused jobs, and when one arm runs out of tokens, another one picks up the work.

If you want to try it, start small: add a read-only "ask the other model for a review" skill to the tool you already use. Once you trust it, give it a simple editing task. Then try running two in parallel.
