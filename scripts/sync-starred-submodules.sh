#!/usr/bin/env bash
set -euo pipefail

# Sync all repositories starred by the authenticated user into this repository as git submodules.
#
# Usage:
#   GITHUB_TOKEN=... ./scripts/sync-starred-submodules.sh
#
# Optional env vars:
#   STARS_PER_PAGE   Number of stars per API page (default: 100)
#   STARS_MAX_PAGES  Max pages to fetch (default: 50)
#
# Requirements:
#   - gh CLI authenticated (or GITHUB_TOKEN set)
#   - jq
#   - git

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PER_PAGE="${STARS_PER_PAGE:-100}"
MAX_PAGES="${STARS_MAX_PAGES:-50}"

mkdir -p "$ROOT_DIR/starred"

if ! command -v gh >/dev/null 2>&1; then
  echo "error: gh CLI is required" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "error: jq is required" >&2
  exit 1
fi

if ! command -v git >/dev/null 2>&1; then
  echo "error: git is required" >&2
  exit 1
fi

cd "$ROOT_DIR"

TMP_JSON="$(mktemp)"
WANTED_PATHS_FILE="$(mktemp)"
trap 'rm -f "$TMP_JSON" "$WANTED_PATHS_FILE"' EXIT

printf '[]' > "$TMP_JSON"

page=1
while [ "$page" -le "$MAX_PAGES" ]; do
  echo "Fetching stars page $page..."
  page_json="$(gh api -H 'Accept: application/vnd.github+json' "/user/starred?per_page=$PER_PAGE&page=$page")"

  count="$(echo "$page_json" | jq 'length')"
  if [ "$count" -eq 0 ]; then
    break
  fi

  jq -s '.[0] + .[1]' "$TMP_JSON" <(echo "$page_json") > "$TMP_JSON.new"
  mv "$TMP_JSON.new" "$TMP_JSON"

  if [ "$count" -lt "$PER_PAGE" ]; then
    break
  fi

  page=$((page + 1))
done

mapfile -t rows < <(jq -r '.[] | [.full_name, .clone_url] | @tsv' "$TMP_JSON")

if [ "${#rows[@]}" -eq 0 ]; then
  echo "No starred repositories found."
  exit 0
fi

echo "Found ${#rows[@]} starred repositories."

: > "$WANTED_PATHS_FILE"
for row in "${rows[@]}"; do
  full_name="${row%%$'\t'*}"
  clone_url="${row#*$'\t'}"

  owner="${full_name%%/*}"
  repo="${full_name##*/}"
  path="starred/${owner}__${repo}"

  echo "$path" >> "$WANTED_PATHS_FILE"

  if git config -f .gitmodules --get-regexp '^submodule\..*\.path$' 2>/dev/null | awk '{print $2}' | grep -Fxq "$path"; then
    echo "Submodule already tracked: $path"
    git submodule sync -- "$path" || true
    git submodule update --init -- "$path" || true
    continue
  fi

  echo "Adding submodule: $full_name -> $path"
  git submodule add --force "$clone_url" "$path" || {
    echo "warning: failed to add $full_name" >&2
    continue
  }
done

if [ -f .gitmodules ]; then
  mapfile -t existing_paths < <(git config -f .gitmodules --get-regexp '^submodule\..*\.path$' | awk '{print $2}')
  for ep in "${existing_paths[@]}"; do
    [[ "$ep" == starred/* ]] || continue
    if ! grep -Fxq "$ep" "$WANTED_PATHS_FILE"; then
      echo "Removing unstarred submodule: $ep"
      git submodule deinit -f -- "$ep" || true
      git rm -f "$ep" || true
      rm -rf ".git/modules/$ep" || true
    fi
  done
fi

echo "Sync complete. Review with: git status"
