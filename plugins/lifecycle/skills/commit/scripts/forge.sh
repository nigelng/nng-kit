#!/usr/bin/env bash
# forge.sh — which forge hosts `origin`, and is its CLI usable? Read-only.
# Prints key=value lines:
#   forge=github|gitlab|unknown
#   host=<hostname of origin, SSH aliases resolved>
#   cli=gh|glab|              (empty when forge=unknown)
#   auth=yes|no|no-cli        (no-cli: the CLI is not on PATH)
#   repo=<url>                (gitlab only, last: origin's project for
#                             GITLAB_REPO; no credentials; http(s) keeps scheme
#                             and port, SSH becomes https without the SSH port;
#                             unsafe characters or an empty path: exit 2)
# NNG_FORGE=github|gitlab overrides detection (self-hosted, unusual hostnames).
# Otherwise exits 0 when origin exists; exit 2 without one. Bash 3.2.
set -euo pipefail

die() { echo "forge.sh: $*" >&2; exit 2; }

# Hostname from an https, ssh:// or scp-style remote URL (no user, port or path),
# case kept: SSH config aliases are case-sensitive.
url_host() {
  local url=$1 rest
  case "$url" in
    *://*) rest=${url#*://}; rest=${rest%%/*} ;;
    *:*) rest=${url%%:*} ;;
    *) return 0 ;;
  esac
  rest=${rest##*@}
  printf '%s' "${rest%%:*}"
}

is_ssh_url() {
  case "$1" in
    ssh://*) return 0 ;;
    *://*) return 1 ;;
    *) return 0 ;;
  esac
}

# Resolve an SSH config alias (git@work-gitlab:group/app) to its real host.
ssh_real_host() {
  local host=$1 real=""
  case "$host" in -* | "") printf '%s' "$host"; return 0 ;; esac
  if command -v ssh >/dev/null 2>&1; then
    real=$(ssh -G "$host" 2>/dev/null | awk '$1 == "hostname" { print $2; exit }') || real=""
  fi
  printf '%s' "${real:-$host}"
}

# Port of an http(s) remote; empty otherwise (an SSH port is not the API's).
http_port() {
  local rest
  case "$1" in http://* | https://*) ;; *) return 0 ;; esac
  rest=${1#*://}
  rest=${rest%%/*}
  rest=${rest##*@}
  case "$rest" in *:*) printf '%s' "${rest##*:}" ;; esac
}

# gh: only the active account counts, so a stale second login does not read as
# logged out. A gh too old for --active falls back to the plain check.
auth_ok() { # <cli> <host[:port]>
  if [[ "$1" == gh ]] && gh auth status --active --hostname "$2" >/dev/null 2>&1; then return 0; fi
  "$1" auth status --hostname "$2" >/dev/null 2>&1
}

port=""
logged_in() { # <cli> <host>   (the CLIs store a custom port as host:port)
  command -v "$1" >/dev/null 2>&1 || return 1
  if [[ -n "$port" ]] && auth_ok "$1" "$2:$port"; then return 0; fi
  auth_ok "$1" "$2"
}

detect() { # <host>
  case "${NNG_FORGE:-}" in
    github | gitlab) printf '%s' "$NNG_FORGE"; return 0 ;;
    "") ;;
    *) die "NNG_FORGE must be github or gitlab" ;;
  esac
  case "$1" in
    github.com | ssh.github.com) printf 'github' ;;
    gitlab.com | altssh.gitlab.com) printf 'gitlab' ;;
    *)
      # Self-hosted: a login for the host is stronger evidence than its name.
      if logged_in glab "$1"; then printf 'gitlab'
      elif logged_in gh "$1"; then printf 'github'
      else
        case "$1" in
          *gitlab*) printf 'gitlab' ;;
          *github* | *.ghe.com) printf 'github' ;;
          *) printf 'unknown' ;;
        esac
      fi
      ;;
  esac
}

# URL of origin's project, without credentials. The caller pastes it into a
# shell command, so anything but plain URL characters is refused.
repo_url() { # <origin-url> <host>
  local LC_ALL=C url=$1 host=$2 scheme=https path
  local safe_host='^[A-Za-z0-9._-]+$' safe_path='^[A-Za-z0-9._/~-]+$'
  case "$url" in http://*) scheme=http ;; esac
  case "$url" in
    *://*/*) path=${url#*://}; path=${path#*/} ;;
    *://*) path="" ;;
    *) path=${url#*:} ;;
  esac
  while [[ "$path" == /* ]]; do path=${path#/}; done
  while [[ "$path" == */ ]]; do path=${path%/}; done
  path=${path%.git}
  while [[ "$path" == */ ]]; do path=${path%/}; done
  # The messages never quote the URL: it can hold a password.
  [[ "$host" =~ $safe_host && "$port" =~ ^[0-9]*$ ]] || die "origin host or port is not safe to use"
  [[ "$path" =~ $safe_path ]] || die "origin project path is empty or not safe to use"
  printf '%s://%s%s/%s' "$scheme" "$host" "${port:+:$port}" "$path"
}

main() {
  local url host forge cli="" auth="no" repo=""
  url=$(git remote get-url origin 2>/dev/null) || die "no origin remote"
  host=$(url_host "$url")
  [[ -n "$host" ]] || die "origin is not a network URL"
  port=$(http_port "$url")
  if is_ssh_url "$url"; then host=$(ssh_real_host "$host"); fi
  host=$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')
  case "$host" in
    ssh.github.com) host=github.com ;;
    altssh.gitlab.com) host=gitlab.com ;;
  esac
  forge=$(detect "$host")
  case "$forge" in
    github) cli=gh ;;
    gitlab) cli=glab ;;
  esac
  if [[ "$forge" == gitlab ]]; then repo=$(repo_url "$url" "$host"); fi
  if [[ -n "$cli" ]]; then
    if ! command -v "$cli" >/dev/null 2>&1; then
      auth="no-cli"
    elif logged_in "$cli" "$host"; then
      auth="yes"
    fi
  fi
  printf 'forge=%s\nhost=%s\ncli=%s\nauth=%s\n' "$forge" "$host" "$cli" "$auth"
  [[ -z "$repo" ]] || printf 'repo=%s\n' "$repo"
}

main "$@"
