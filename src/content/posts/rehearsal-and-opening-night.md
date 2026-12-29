---
title: "Rehearsal and opening night: a dev and prod pipeline for AI agents on GCP, step by step"
description: How to set up two GCP projects, one for dev and one for prod, with one GitLab pipeline. A merge to main deploys everything to dev, Agent Engine agents included. A version tag sends the same code to production. Every step, from an empty project.
pubDatetime: 2026-12-22T08:30:00Z
tags:
  - gcp
  - ci-cd
  - gitlab
  - agent-engine
  - agents
---

In my current project we ship a set of AI agents on Vertex AI Agent Engine, an admin web app, a few background workers, and some mock sites to test against. All of it lives in one repository, and all of it runs on Google Cloud.

For a while the question was simple: "how do I deploy this?". Then the real question showed up: "how do I deploy this **without breaking what customers are using right now**?".

This post is the answer we landed on, written as a recipe. If you start a new project tomorrow, you can follow it from top to bottom.

The short version:

- **Two GCP projects.** One for testing (I will call it `my-app-dev`), one for production (`my-app-prod`). They share nothing.
- **Merge to `main` means dev.** Every merge runs the checks, builds what changed, and deploys it to the dev project. The agents too.
- **A version tag means prod.** When you create a tag like `v1.4.0` on `main`, a new pipeline deploys that exact code to production.

I think of it like a theatre. Dev is the **rehearsal**: you run the show as often as you want, and if an actor forgets a line, nobody paid for a ticket. Prod is **opening night**: the same show, the same script, but now there is an audience. The tag is the moment the curtain goes up.

## Table of contents

## Why two projects and not one?

You can run dev and prod in one GCP project and tell them apart by name: `admin-dev`, `admin-prod`, and so on. I prefer two separate projects. Three reasons:

1. **A mistake in dev cannot touch prod.** Each project has its own service accounts, its own secrets and its own data. A bad script in dev has no permission to delete anything in prod, because it simply has no access there.
2. **Clean bills and quotas.** Every call to Gemini, every Cloud Run instance, every BigQuery query is billed to the project that ran it. You see at a glance what testing costs and what customers cost.
3. **The same code, two copies of the world.** Both projects are built from the same Terraform code. So dev looks like prod, only smaller. If it works in rehearsal, it should work on opening night.

The price is some duplication: two sets of secrets, two service accounts, two of everything. Terraform keeps that under control.

## What you will build

At the end, your pipeline behaves like this:

| What happened                          | Environment          | What runs                                         |
| -------------------------------------- | -------------------- | ------------------------------------------------- |
| A merge request is opened or updated   | none                 | Quality checks and tests only                     |
| A commit lands on `main` (a merged MR) | dev (`my-app-dev`)   | Checks, tests, then build and deploy what changed |
| A tag `vX.Y.Z` is created on `main`    | prod (`my-app-prod`) | Checks, tests, then a deploy button per service   |

There are nine steps. The first four happen once, in the GCP console and in GitLab. The rest are files in your repo.

## Step 1: create the two projects

Create both projects, link them to a billing account, and turn on the APIs you need. Do the same for each one:

```bash
for PROJECT in my-app-dev my-app-prod; do
  gcloud projects create "$PROJECT"
  gcloud billing projects link "$PROJECT" --billing-account=XXXXXX-XXXXXX-XXXXXX
  gcloud services enable --project="$PROJECT" \
    run.googleapis.com \
    cloudbuild.googleapis.com \
    artifactregistry.googleapis.com \
    aiplatform.googleapis.com \
    secretmanager.googleapis.com \
    iam.googleapis.com
done
```

Pick one region and use it everywhere. We use `europe-west1`. Mixing regions is a quiet source of "why can my service not find its image?".

## Step 2: give the pipeline its own service account

The pipeline needs an identity in each project to build and deploy. Create a service account called `ci-deployer` in **both** projects. It is the same name, but two different accounts: the dev one can only touch dev, the prod one can only touch prod.

These roles are a good starting point:

| Role                             | Why the pipeline needs it                                                                                                                        |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| `roles/cloudbuild.builds.editor` | Start a Docker build in Cloud Build                                                                                                              |
| `roles/artifactregistry.writer`  | Push the built image                                                                                                                             |
| `roles/run.developer`            | Point a Cloud Run service at a new image                                                                                                         |
| `roles/aiplatform.user`          | Create and update Agent Engine agents                                                                                                            |
| `roles/logging.logWriter`        | Write the build logs                                                                                                                             |
| `roles/iam.serviceAccountUser`   | Run builds and services "as" a service account. Grant it on `ci-deployer` itself and on each service's runtime account, not on the whole project |

It also needs to upload source code to the bucket Cloud Build reads from (`<project>_cloudbuild`), so give it object create and read rights on that one bucket.

Once it works, tighten it. In our project we replaced some broad roles with small custom roles that hold only the exact permissions the jobs use. Start working, then make it smaller.

Then create a key for each account and encode it, so it fits in a GitLab variable:

```bash
gcloud iam service-accounts keys create dev-key.json \
  --iam-account=ci-deployer@my-app-dev.iam.gserviceaccount.com
base64 < dev-key.json | tr -d '\n'
```

Do the same for prod. Then **delete the JSON files from your laptop**. They are passwords.

A note: a JSON key is the simplest path, and it is what we use. Workload Identity Federation lets GitLab log in to GCP **without any stored key**. It takes more setup, but if you start from zero, it is worth a look.

## Step 3: describe both projects with Terraform

Keep the infrastructure in the same repo, with one folder per environment:

```text
terraform/
  modules/   shared building blocks
  dev/       uses the modules with dev values
  prod/      uses the modules with prod values
```

Each folder keeps its state in a bucket inside its own project (for example `my-app-dev-tfstate`). Terraform creates the Cloud Run services, the runtime service accounts, the secrets, the image registry, and everything else that is not "a new version of the code".

One line here saved us a lot of pain. Terraform creates the Cloud Run services, but it **ignores the image**:

```hcl
resource "google_cloud_run_v2_service" "admin" {
  # ...
  lifecycle {
    ignore_changes = [
      client,
      client_version,
      template[0].containers[0].image,
    ]
  }
}
```

The pipeline owns the image. Terraform owns everything else. Without this, every `terraform apply` would roll the services back to whatever image is written in the Terraform files.

In our setup, the pipeline only **validates** Terraform. A person runs `terraform apply`, after reading the plan. Infra changes are rare and risky, so we keep a human in that loop.

## Step 4: set up GitLab

Three things to configure in your GitLab project.

**Environments.** In _Operate > Environments_, create `dev` and `prod`.

**One variable, two values.** In _Settings > CI/CD > Variables_, add a variable called `GCP_SA_KEY` **twice**:

- one with environment scope `dev`, holding the base64 dev key,
- one with environment scope `prod`, holding the base64 prod key, and marked **Protected**.

Mark both as **Masked and hidden**, so the key never shows in a job log. A job that runs in the `dev` environment only ever sees the dev key. A job in `prod` only sees the prod key.

**Protected tags.** In _Settings > Repository > Protected tags_, protect the pattern `v*` and choose who is allowed to create them. A protected variable is only given to pipelines on protected branches and tags. So only the people allowed to create a version tag can start a pipeline that holds the prod key. A random branch cannot reach production, even by accident.

## Step 5: let the trigger pick the environment

Now the repo. Create `.gitlab-ci.yml` and start with the part that decides everything: the `workflow` block.

```yaml
workflow:
  rules:
    - if: '$CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/'
      variables:
        ENV: "prod"
        PROJECT_ID: "my-app-prod"
    - if: '$CI_COMMIT_BRANCH == "main"'
      variables:
        ENV: "dev"
        PROJECT_ID: "my-app-dev"
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'

stages:
  - quality
  - test
  - build
  - deploy

variables:
  REGION: "europe-west1"
```

Read it from top to bottom. Is this a version tag? Then it is prod. Is this the `main` branch? Then it is dev. Is this a merge request? Then run the checks and nothing else. Anything else (a push to a random branch) starts no pipeline at all.

Every job below reads `ENV` and `PROJECT_ID`, so no job needs to know which environment it is in. **There is no "prod version" of any script.** The code that ran a hundred times in dev is the code that runs once in prod.

As the file grows, split it. Ours has a short root file that includes one file per service from `.gitlab/ci/`.

## Step 6: the merge request is the audition

The first two stages check the code. They run on merge requests, on `main` and on tags, so nothing reaches `build` without passing them:

```yaml
.check_rules: &check_rules
  - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
  - if: '$CI_COMMIT_BRANCH == "main"'
  - if: '$CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/'

python-quality:
  stage: quality
  image: python:3.12-slim
  script:
    - pip install --quiet uv
    - uv run --extra dev ruff check .
  rules: *check_rules
```

What we check, and what I would check in any new project:

- **Linting** (`ruff` for Python, the usual lint for Node apps).
- **Complexity limits.** A function with a cognitive complexity over 15 fails the build. It sounds harsh, but agent code grows fast, and this keeps it readable.
- **Type checking** (`ty` for Python, `tsc` for TypeScript).
- **Terraform validation** for both `dev` and `prod`: `terraform fmt -check`, then `init -backend=false` and `validate`. A broken infra change is caught before anyone runs `apply`.
- **Unit tests** for the agents, the services and the deploy scripts.

In GitLab, turn on _Pipelines must succeed_ in the merge request settings. Now a red check blocks the merge. This is the audition: you do not get on stage until you know your lines.

## Step 7: merge to main is the rehearsal

When a merge request is merged, a pipeline runs on `main` with `ENV=dev`. After the checks, it builds and deploys to dev, **without anyone pressing a button**.

### Log in once, reuse everywhere

Every deploy job starts the same way, so write it once as a hidden template:

```yaml
.gcp-auth:
  image:
    name: google/cloud-sdk:slim
    entrypoint: [""]
  before_script:
    - printf '%s' "$GCP_SA_KEY" | base64 -d > /tmp/sa.json
    - gcloud auth activate-service-account --key-file=/tmp/sa.json --quiet
    - gcloud config set project "$PROJECT_ID" --quiet
```

Because `GCP_SA_KEY` is scoped by environment, the same three lines log in to dev in a dev job and to prod in a prod job.

### Build with Cloud Build

We do not build Docker images on the GitLab runner. We send the folder to Cloud Build, in the same region, and it pushes the image to Artifact Registry. A short `deploy/cloudbuild.yaml` does the work:

```yaml
steps:
  - name: gcr.io/cloud-builders/docker
    entrypoint: bash
    args:
      - -ceu
      - |
        docker buildx create --name builder --driver docker-container --use
        docker buildx build \
          --platform=linux/amd64 \
          -t "${_IMAGE}" \
          --cache-from="type=registry,ref=${_CACHE_IMAGE}" \
          --cache-to="type=registry,ref=${_CACHE_IMAGE},mode=max" \
          --push \
          .
substitutions:
  _IMAGE: placeholder
  _CACHE_IMAGE: ""
options:
  logging: CLOUD_LOGGING_ONLY
```

The job tags each image with the **commit hash**, so every image points to exactly one commit:

```bash
IMAGE="${REGION}-docker.pkg.dev/${PROJECT_ID}/${IMAGE_REPO}/${SERVICE_NAME}"
TAGGED_IMAGE="${IMAGE}:${CI_COMMIT_SHORT_SHA}"
gcloud builds submit "$APP_DIR" \
  --config=deploy/cloudbuild.yaml \
  --region="$REGION" \
  --service-account="projects/${PROJECT_ID}/serviceAccounts/ci-deployer@${PROJECT_ID}.iam.gserviceaccount.com" \
  --substitutions="_IMAGE=${TAGGED_IMAGE},_CACHE_IMAGE=${IMAGE}:buildcache"
```

The `buildcache` image keeps the Docker layers between builds, so a small change builds in a minute, not ten.

### Deploy, then check that it really works

Deploying is two commands:

```bash
gcloud run services update "$CLOUD_RUN_SERVICE" \
  --region="$REGION" --image="$TAGGED_IMAGE" --quiet
gcloud run services update-traffic "$CLOUD_RUN_SERVICE" \
  --region="$REGION" --to-latest --quiet
```

But "the command finished" is not "the service works". So the job then reads the service status and fails unless the **new** revision is the one that is `Ready`. After that it calls the service: a `/health` endpoint for public services, and for private ones it checks that a direct call is refused and that the login wall (IAP) is in front. If any of this fails, the job turns red and you know right away.

### Only build what changed

Rebuilding every service on every merge is slow and wasteful. So each service lists the folders it cares about:

```yaml
.admin-dev-rules: &admin-dev-rules
  - if: '$CI_COMMIT_BRANCH == "main"'
    changes:
      - apps/admin/**/*
      - deploy/cloudbuild.yaml

build-admin-dev:
  extends: .gcp-auth
  stage: build
  environment: { name: dev, action: prepare }
  variables: { SERVICE_NAME: admin, APP_DIR: apps/admin, IMAGE_REPO: apps }
  script:
    - ./deploy/build.sh
  rules: *admin-dev-rules

deploy-admin-dev:
  extends: .gcp-auth
  stage: deploy
  environment: { name: dev }
  needs: [build-admin-dev]
  resource_group: deploy-dev-admin
  variables: { SERVICE_NAME: admin, CLOUD_RUN_SERVICE: admin, IMAGE_REPO: apps }
  script:
    - ./deploy/deploy.sh
  rules: *admin-dev-rules
```

If a merge only touches a worker, only that worker is built and deployed. The admin app is left alone.

Two small details in that snippet:

- `environment` is what tells GitLab which copy of `GCP_SA_KEY` to hand to the job. Forget it, and the job has no key.
- `resource_group` makes sure two pipelines never update the same service at the same moment.

## Step 8: the agents are services too

The agents are the main characters of this show, so they get their own job. It runs a Python script that uses the Vertex AI SDK. For each agent, the script checks if it already exists. If it does, it calls `vertexai.agent_engines.update(...)`. If not, it calls `vertexai.agent_engines.create(...)`. We run one engine per tenant, three deploys at a time, and after deploying the script checks the status of each one.

The agent settings for each environment live in the repo, in `deploy/config/agent.dev.env` and `deploy/config/agent.prod.env`. Secrets do not: those files only hold **references** to Secret Manager.

The dev job runs automatically when a merge changes the agent code or its dependencies:

```yaml
deploy-agents-dev:
  stage: deploy
  image: python:3.12-slim
  timeout: 90m
  environment: { name: dev }
  resource_group: deploy-agents-dev
  script:
    - pip install --quiet uv
    - uv run python deploy/deploy_agents.py --env dev --all --parallel 3 --update-only
    - uv run python deploy/deploy_agents.py --env dev --status --strict
  rules:
    - if: '$CI_COMMIT_BRANCH == "main" && $CI_PIPELINE_SOURCE == "push"'
      changes:
        - agents/**/*
        - pyproject.toml
        - uv.lock
        - deploy/deploy_agents.py
        - deploy/config/agent.dev.env
      when: on_success
    - if: '$CI_COMMIT_BRANCH == "main"'
      when: manual
      allow_failure: true
```

Three choices here are worth explaining:

- **The automatic run only updates.** With `--update-only`, it refreshes the agents that already exist and never creates new ones. Adding a new agent is a decision, not a side effect of a merge. For that, run the job by hand.
- **It is not allowed to fail quietly.** The automatic rule has no `allow_failure`. If it fails, `main` turns red. A red `main` means "the agents in dev are older than the code", and you want to know that right away.
- **It has a long timeout.** Agent Engine deploys take minutes per agent. The default job timeout is too short for several of them.

When the pipeline is green, dev runs the latest `main`, with the real Agent Engine and the real models. Test it there. That is the rehearsal.

## Step 9: the tag is opening night

The prod jobs are copies of the dev jobs with one difference in their rules:

```yaml
.deploy-prod-base:
  extends: .gcp-auth
  stage: deploy
  environment: { name: prod }
  rules:
    - if: '$CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/'
      when: manual
      allow_failure: true
  script:
    - ./deploy/build.sh
    - ./deploy/deploy.sh

deploy-admin-prod:
  extends: .deploy-prod-base
  resource_group: deploy-prod-admin
  variables:
    {
      SERVICE_NAME: admin,
      CLOUD_RUN_SERVICE: admin,
      APP_DIR: apps/admin,
      IMAGE_REPO: apps,
    }
```

`when: manual` turns each prod job into a **button**. In dev you want speed. In prod you want a person to say "go". The tag says **what** goes to production. The buttons say **when**, and **which parts**. If a release only changes the agents, press only the agents button, and everything else keeps running untouched.

Each prod job builds and deploys in one go. The prod project has its own image registry, so the image is built there, from the exact commit the tag points to. Before building, the job checks if that image already exists, so pressing the button twice does not build twice.

## How a release looks, day to day

With all of this in place, shipping a change is four moves:

1. **Open a merge request.** The checks run. Fix what is red.
2. **Merge it.** Dev updates itself: the services you touched, and the agents if you changed them.
3. **Test in dev.** Talk to the agents, click through the admin app, look at the logs.
4. **Tag it and press the buttons.**

```bash
git checkout main && git pull
git tag v1.4.0
git push origin v1.4.0
```

The tag must follow `vX.Y.Z` exactly. `v1.4` or `release-1` do not match the `workflow` rule, and start no production pipeline. Then open the pipeline in GitLab and press the deploy button for each part you want to release.

Nothing is deployed from a laptop. The pipeline is the only road to production. If it is not in `main` and not tagged, it is not in prod.

## Checklist for a new project

- Two GCP projects, same region, same APIs.
- A `ci-deployer` service account in each, with its key in a base64 variable.
- Terraform with `dev/` and `prod/` folders, and `ignore_changes` on the Cloud Run image.
- GitLab environments `dev` and `prod`, with `GCP_SA_KEY` scoped to each (prod one protected).
- Protected tags `v*`, and _Pipelines must succeed_ on merge requests.
- A `workflow` block that sets `ENV` and `PROJECT_ID` from the trigger.
- Checks that run on merge requests, `main` and tags.
- Dev jobs that build only what changed, deploy on their own, and check the result.
- An agents job with `--update-only` on auto, and a long timeout.
- Prod jobs that are the same jobs, with `when: manual`.

## Wrapping up

Before this setup, deploying felt like going on stage without a rehearsal. Now every change plays in dev first, with the real agents and the real cloud, and production only gets the version we have already watched work.

You do not need all nine steps on day one. Start with the two projects, the `workflow` block, and one service that deploys itself to dev on merge. Once you trust it, add the tag and the prod buttons. The rest is repeating the pattern for each service.
