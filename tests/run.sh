#!/usr/bin/env bash
# Tests for the scripts in this repo. External tools are replaced by stand-ins, and every case gets its own new folder
# (also used as HOME) inside one temporary folder. Nothing outside that folder is changed, and nothing is deleted:
# the system clears its temporary files itself. Works with macOS bash 3.2.
#
#   ./tests/run.sh
set -uo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-tests.XXXXXX") || exit 1
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
BASE_PATH=$PATH
passed=0 failed=0 cases=0

check() { # $1 = description, rest = command that must succeed
  local what="$1"; shift
  if "$@"; then passed=$((passed + 1)); else failed=$((failed + 1)); echo "FAIL  $what"; fi
}
has() { case "$1" in *"$2"*) return 0 ;; *) echo "      '$2' not in: $1"; return 1 ;; esac; }
lacks() { ! has "$1" "$2" >/dev/null; }
is() { [ "$1" = "$2" ] || { echo "      got '$1', expected '$2'"; return 1; }; }
count() { find "$1" -name "$2" -type f 2>/dev/null | wc -l | tr -d ' '; }
new_case() { # sets CASE, HOME and an empty folder for stand-ins at the front of PATH
  cases=$((cases + 1))
  CASE="$TMP/case$cases"
  export HOME="$CASE/home"
  mkdir -p "$HOME" "$CASE/bin" "$CASE/work" || exit 1
  PATH="$CASE/bin:$BASE_PATH"
}
stub() { # $1 = command name, stdin = script body
  { echo '#!/usr/bin/env bash'; cat; } > "$CASE/bin/$1"; chmod +x "$CASE/bin/$1"
}

# --- 1Password SSH agent config ---
agent="$REPO/home/dot_config/1Password/ssh/agent.toml.tmpl"
first=$(head -3 "$agent" 2>/dev/null)
check "agent.toml uses the configured key item" has "$first" 'item = {{ .sshKeyItem | quote }}'
check "agent.toml uses the configured vault" has "$first" 'vault = {{ .vault | quote }}'

# --- bootstrap keeps an existing ~/.zshrc ---
bootstrap() { # default answers, and "n" to applying
  local src="$HOME/.local/share/chezmoi"
  mkdir -p "$src"; cp -R "$REPO/README.md" "$REPO/docs" "$REPO/home" "$REPO/scripts" "$src/"
  git -C "$src" init -q
  printf '\n\nn\n' | bash "$src/scripts/bootstrap.sh" 2>&1
}
new_case; for tool in brew op chezmoi; do stub "$tool" </dev/null; done
echo 'export MINE=1' > "$HOME/.zshrc"
out=$(bootstrap)
check "bootstrap finishes" has "$out" "Nothing applied"
check "existing .zshrc is copied" cmp -s "$HOME/.zshrc" "$HOME/.zshrc.local"
bootstrap >/dev/null
check "a second run makes no second copy" is "$(count "$HOME" '.zshrc.local*')" 1
echo 'export MINE=2' > "$HOME/.zshrc"
bootstrap >/dev/null
check "an earlier copy is not overwritten" is "$(cat "$HOME/.zshrc.local")" "export MINE=1"
check "a changed .zshrc gets its own copy" is "$(cat "$HOME"/.zshrc.local.*)" "export MINE=2"
new_case; for tool in brew op chezmoi; do stub "$tool" </dev/null; done
cp "$REPO/home/dot_zshrc.tmpl" "$HOME/.zshrc"
bootstrap >/dev/null
check "the managed .zshrc is not copied" is "$(count "$HOME" '.zshrc.local*')" 0

# --- secret scan ---
new_case
stub gitleaks <<'STUB'
repo=$2; while [ $# -gt 0 ]; do [ "$1" = --report-path ] && report=$2; shift; done
state=$(cat "$repo/state")
[ "$state" = broken ] && exit 1
if [ "$state" = leak ]; then echo '[{"RuleID": "x"}]' > "$report"; exit 3; fi
echo '[]' > "$report"
STUB
for side in a b; do git init -q "$CASE/work/$side/app"; echo clean > "$CASE/work/$side/app/state"; done
secrets() { out=$(bash "$REPO/scripts/scan-repos-secrets.sh" "$CASE/work/a" "$CASE/work/b" 2>&1); rc=$?; }
echo leak > "$CASE/work/a/app/state"
secrets
report=$(echo "$out" | sed -n 's/.*finding(s), \(.*\))$/\1/p')
check "a finding exits 1" is "$rc" 1
check "the printed report still exists" test -f "$report"
check "only the leaking repo keeps a report" is "$(count "$HOME/.cache/secret-scan" '*.json')" 1
echo clean > "$CASE/work/a/app/state"
secrets
check "clean repos exit 0" is "$rc" 0
check "the report goes once the repo is clean" is "$(count "$HOME/.cache/secret-scan" '*.json')" 0
echo broken > "$CASE/work/b/app/state"
secrets
check "a failed scan exits 2" is "$rc" 2

# --- dependency scan: the stand-in exits with the folder's name ---
new_case
stub osv-scanner <<'STUB'
for last; do :; done
exit "$(basename "$last")"
STUB
deps() { out=$(bash "$REPO/scripts/scan-repos-deps.sh" "$@" 2>&1); rc=$?; }
deps "$CASE/0"
check "clean: exit code" is "$rc" 0
check "clean: message" has "$out" "No known vulnerabilities"
deps "$CASE/0" "$CASE/1"
check "vulnerable: exit code" is "$rc" 1
check "vulnerable: message" has "$out" "Vulnerabilities found"
deps "$CASE/128"
check "no lockfile: exit code" is "$rc" 0
check "no lockfile is not a vulnerability" lacks "$out" "Vulnerabilities found"
check "no lockfile is not a clean result" lacks "$out" "No known vulnerabilities"
deps "$CASE/127"
check "scanner error: exit code" is "$rc" 2
check "scanner error is not a vulnerability" lacks "$out" "Vulnerabilities found"

# --- global git hook ---
new_case
git init -q "$CASE/work/repo"
mkdir -p "$CASE/work/repo/.git/hooks"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$PATH"\n' > "$CASE/work/repo/.git/hooks/post-commit"
chmod +x "$CASE/work/repo/.git/hooks/post-commit"
hook() { (cd "$CASE/work/repo" && PATH="$1" bash "$REPO/git-hooks/$2" 2>&1); }
out=$(hook "/usr/bin:/bin" post-commit)
check "Homebrew folders come last on the hook's PATH" is "$out" "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"
if [ -x /opt/homebrew/bin/gitleaks ] || [ -x /usr/local/bin/gitleaks ] || [ -x /usr/bin/gitleaks ]; then
  echo "skip  missing gitleaks only warns (gitleaks is installed here)"
else
  out=$(hook "/usr/bin:/bin" pre-commit); rc=$?
  check "missing gitleaks does not block" is "$rc" 0
  check "missing gitleaks warns" has "$out" "secret check skipped"
fi

# --- security audit ---
audit() { # $1 = csrutil output, $2 = sshd -T output (empty: fails like a run without root)
  new_case
  local tool
  for tool in spctl fdesetup defaults softwareupdate brew sysadminctl tmutil nvram sysctl sw_vers; do stub "$tool" </dev/null; done
  echo 'echo Darwin' | stub uname
  echo 'echo "tcp4 0 0 *.22 *.* LISTEN"' | stub netstat
  printf '%s\n' "$1" > "$CASE/csrutil.txt"; echo "cat '$CASE/csrutil.txt'" | stub csrutil
  printf '%s\n' "$2" > "$CASE/sshd.txt"
  if [ -n "$2" ]; then echo "cat '$CASE/sshd.txt'" | stub sshd
  else echo 'echo "sshd: no hostkeys available -- exiting." >&2; exit 1' | stub sshd; fi
  out=$(bash "$REPO/macos/security-audit.sh" 2>&1)
}
line() { echo "$out" | grep "$1" | head -1; }
SIP="System Integrity Protection status:"
audit "$SIP enabled." "passwordauthentication yes"
check "SIP on" has "$(line 'Integrity Protection')" PASS
check "SSH passwords are reported" has "$(line 'SSH accepts passwords')" WARN
audit "$SIP unknown (Custom Configuration).

Configuration:
	Kext Signing: enabled
	Filesystem Protections: disabled" "PasswordAuthentication no"
check "partly disabled SIP is not a pass" has "$(line 'Integrity Protection')" WARN
check "SSH without passwords" has "$(line 'SSH PasswordAuthentication is off')" PASS
audit "$SIP disabled." ""
check "SIP off" has "$(line 'Integrity Protection')" FAIL
check "unreadable sshd settings are reported" has "$(line 'Could not read whether SSH')" WARN
audit "" ""
check "unreadable SIP status is reported" has "$(line 'Integrity Protection status')" WARN

echo "$passed passed, $failed failed"
exit $(( failed > 0 ))
