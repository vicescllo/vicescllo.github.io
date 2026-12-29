---
title: "The bouncer at the door: why our pipeline rejects Python code that works"
description: Our python-quality job takes about half a minute and stops code that runs fine but is hard to read. What Ruff and complexipy check, why we need two complexity limits and not one, and how to add the same job to your repo.
pubDatetime: 2026-06-23T08:30:00Z
tags:
  - python
  - ci-cd
  - gitlab
  - code-quality
  - ai
---

You write a function. It works. The tests pass. You open a merge request, and the pipeline turns red:

```text
validate_order 18  ❌  FAILED
```

Nothing is broken. The pipeline is telling you something else: **this works, but the next person will suffer to read it.**

In our main project, the job that says this is called `python-quality`. I wanted to understand why we have it and whether it earns its place, so I read its history, looked at two weeks of pipelines, and checked what the research says. This post is what I found.

The short version:

- **It is a bouncer at the door.** It does not ask if your code works. That is the job of the tests. It asks if your code is fit to come in.
- **It runs two tools.** Ruff looks for mistakes and bad habits. complexipy looks for functions that are hard to follow.
- **It is cheap.** About half a minute, before the slow tests start.
- **It matters more now that AI writes a lot of our code.**

## Table of contents

## What the job does

This is the heart of the job, with the folder names simplified. The full version, ready to copy, is [further down](#how-to-add-it-to-your-repo):

```yaml
python-quality:
  stage: quality
  image: python:3.12-slim
  before_script:
    - pip install --quiet uv
  script:
    - uv run --extra dev ruff check agents apps deploy scripts
    - uv run --extra dev complexipy agents apps deploy --max-complexity-allowed 15
```

Two commands. If either one finds a problem, the job fails.

It runs on every merge request, on every merge to `main`, and on every release tag. It sits in the first stage, so when it fails, the tests do not start and nothing is built or deployed.

That order is on purpose. This job takes around 36 seconds. Our slowest test job takes around nine minutes. If there is a cheap reason to say no, you want to hear it first.

## Tool 1: Ruff, the spell checker

[Ruff](https://docs.astral.sh/ruff/) is a linter: a program that reads your code without running it and points at things that look wrong. Think of a spell checker, but for Python.

It has hundreds of rules, in groups, and you choose which groups you want. These are some of ours:

| Group         | What it catches                                                      |
| ------------- | -------------------------------------------------------------------- |
| `F`           | Real mistakes: a variable that does not exist, an import nobody uses |
| `B`           | Code that often hides a bug                                          |
| `S`           | Security problems                                                    |
| `ASYNC`       | Slow, blocking calls inside async code                               |
| `UP`          | Old ways of writing things that Python now does better               |
| `C901`, `PLR` | Functions that are too big or have too many paths                    |

Some of these look like style, but they are not. Take this line:

```python
response = requests.get(url)
```

It works every time you try it. But the `requests` library has no time limit by default. If the other server never answers, your program can wait **forever**. Ruff has a rule for it, [`S113`](https://docs.astral.sh/ruff/rules/request-without-timeout/), and the fix is one word:

```python
response = requests.get(url, timeout=10)
```

No test would catch that, because in your tests the server always answers.

## Tool 2: complexipy, the maze detector

The second tool, [complexipy](https://github.com/rohaquinlop/complexipy), gives each function a score for how hard it is to follow. Over 15, the job fails.

But wait. Ruff already has a complexity limit, `C901`, and ours is set to 10. Why have two?

Because they measure different things.

- **Cyclomatic complexity** (Ruff) counts the **paths** through a function. It is an idea from 1976, by Thomas McCabe, and it tells you roughly how many tests you need.
- **Cognitive complexity** (complexipy) measures how hard it is for a **person** to follow. G. Ann Campbell defined it at SonarSource, who say that the older number works [very well for testability, but not for maintainability](https://www.sonarsource.com/blog/cognitive-complexity-because-testability-understandability/).

The difference is easier to see than to explain. Here is one function:

```python
def price_level(kind):
    if kind == "single":
        return 1
    if kind == "double":
        return 2
    if kind == "triple":
        return 3
    if kind == "family":
        return 4
    return 0
```

And here is another:

```python
def total_price(bookings):
    total = 0
    for booking in bookings:
        if booking.active:
            for room in booking.rooms:
                if room.price:
                    total += room.price
    return total
```

I ran both tools on them:

| Function      | Cyclomatic (Ruff) | Cognitive (complexipy) |
| ------------- | ----------------- | ---------------------- |
| `price_level` | 5                 | 4                      |
| `total_price` | 5                 | **10**                 |

For Ruff they are the same. For your head they are not. The first one is a list: you read one line, forget it, and read the next. In the second one, by the time you reach the last `if`, you are holding four things in your memory.

That is what cognitive complexity counts. Each level of nesting costs more than the one before: 1 + 2 + 3 + 4 = 10. The first function is a corridor with four doors. The second one is a maze.

### Does it make a difference in real life?

This was my question too, so I looked at about two weeks of our pipelines. The job ran 110 times and failed 5 times.

One of those failures came from Ruff. **The other four came from complexipy**, in functions that Ruff had already accepted, with its limit of 10 paths. The worst one scored 29.

It is a small sample from one project, so do not read it as science. But for us the second limit is not a copy of the first one. It catches something the first one does not see.

## Where do 10 and 15 come from?

They are conventions, not laws of nature.

- **10** is the limit McCabe proposed. The American standards institute, NIST, later said the number had good evidence behind it, and that going up to 15 can be fine for some teams.
- **15** is the default in complexipy.

And does the cognitive score really measure what it promises? A [2020 study](https://arxiv.org/abs/2007.12520) compared it with about 24,000 human evaluations of code. A higher score went together with more time to understand the code, and with people rating it as harder. For whether people understood it **correctly**, the results were mixed.

So treat the number as a smoke alarm. It does not prove there is a fire. It tells you where to go and look.

## Why this matters more with AI

I use AI agents to write code every day, and I have [written about it](/posts/the-octopus-setup). They are fast, and what they write usually works. That is exactly the risk: when code works on the first try, nobody looks at it twice.

A [2026 study](https://arxiv.org/abs/2603.28592) looked at more than 300,000 commits written by AI in public repositories. It found that:

- Depending on the assistant, between 7.5% and 14.8% of the commits brought in at least one problem.
- About 89% of those problems were _code smells_: code that works, but is harder to maintain.
- Almost 23% of the problems they followed were still there in the latest version.

Code that works but is hard to maintain is exactly what tests do not see, and what this job is for.

There is also good news. An agent is very good at fixing this, because the error is so precise: this function, this score, this limit. So tell it to check its own work before it finishes. A few lines in your `CLAUDE.md` (or `AGENTS.md`) are enough:

```markdown
## Before you finish any Python change

Run these and fix what they report:

- `uv run --extra dev ruff check .`
- `uv run --extra dev complexipy . --max-complexity-allowed 15`

Fix the code. Do not add `# noqa` or `# complexipy: ignore`, and do not
raise the limits, unless I say so.
```

The last sentence is important. An agent that wants a green check will find the shortest way to it, and the shortest way is to switch off the alarm.

## How to fix a function that fails

Most of the time, one of these three is enough.

**1. Leave early.** Deal with the cases you do not want first, and the rest moves one level to the left:

```python
def total_price(bookings):
    total = 0
    for booking in bookings:
        if not booking.active:
            continue
        total += sum(room.price for room in booking.rooms if room.price)
    return total
```

It does the same, and the score goes from 10 to 6 with the version we use (complexipy 8.3), or to 3 with version 9.

**2. Take a piece out and give it a name.** If you need a comment to explain a block, that block probably wants to be a function.

**3. Use a table instead of many `if`s.** The `price_level` function above can be a dictionary with four entries.

And one thing **not** to do: cut a function in two random halves just to please the tool. Now there are two confusing functions, and the reader has to jump between them. The score is a hint, not the goal.

## How to add it to your repo

If your project is new, add everything on day one. It costs nothing.

If it already has a lot of code, do not turn on everything at once. You will get a thousand errors, and somebody will delete the job. We got there in three steps, over about a month: first the Ruff configuration, then a job for one part of the code, and then all of the Python code with both complexity limits. That last step came with a large refactor.

**Step 1.** Install the tools as development dependencies:

```bash
uv add --optional dev ruff complexipy
```

Commit the `uv.lock` file, so everybody uses the same versions. This is not a small detail: while writing this post I got two different scores for the same function, only because one project had a newer complexipy. You do not want the rules to change in the middle of a merge request.

**Step 2.** Configure Ruff in `pyproject.toml`. The Ruff docs suggest starting small, with `E` and `F`, and adding one group at a time:

```toml
[tool.ruff.lint]
select = ["E", "F", "B", "S", "C901"]
ignore = ["E501"] # long lines

[tool.ruff.lint.mccabe]
max-complexity = 10

[tool.ruff.lint.per-file-ignores]
"**/tests/**" = ["S101"] # tests are allowed to use assert
```

When you are comfortable, or if the project is new, this is the full set we use:

```toml
[tool.ruff]
line-length = 88
target-version = "py312"
exclude = [".venv", "node_modules", "notebooks"]

[tool.ruff.lint]
select = [
    "E", "W",  # basic style
    "F",       # real mistakes: unused or undefined names
    "I",       # sorted imports
    "C",       # simpler lists and dicts, and complexity (C901)
    "B",       # likely bugs
    "UP",      # modern Python
    "RUF",     # Ruff's own rules
    "PLC0415", # imports at the top of the file
    "PLR",     # too many branches, returns or statements
    "PLE",     # errors
    "SIM",     # code that can be simpler
    "ASYNC",   # async mistakes
    "S",       # security
    "PERF",    # slow patterns
    "PIE",     # small cleanups
]
ignore = [
    "E501",    # long lines
    "PLR0913", # too many arguments
    "PLR0917", # too many positional arguments
    "PLR2004", # numbers without a name
]

[tool.ruff.lint.mccabe]
max-complexity = 10

[tool.ruff.lint.pylint]
max-branches = 10
max-returns = 6
max-statements = 50

[tool.ruff.lint.per-file-ignores]
"**/tests/**" = ["S101", "PLR0915", "S105", "S106"]
"**/test_*.py" = ["S101", "PLR0915", "S105", "S106"]
```

We also ignore `S608`, which warns about SQL built from strings, because we put BigQuery table names in our queries. Leave it on unless you have the same reason.

**Step 3.** Deal with the old code. Many problems fix themselves with `ruff check --fix`. For the complex functions, complexipy can take a [snapshot](https://complexipy.com/diff-and-snapshots/), a photo of how things are today:

```bash
uv run complexipy . --snapshot-create --max-complexity-allowed 15
```

Commit the file it creates. From then on, the old functions are accepted as long as they do not get **worse**, and the new ones have to respect the limit. The mess stops growing on the first day, and you clean the rest little by little.

**Step 4.** Add the full job to `.gitlab-ci.yml`:

```yaml
stages: [quality, test]

python-quality:
  stage: quality
  image: python:3.12-slim
  variables:
    UV_FROZEN: "1"
    UV_CACHE_DIR: "$CI_PROJECT_DIR/.uv-cache"
  cache:
    key:
      files: [uv.lock]
    paths: [.uv-cache]
  before_script:
    - pip install --quiet "uv==0.12.18"
  script:
    - uv run --extra dev ruff check .
    - uv run --extra dev complexipy . --max-complexity-allowed 15
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == "main"'
    - if: '$CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/'
```

`UV_FROZEN` makes the job use exactly the versions in `uv.lock`. The cache saves downloading them each time. And `rules` says when it runs: on merge requests, on `main`, and on release tags. If you already have a `stages` line, add `quality` to it, before the tests.

**Step 5.** Make it count. In GitLab, turn on _Pipelines must succeed_ for merge requests. A check you can ignore is a suggestion.

## What it does not do

A green check does not mean good code. This job will not tell you that:

- the function does the wrong thing. That is for the **tests**.
- you passed text where a number was expected. That is for a **type checker**, which we run in a separate job.
- the design is wrong, or the name of a function lies. That is for a **person**.

But it does remove the boring part of the review. Nobody has to write "unused import" or "this is too nested" in a comment anymore. The machine says it, the same way for everybody, and nobody takes it personally. People can then talk about what matters: is this the right thing to build?

## Wrapping up

Tests ask: **does it work today?** This job asks: **can somebody change it in six months?** You need both, and the second question is the one everybody forgets when they are in a hurry.

If you only do one thing, run complexipy on your project tonight and look at the function with the highest score. You probably already know which one it is.
