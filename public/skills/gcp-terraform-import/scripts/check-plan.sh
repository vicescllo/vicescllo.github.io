#!/usr/bin/env bash
# Reads a saved Terraform plan and fails if it would do more than allowed.
# Prints addresses and field names only, never values (values can be secrets).
#
#   check-plan.sh import <root-dir> <plan-file>  adopting what exists:
#                                                no create, no delete
#   check-plan.sh create <root-dir> <plan-file>  building a new project:
#                                                no delete
#
# <plan-file> is relative to <root-dir>, as with terraform -chdir.
set -euo pipefail

if [[ $# -ne 3 || ! $1 =~ ^(import|create)$ ]]; then
  echo "usage: check-plan.sh import|create <root-dir> <plan-file>" >&2
  exit 64
fi
mode=$1

json=$(terraform -chdir="$2" show -json "$3")

list() { # title, jq filter
  local rows
  rows=$(jq -r "[.resource_changes[]? | select($2)] | .[] | \"  \" + .address" <<<"$json")
  echo "$1: $(grep -c . <<<"$rows" || true)"
  [[ -z $rows ]] || echo "$rows"
}

list "import" '.change.importing != null'
list "create" '.change.actions == ["create"]'
list "delete or replace" '.change.actions | index("delete")'
list "forget (leave state, keep resource)" '.change.actions | index("forget")'

echo "update in place (a human must read each one):"
jq -r '.resource_changes[]? | select(.change.actions == ["update"])
  | .change as $c
  | "  " + .address + ": " + ([($c.before + $c.after + ($c.after_unknown // {})) | keys[]
      | select($c.before[.] != $c.after[.])] | join(", "))' <<<"$json"

count() { jq "[.resource_changes[]? | select($1)] | length" <<<"$json"; }
deletes=$(count '.change.actions | index("delete")')
creates=$(count '.change.actions == ["create"]')

if ((deletes > 0)); then
  echo "FAIL: this plan deletes or replaces $deletes resource(s)."
  exit 1
fi
if [[ $mode == import ]] && ((creates > 0)); then
  echo "FAIL: this plan creates $creates resource(s). They may already exist: import them."
  exit 1
fi
echo "OK"
