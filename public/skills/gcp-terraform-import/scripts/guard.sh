#!/usr/bin/env bash
# Claude Code PreToolUse hook for Bash.
# Blocks commands that change GCP or the Terraform state. Exit 2 = blocked.
# It catches accidents. It is not a security wall: the real limit is the
# read-only service account the agent runs as.
set -uo pipefail

block() {
  echo "Blocked by guard.sh: $1. Ask the human to run it." >&2
  exit 2
}

command -v jq >/dev/null || block "jq is not installed, so commands cannot be checked"
cmd=$(jq -er '.tool_input.command') || block "could not read the command"

# Join lines that end in a backslash, so a split command is still one line.
cmd=${cmd//$'\\\n'/ }

start='(^|[^[:alnum:]_-])'
end='([^[:alnum:]_-]|$)'
has() { grep -Eq -- "$1" <<<"$cmd"; }

# Optional words in between, such as -chdir=..., without leaving this command.
args='([[:space:]][^;&|]*)?'
has "${start}(terraform|tofu)${args}[[:space:]]-*(apply|destroy|import|taint|untaint|force-unlock)${end}" &&
  block "terraform command that changes resources or state"
has "${start}(terraform|tofu)${args}[[:space:]]state[[:space:]]+(rm|mv|push|replace-provider)${end}" &&
  block "manual state change"
has "${start}(terraform|tofu)${args}[[:space:]]-*migrate-state${end}" &&
  block "state migration"
has "${start}gcloud${args}[[:space:]](create|delete|update|deploy|enable|disable|submit|patch|import|rm|cp|mv|rsync|(add|remove|set)-iam-policy(-binding)?)${end}" &&
  block "gcloud command that changes the project"
has "${start}gcloud${args}[[:space:]]versions[[:space:]]+access${end}" &&
  block "reading a secret value"
has "${start}gsutil${args}[[:space:]](rm|cp|mv|rsync|mb|rb|iam|setmeta)${end}" &&
  block "gsutil command that changes a bucket"
has "${start}bq${args}[[:space:]](rm|mk|update|load|query|cp|insert)${end}" &&
  block "bq command that can change data"
exit 0
