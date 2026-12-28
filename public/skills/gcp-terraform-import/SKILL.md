---
name: gcp-terraform-import
description: Bring an existing Google Cloud project (a PoC built by hand) under Terraform without breaking it, then split it into dev and prod. Use when asked to create Terraform for GCP resources that already exist, import a project into Terraform, make an asset inventory for Terraform, or add a prod environment to a PoC.
---

# Import a GCP project into Terraform

Goal: Terraform code that describes what already runs, proven by a plan with no changes. Then the same code builds a second environment.

You write code and read plans. **The human runs everything that changes GCP or the state.**

## Hard rules

1. Never run `terraform apply`, `destroy`, `import`, `state rm|mv|push`, `force-unlock` or `init -migrate-state`. Never run a `gcloud`, `bq` or `gsutil` command that creates, changes or deletes. Write the exact command and ask the human to run it.
2. If a command is blocked or permission is denied, stop and say so. Do not look for another way to do it.
3. If the plan wants to **create** something you believe exists, stop. The state is missing, the backend is wrong, or the import is missing. Never delete the "duplicate".
4. If the plan wants to **delete or replace** something, stop. Fix the code until it does not. Never hide it with `ignore_changes` just to get a clean plan.
5. Never print, write or commit a secret value. Refer to secrets by name.
6. Work on one environment at a time. Before each plan, say which project and which state bucket it uses.
7. Do not guess an import ID or an argument. Read the "Import" section of that resource in the Google provider docs, for the pinned provider version.
8. Do each phase in order. At each **STOP**, show the result and wait for the human.

## Phase 0: ask and check

Ask the human:

- The project ID of the PoC, and its main region.
- Who uses the PoC today? If only the team does, it becomes **dev**. If real customers do, it becomes **prod**, and dev is the new empty project.
- Does a project for the other environment exist already? Is it empty?
- Is there any Terraform already, in this repo or elsewhere? Where is its state?
- How is code deployed today (CI pipeline, `gcloud run deploy`, a console)?

Check:

- `terraform version` is 1.7 or newer.
- `gcloud config get project` and `gcloud config get auth/impersonate_service_account`. You should be running as a read-only service account. If not, give the human the setup at the end of this file.
- `git status` is clean. Work on a new branch.
- `.gitignore` contains `.terraform/`, `*.tfstate`, `*.tfstate.*`, `*.tfplan`, `generated*.tf` and `inventory/`. `.terraform.lock.hcl` must be committed, so do not ignore it.

**STOP.** Confirm the answers and which project becomes which environment.

## Phase 1: inventory

Two lists are needed. The repo shows what the code **uses**. GCP shows what **exists**. Neither is enough alone.

**From GCP:**

```bash
mkdir -p inventory
gcloud asset search-all-resources --scope=projects/PROJECT_ID \
  --format=json > inventory/resources.json
gcloud asset search-all-iam-policies --scope=projects/PROJECT_ID \
  --format=json > inventory/iam.json
gcloud services list --enabled --project=PROJECT_ID \
  --format="value(config.name)" > inventory/services.txt
jq -r '.[].assetType' inventory/resources.json | sort | uniq -c | sort -rn
```

Cloud Asset Inventory does not cover every resource type, and new resources can take a while to show up. For each enabled API with no matching asset, run that product's own `list` command.

**From the repo:** search the code, Dockerfiles, CI files, scripts, `.env.example` files and notebooks for:

- Google client libraries, and the bucket, dataset, topic, queue, database and secret names they use.
- `gcloud`, `bq` and `gsutil` commands. These are the infrastructure someone made by hand.
- Environment variables that hold resource names, URLs, project IDs or regions.
- Hardcoded project IDs. Each one must become a variable before a second environment can work.

Do not open `.env` or key files. When you describe a Cloud Run service, list variable **names** only:

```bash
gcloud run services describe SERVICE --region=REGION --project=PROJECT_ID --format=json |
  jq '[.spec.template.spec.containers[].env[]? | {name, from_secret: (.valueFrom != null)}]'
```

Write `terraform/INVENTORY.md`, one row per resource:

| Resource | Type | Region | In GCP | In repo | Holds data | Decision | Reason |
| -------- | ---- | ------ | ------ | ------- | ---------- | -------- | ------ |

`Decision` is one of:

- **import**: real, in use, and Terraform will own it.
- **reference**: owned by someone else (shared VPC, another team). Read it with a `data` block.
- **skip**: made and managed by Google, or owned by the pipeline or the app. See the ownership table.
- **retire**: looks unused. Only the human decides, and nothing is deleted during this work.

Mark these for the human: in the repo but not in GCP, in GCP but not in the repo, a secret stored as a plain environment variable, a service running as the default Compute Engine service account, public access (`allUsers`), and roles `owner` or `editor` on a service account.

### Who owns what

| Thing                                                                                                                                              | Owner                        |
| -------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------- |
| Services, buckets, datasets, queues, databases, service accounts, IAM, enabled APIs                                                                | Terraform                    |
| Container image of a Cloud Run service, agent versions, function source                                                                            | The deploy pipeline          |
| The secret (its name and who can read it)                                                                                                          | Terraform                    |
| The secret **value**                                                                                                                               | The human, outside Terraform |
| Rows, files, documents, and tables the app creates while running                                                                                   | The app                      |
| Google service agents (`service-NUMBER@gcp-sa-...`), `*_cloudbuild` and `gcf-*` buckets, `_Default` and `_Required` log sinks, Cloud Run revisions | Google. Skip them            |

**STOP.** Show `INVENTORY.md`. Wait until the human approves every decision.

## Phase 2: the skeleton

```text
terraform/
  INVENTORY.md
  modules/   shared code, filled in phase 4
  dev/       backend.tf  versions.tf  variables.tf  terraform.tfvars  imports.tf
  prod/      created in phase 5
```

One folder and one state per environment. Do not use Terraform workspaces for dev and prod.

The state bucket must exist before Terraform can use it. Give the human these commands, one bucket per project:

```bash
gcloud storage buckets create gs://PROJECT_ID-tfstate --project=PROJECT_ID \
  --location=REGION --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update gs://PROJECT_ID-tfstate --versioning
```

`backend.tf` (a backend block cannot use variables):

```hcl
terraform {
  backend "gcs" {
    bucket = "PROJECT_ID-tfstate"
    prefix = "terraform/dev"
  }
}
```

In `versions.tf`, pin `required_version` and the `hashicorp/google` provider to a minor version. Check the current version in the registry; do not use one from memory. Commit `.terraform.lock.hcl`.

## Phase 3: import, in small batches

Go in this order, one batch at a time: enabled APIs, service accounts, storage and data, secrets, queues and topics, network, compute (Cloud Run, functions, VMs), and IAM last.

For each batch:

1. Write `import` blocks in `imports.tf`:

   ```hcl
   import {
     to = google_storage_bucket.uploads
     id = "PROJECT_ID/my-app-uploads"
   }
   ```

2. Generate a first draft. The output file must not exist yet:

   ```bash
   terraform -chdir=terraform/dev init
   terraform -chdir=terraform/dev plan -lock=false -generate-config-out=generated.tf
   ```

   Generation works only in the root folder and only for blocks without `for_each`. For anything else, write the resource by hand.

   If it reports conflicting arguments, the file is still written. Fix the file and plan again without the flag.

3. Clean the draft and move it to a named file (`storage.tf`, `iam.tf`...). Delete `generated.tf`:
   - Remove arguments that are `null` or equal to the default, and all read-only fields.
   - Replace project, region and names with variables, and hardcoded IDs with references such as `google_service_account.api.email`.
   - Look for secret values, above all in Cloud Run environment variables. If there is one, stop and tell the human (see "Secrets").
   - Add protection to everything that holds data (see "Protection").

4. Prove it:

   ```bash
   terraform fmt -recursive terraform
   terraform -chdir=terraform/dev validate
   terraform -chdir=terraform/dev plan -lock=false -out=import.tfplan
   bash .claude/skills/gcp-terraform-import/scripts/check-plan.sh import terraform/dev import.tfplan
   ```

   The target is: N to import, **0 to add, 0 to change, 0 to destroy**.

   An in-place update can be fine if it only sets a field that lives in Terraform and not in GCP, such as `deletion_protection`. Explain each one to the human. Any other update means the code does not match reality: fix the **code**, not the cloud.

5. **STOP.** Show the summary. `-lock=false` is fine for your read-only plans, never for an apply. The human makes a fresh plan, reads it, and applies that exact file:

   ```bash
   terraform -chdir=terraform/dev plan -out=human.tfplan
   bash .claude/skills/gcp-terraform-import/scripts/check-plan.sh import terraform/dev human.tfplan
   terraform -chdir=terraform/dev apply human.tfplan
   ```

6. Plan again. It must say "No changes". Commit the batch, then start the next. The guard reads the whole command, so write "adopt storage" in the commit message, not "terraform import".

### Common import IDs

A starting point. Confirm each in the provider docs.

| Resource                              | ID                                                    |
| ------------------------------------- | ----------------------------------------------------- |
| `google_project_service`              | `PROJECT/run.googleapis.com`                          |
| `google_service_account`              | `projects/PROJECT/serviceAccounts/EMAIL`              |
| `google_storage_bucket`               | `PROJECT/BUCKET`                                      |
| `google_bigquery_dataset`             | `projects/PROJECT/datasets/DATASET`                   |
| `google_firestore_database`           | `projects/PROJECT/databases/NAME`                     |
| `google_secret_manager_secret`        | `projects/PROJECT/secrets/NAME`                       |
| `google_pubsub_topic`                 | `projects/PROJECT/topics/NAME`                        |
| `google_cloud_tasks_queue`            | `projects/PROJECT/locations/REGION/queues/NAME`       |
| `google_artifact_registry_repository` | `projects/PROJECT/locations/REGION/repositories/NAME` |
| `google_cloud_run_v2_service`         | `projects/PROJECT/locations/REGION/services/NAME`     |
| `google_project_iam_member`           | `PROJECT ROLE MEMBER` (separated by spaces)           |

### IAM

Use the `_iam_member` resources: each adds one permission and leaves the rest alone. Do not use `google_project_iam_policy`: it replaces **all** access on the project and can lock everyone out. `_iam_binding` replaces every member of one role, so avoid it too.

### APIs

Set `disable_on_destroy = false` on every `google_project_service`. Otherwise, removing one line of code can turn off an API that other things use.

### Secrets

- Import `google_secret_manager_secret`. Do not import `google_secret_manager_secret_version`: its value would end up in the state.
- If a secret is a plain environment variable, it would land in the code, the plan and the state. Before importing that service, ask the human to store the value in Secret Manager, point the service at it, and rotate it.

### Protection

On everything that holds data (buckets, databases, datasets, disks):

```hcl
lifecycle {
  prevent_destroy = true
}
```

Also set `deletion_protection = true` where the resource has it, and `force_destroy = false` on buckets. `prevent_destroy` does nothing if the whole block is deleted from the code, so also ask the human to confirm that backups exist outside Terraform.

### Cloud Run

The pipeline owns the image, so Terraform must not roll it back:

```hcl
lifecycle {
  ignore_changes = [
    client,
    client_version,
    template[0].containers[0].image,
  ]
}
```

This is one of the few good uses of `ignore_changes`: another system owns that field.

## Phase 4: turn it into modules

Start only when the first environment plans with "No changes".

1. Move the resources both environments need into `terraform/modules/`. A few modules with a clear purpose, not one per resource.
2. Everything that differs becomes a variable: project ID, names, sizes, minimum instances, domains, who has access. Bucket names are unique across all of Google Cloud, so build them from the project ID, but keep the imported name as it is.
3. For **every** resource you move, add a `moved` block in the root folder. Without it, Terraform deletes the old one and creates a new one:

   ```hcl
   moved {
     from = google_storage_bucket.uploads
     to   = module.storage.google_storage_bucket.uploads
   }
   ```

4. Remove `import` blocks that were already applied.
5. Plan and run `check-plan.sh import`. It must show no create, delete or update.

**STOP.** The human applies, which only updates the state. Plan again: "No changes".

## Phase 5: the second environment

Do **not** copy the import blocks. The new project is empty, so here Terraform creates. If the project already has resources, go back to phase 1 for it.

1. Create `terraform/prod/` with its own `backend.tf` (its own bucket, in its own project) and its own `terraform.tfvars`. It calls the same modules.
2. Search all of `terraform/prod/` and the plan for the other environment's project ID. There must be none.
3. Do it in this order, because each step needs the one before. Between steps, the human applies:
   1. APIs, service accounts, image registry, storage and data, and empty secrets.
   2. The human adds the secret **values**. New ones, not copied from dev.
   3. Cloud Run and the rest. For the first apply use the image `us-docker.pkg.dev/cloudrun/container/hello`. The pipeline then deploys the real one.
4. Check each plan with `check-plan.sh create terraform/prod PLAN`. Nothing may be deleted.
5. Tell the human what Terraform did **not** do: move data, fill secrets, set DNS records, set up OAuth screens, raise quotas, deploy the app.

**STOP** before each apply in prod.

## Phase 6: keep it true

- Write `terraform/README.md`: what each folder is, how to plan, who applies, and the ownership table.
- In CI, run `fmt -check`, `validate` and `plan` on each change, and apply only after a person approves.
- Add a scheduled `terraform plan -detailed-exitcode`. Exit code 0 means no changes, 2 means changes (someone clicked in the console), 1 means an error.

## Done when

- [ ] Every row in `INVENTORY.md` has an approved decision.
- [ ] `terraform plan` says "No changes" in both environments.
- [ ] Each environment has its own project, its own versioned state bucket and its own service accounts.
- [ ] No secret value in the code or in the state.
- [ ] Everything that holds data is protected and has a backup outside Terraform.
- [ ] No hardcoded project ID outside `backend.tf` and `terraform.tfvars`.
- [ ] The app works in the new environment: call it, do not just trust the apply.

## Setup for the human: a read-only identity for the agent

Run once per project, before phase 0:

```bash
PROJECT_ID=my-app-dev
SA=tf-reader@$PROJECT_ID.iam.gserviceaccount.com

gcloud services enable cloudasset.googleapis.com iamcredentials.googleapis.com \
  --project=$PROJECT_ID
gcloud iam service-accounts create tf-reader --project=$PROJECT_ID

for ROLE in roles/viewer roles/cloudasset.viewer roles/iam.securityReviewer \
  roles/serviceusage.serviceUsageConsumer; do
  gcloud projects add-iam-policy-binding $PROJECT_ID \
    --member="serviceAccount:$SA" --role=$ROLE --condition=None
done

# Let yourself act as it
gcloud iam service-accounts add-iam-policy-binding $SA --project=$PROJECT_ID \
  --member="user:YOU@example.com" --role=roles/iam.serviceAccountTokenCreator
```

After creating the state bucket, let the agent read it:

```bash
gcloud storage buckets add-iam-policy-binding gs://$PROJECT_ID-tfstate \
  --member="serviceAccount:$SA" --role=roles/storage.objectViewer
```

Then start the agent from a terminal where both `gcloud` and Terraform use that account:

```bash
gcloud auth application-default login
export CLOUDSDK_AUTH_IMPERSONATE_SERVICE_ACCOUNT=$SA
export GOOGLE_IMPERSONATE_SERVICE_ACCOUNT=$SA
claude
```

Run the applies in a **different** terminal, without those two variables. This account can still read some data, and the agent could in theory unset the variables. It prevents accidents; it does not replace reading the plan.
