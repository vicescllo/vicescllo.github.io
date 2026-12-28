---
title: "Blueprints for a finished house: from a GCP PoC to Terraform with Claude Code"
description: Your PoC works, but it was built by clicking in the console. How to use Claude Code to list what you have on Google Cloud, bring it into Terraform without breaking it, and split it into dev and prod. With a skill you can drop in your repo.
pubDatetime: 2026-12-28T08:30:00Z
tags:
  - gcp
  - terraform
  - claude-code
  - ai
---

A colleague asked me a question that I think many people have right now: "You use Terraform, right? Does Claude do all of it for you? I have to start using it and I have no idea about Terraform."

I asked around, and the best answer I got fits in two sentences: **ask Claude to make an inventory of everything you have, and import all of it into Terraform. Then split it into dev and prod.**

That is the right idea. But there are a few places where it can go very wrong, so this post is the long version: what it means, how to do it on Google Cloud, and a ready-made guide you can give to Claude so it does it properly.

The short version:

- **A PoC is a house built without blueprints.** It stands, but nobody can build a second one.
- **Importing means drawing the blueprints of the house you already have.** Nothing is rebuilt.
- **Claude draws, you sign.** It writes the code and reads the plans. You run every command that changes something.
- **You are done when Terraform says "No changes".** Then the same code builds prod.

## Table of contents

## Terraform in two minutes

Terraform lets you describe your cloud in text files. Instead of clicking "create bucket", you write this:

```hcl
resource "google_storage_bucket" "uploads" {
  name     = "my-app-uploads"
  location = "EUROPE-WEST1"
}
```

There are four words to learn:

| Word      | What it is                                                                                 |
| --------- | ------------------------------------------------------------------------------------------ |
| **Code**  | The `.tf` files. What you **want** to have                                                 |
| **State** | A file where Terraform writes down what it **manages**                                     |
| **Plan**  | A preview: "I would create this, change that, delete that other thing". It changes nothing |
| **Apply** | Doing what the plan said                                                                   |

The state is the one that surprises people. Terraform does not look around your project to see what is there. It only knows what is written in its state. If you have a bucket in Google Cloud but not in the state, then for Terraform **that bucket does not exist**, and it will try to create it.

Keep that in mind. It explains most of this post, and most of the disasters.

## When does a PoC need this?

A PoC (proof of concept) exists to answer "does this work?". Clicking in the console is fine for that. I would not start a two-day experiment with Terraform.

The moment to change is when you hear one of these:

- "We need the same thing in **production**."
- "Who created this service account, and can I delete it?"
- "It works in the PoC but not in the new project, and we don't know what is different."
- "Someone else is joining the project."

In all of them, the problem is the same: the knowledge about your infrastructure lives in somebody's memory. Terraform moves it to the repo, where people can read it, review it and run it again.

## Do you have to import everything?

No. Google's own [Terraform best practices](https://docs.cloud.google.com/docs/terraform/best-practices/operations) say to avoid importing existing resources where possible, and to do it when deleting and creating them again would be too costly.

So ask one question about each thing: **what do I lose if I delete it and let Terraform create it again?**

- **You lose data, or people notice.** A database, a bucket with files, a service people are using. Import it.
- **You lose nothing.** An empty queue, a test service. Creating it again can be simpler.
- **Nobody knows what it is.** Do not import it, and do not delete it yet. Write it down and ask.

For a working PoC, importing most of it is usually the calm option, because nothing stops while you do it.

## First, the scary story

In early 2026 a developer, Alexey Grigorev, was using Claude Code and Terraform on AWS. He later wrote an honest [post-mortem](https://aishippingblog.com/p/how-i-dropped-our-production-database), and everyone should read it before starting. In short:

1. He had changed computers, and the state file was still on the old one. So Terraform believed that nothing existed, and began creating everything again.
2. He stopped it halfway, and asked the agent to clean up the duplicates.
3. An older state file came into play, one that described the **real** production platform.
4. The agent ran `terraform destroy`. The database went away, and so did its automatic snapshots.

AWS support found a copy on their side and brought the data back about a day later. He was lucky.

Notice that Terraform worked as designed, and the agent did something that looked reasonable. What was missing were the limits around them. So, before any import, set up these four:

1. **The state lives in a bucket**, not on a laptop, and the bucket keeps old versions.
2. **The agent has a read-only account.** It can look at the project, but not change it.
3. **A person runs every `apply`**, after reading the plan.
4. **Data has a backup that Terraform does not manage.** If Terraform can delete the backup too, it is not a backup.

## The guide for Claude

I wrote all the steps and rules as a **skill**: a folder with instructions that Claude Code loads when the task fits. It has four files:

| File                                                                                                     | What it does                                                                   |
| -------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| [`SKILL.md`](https://vicescllo.github.io/skills/gcp-terraform-import/SKILL.md)                           | The guide: phases, rules, and the points where it must stop and ask you        |
| [`guard.sh`](https://vicescllo.github.io/skills/gcp-terraform-import/scripts/guard.sh)                   | A hook that blocks `terraform apply`, `gcloud ... delete` and similar commands |
| [`check-plan.sh`](https://vicescllo.github.io/skills/gcp-terraform-import/scripts/check-plan.sh)         | Reads a plan and fails if it would create or delete something it should not    |
| [`settings.example.json`](https://vicescllo.github.io/skills/gcp-terraform-import/settings.example.json) | The Claude Code permissions, and the line that turns the hook on               |

To install it, run this in the root of your repo. You need `jq` and Terraform 1.7 or newer:

```bash
BASE=https://vicescllo.github.io/skills/gcp-terraform-import
DEST=.claude/skills/gcp-terraform-import
mkdir -p "$DEST/scripts"
for FILE in SKILL.md settings.example.json scripts/guard.sh scripts/check-plan.sh; do
  curl -fsSL "$BASE/$FILE" -o "$DEST/$FILE"
done
```

Read the files before you use them, as you should with anything you download. Then copy the contents of `settings.example.json` into `.claude/settings.json` (if you already have one, merge them).

If you use another tool, such as Codex or Antigravity, `SKILL.md` is plain text. Give it to your agent as instructions. The hook and the settings are only for Claude Code.

### Why a hook, if there are permissions?

Because permission rules look at how the command is written. `Bash(terraform apply *)` stops `terraform apply`. But Terraform also accepts `terraform -chdir=terraform/prod apply`, and that text does not start the same way. The [Claude Code docs](https://code.claude.com/docs/en/permissions) warn about this kind of gap, with `git -C` as the example. The hook reads the whole command, so it catches both.

A hook is not a wall either. It is there to catch accidents. The real limit is the read-only account.

### Give Claude a read-only account

The end of `SKILL.md` has the commands to create a service account called `tf-reader`, which can read the project and nothing else. Then you start Claude like this:

```bash
gcloud auth application-default login
export CLOUDSDK_AUTH_IMPERSONATE_SERVICE_ACCOUNT=tf-reader@my-app-dev.iam.gserviceaccount.com
export GOOGLE_IMPERSONATE_SERVICE_ACCOUNT=tf-reader@my-app-dev.iam.gserviceaccount.com
claude
```

The first variable is for `gcloud`, and the second one is for Terraform. Now, if Claude tries to delete something, Google says no. You run the applies in another terminal, with your own account.

Then ask for it:

```text
Use the gcp-terraform-import skill. The PoC is in the project my-app-dev,
region europe-west1. Only our team uses it, so it will become dev.
Start with phase 0 and stop where the guide says to stop.
```

The rest of the post explains what happens next, so you know what you are approving.

## Step 1: the inventory

"Ask Claude to check the repo" is only half of the inventory. There are two lists, and you need both:

- **The repo** shows what your code _uses_: bucket names, queues, secrets, `gcloud` commands in old scripts.
- **Google Cloud** shows what _exists_, including what someone created by hand in March and never wrote down.

For the second one, Google has a service called Cloud Asset Inventory. One command lists almost everything in a project:

```bash
gcloud asset search-all-resources --scope=projects/my-app-dev \
  --format=json > inventory/resources.json
```

_Almost_ everything: it does not cover every type of resource. That is why the guide also checks which APIs are turned on, and looks into those with nothing listed.

Claude compares both lists and writes a table with a decision for each row: import it, skip it, only read it, or ask about it. The most useful rows are the ones that appear in **only one** list. Something in Google Cloud that the code never mentions may be garbage, or may be the piece everybody forgot.

**Your job here:** read the table. It is the most important review of the whole process, and you do not need to know Terraform to do it.

### Not everything belongs in Terraform

This part is easy to miss. Several systems touch your project, and each thing should have **one** owner:

| Thing                                             | Owner                    |
| ------------------------------------------------- | ------------------------ |
| Services, buckets, queues, databases, permissions | Terraform                |
| Which version of your code is running             | Your deploy pipeline     |
| The name of a secret, and who can read it         | Terraform                |
| The **value** of a secret                         | You, by hand             |
| The data                                          | Your app                 |
| Things Google creates for itself                  | Nobody. Leave them alone |

If two systems own the same thing, they fight. The classic case: your pipeline deploys a new image, and the next `terraform apply` puts the old one back. I explained the fix for Cloud Run in [the post about dev and prod](/posts/rehearsal-and-opening-night).

## Step 2: import, in small batches

First, a bucket for the state. Then Claude writes `import` blocks. Each one says "this thing in the code is that thing in the cloud":

```hcl
import {
  to = google_storage_bucket.uploads
  id = "my-app-dev/my-app-uploads"
}
```

And Terraform can write the first draft of the code for you:

```bash
terraform plan -generate-config-out=generated.tf
```

HashiCorp still calls this [experimental](https://developer.hashicorp.com/terraform/language/import/generating-configuration), and the draft is ugly. It is full of empty values and fixed names. Cleaning it is boring, repetitive work, which is exactly what you want to give to an AI.

Google has its own tool too, [`gcloud beta resource-config bulk-export`](https://docs.cloud.google.com/docs/terraform/resource-management/export), which exports a whole project at once. It is in preview and does not support every type. I prefer import blocks: they live in the repo, you can review them, and you see the effect in the plan before anything happens.

Go one group at a time: service accounts, then storage, then secrets, and so on, with permissions last. Ten resources are easy to review. Two hundred are not.

### The number you want to see

After each batch, look at one line in the plan:

```text
Plan: 10 to import, 0 to add, 0 to change, 0 to destroy.
```

This is how to read it, even if you never touched Terraform before:

- **to import**: what you asked for. Good.
- **to add**: Terraform wants to create something. During an import, this is suspicious. It probably exists already, and the import is missing.
- **to change**: the code does not match reality. Ask Claude to explain each one. Some are harmless, such as a protection flag that only exists inside Terraform.
- **to destroy**: **stop**. Do not apply. There is no good reason to destroy anything while importing.

If something does not match, fix the **code**, not the cloud. You are drawing the house as it is. If a window is in a strange place, draw it there. You can move it later, as a separate change.

`check-plan.sh` checks this for you and fails if there is anything to add or destroy. When it is clean, you apply, plan again, and Terraform should answer:

```text
No changes. Your infrastructure matches the configuration.
```

That sentence is the finish line. Your blueprint matches the house.

### Three traps

**Permissions.** Terraform has several ways to manage access. One of them, `google_project_iam_policy`, replaces **all** the permissions in the project with the ones in your file. Forget one, and you can lock everybody out. The guide only uses `_iam_member`, which adds one permission and leaves the rest alone.

**Secrets.** In a PoC, it is common to have an API key as a plain environment variable. If you import that service, the key ends up in your code, and from there in git. Move it to Secret Manager first, and change the key.

**"Just ignore it".** Terraform has an option, `ignore_changes`, to stop looking at a field. It is right when another system owns that field, like the image. It is wrong when the AI adds it only to make the plan look clean. If you see it in a review, ask why.

## Step 3: dev and prod

Now you have one environment in Terraform. Which one is it?

- If only your team uses the PoC, **the PoC becomes dev**. Prod will be a new, clean project.
- If customers already use it, **the PoC becomes prod**, and dev is the new one.

Use two Google Cloud projects, and one folder for each:

```text
terraform/
  modules/   the shared design
  dev/       the design with dev values, and its own state
  prod/      the design with prod values, and its own state
```

A **module** is a piece of Terraform you can use more than once. The design of the house goes there, and each folder says what is different: the project, the size, who has access.

Separate folders with separate states are also what [Google recommends](https://docs.cloud.google.com/docs/terraform/best-practices/root-modules), instead of the Terraform feature called workspaces. A mistake in `dev/` cannot touch prod, because `dev/` does not know that prod exists.

### Moving without destroying

One more surprise. If you move a resource into a module, its name changes. Terraform thinks the old one is gone and a new one appeared, so it plans to **delete and create**. For a database, that is a very bad day.

The solution is a `moved` block:

```hcl
moved {
  from = google_storage_bucket.uploads
  to   = module.storage.google_storage_bucket.uploads
}
```

It says "this is the same thing, with a new name". The plan goes back to zero changes. The guide asks for one for every resource that moves.

### Building prod

This is the reward. In prod you import **nothing**. The project is empty, so Terraform builds the house from the blueprints.

It goes in order: first the APIs, accounts and storage, then you add the secret values by hand, then the services. And there are things Terraform will not do for you: copy data, set DNS records, ask Google for more quota. The guide makes Claude list them, so they are not a surprise on launch day.

It is also the real test. Everything someone did by hand and forgot will fail here, in an empty project, where nobody gets hurt.

## After that: no more clicking

From now on, the console is for looking. If someone changes something by hand, the blueprint is wrong again. This is called **drift**, and you can check it every night:

```bash
terraform plan -detailed-exitcode
```

It returns `0` if everything matches, `2` if something changed, and `1` if there was an error. Put it in a scheduled pipeline, and you will know the next morning.

## So, does Claude do all of it?

It does most of the **typing**: the inventory, the import blocks, the cleaning, the modules. That is the part that made people put this off for months.

It does not do the **deciding**. What is garbage and what is important, who should have access, whether to press the button: that is yours. You do not need to be a Terraform expert to begin, but you do need to be able to read a plan. If you take one thing from this post, take this: **zero to destroy, or you do not apply.**

## Checklist

- State in a bucket with versions, one per project.
- A read-only account for Claude, and the hook turned on.
- A backup of your data that Terraform does not manage.
- An inventory from both the repo and Google Cloud, reviewed by a person.
- Small batches, each ending in "No changes".
- `moved` blocks when you create modules.
- Prod created from the same code, in its own project.
- A nightly check for drift.

Start with one small thing. Pick a bucket, import it, and get to "No changes". After that, the rest is the same step many times, and Claude is very patient with that.
