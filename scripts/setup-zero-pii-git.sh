#!/usr/bin/env bash
set -euo pipefail

# One-command idempotent Zero-PII Git setup for Crispvane Labs repositories

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$REPO_ROOT" ]; then
  printf '[setup ERROR] Run this script inside an initialized Git repository (run "git init -b main" first).\n' >&2
  exit 1
fi

CONTRIBUTOR_NAME="${GIT_CONTRIBUTOR_NAME:-Crispvane Labs Contributors}"
NOREPLY_DOMAIN="users.noreply.github.com"
NOREPLY_EMAIL="${GITHUB_NOREPLY_EMAIL:-contributors@${NOREPLY_DOMAIN}}"

case "$NOREPLY_EMAIL" in
  *@"$NOREPLY_DOMAIN") ;;
  *)
    printf '[setup ERROR] GITHUB_NOREPLY_EMAIL ("%s") must end with "@%s".\n' "$NOREPLY_EMAIL" "$NOREPLY_DOMAIN" >&2
    exit 1
    ;;
esac

OS_USER="$(id -un 2>/dev/null || true)"
OS_FULLNAME="$(id -F 2>/dev/null || true)"

if [ -n "$OS_USER" ] && [ "${#OS_USER}" -ge 3 ]; then
  if printf '%s\n%s\n' "$CONTRIBUTOR_NAME" "$NOREPLY_EMAIL" | grep -Fqi "$OS_USER"; then
    printf '[setup ERROR] Author name or email must not contain the local OS username.\n' >&2
    exit 1
  fi
fi

if [ -n "$OS_FULLNAME" ] && [ "${#OS_FULLNAME}" -ge 3 ]; then
  if printf '%s\n%s\n' "$CONTRIBUTOR_NAME" "$NOREPLY_EMAIL" | grep -Fqi "$OS_FULLNAME"; then
    printf '[setup ERROR] Author name or email must not contain the local OS full name.\n' >&2
    exit 1
  fi
fi

if [ -f "$REPO_ROOT/.githooks/pre-commit" ]; then
  chmod 755 "$REPO_ROOT/.githooks/pre-commit"
fi

git -C "$REPO_ROOT" config --local core.hooksPath .githooks
git -C "$REPO_ROOT" config --local user.name "$CONTRIBUTOR_NAME"
git -C "$REPO_ROOT" config --local user.email "$NOREPLY_EMAIL"
git -C "$REPO_ROOT" config --local commit.gpgsign false

printf 'Configured Zero-PII Git settings:\n'
printf '  core.hooksPath = %s\n' "$(git -C "$REPO_ROOT" config --local core.hooksPath)"
printf '  user.name      = %s\n' "$(git -C "$REPO_ROOT" config --local user.name)"
printf '  user.email     = %s\n' "$(git -C "$REPO_ROOT" config --local user.email)"
printf '  commit.gpgsign = %s\n' "$(git -C "$REPO_ROOT" config --local commit.gpgsign)"
