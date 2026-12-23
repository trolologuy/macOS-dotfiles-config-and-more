#!/usr/bin/env bash
# Check the dependencies of every project under a folder for known vulnerabilities (and known malicious packages),
# from their lockfiles: package-lock.json / pnpm-lock.yaml / yarn.lock / bun.lock, poetry.lock / uv.lock /
# Pipfile.lock / requirements.txt, composer.lock, Gemfile.lock, go.mod, Cargo.lock, ...  Data source: OSV.dev.
#
#   ./scripts/scan-repos-deps.sh                 scan ~/Projects (default)
#   ./scripts/scan-repos-deps.sh ~/code ~/work   scan these folders
#
# Only package names and versions are sent to osv.dev, not your code. No lockfile = nothing to check: commit lockfiles.
# Fix: upgrade the package (npm: `osv-scanner fix -M package.json -L package-lock.json` suggests upgrades), then rescan.
#
# Exit code: 0 = nothing known, 1 = vulnerabilities, 2 = at least one folder could not be scanned.
set -uo pipefail

command -v osv-scanner >/dev/null || { echo "osv-scanner is missing: brew install osv-scanner" >&2; exit 2; }
ROOTS=("$@")
[[ ${#ROOTS[@]} -eq 0 ]] && ROOTS=("$HOME/Projects")

vulnerable=0 errors=0 checked=0
for root in "${ROOTS[@]}"; do
  echo "== $root"
  # --recursive walks into every project; .gitignore'd folders (node_modules, .venv, vendor) are skipped by default
  osv-scanner scan source --recursive "$root"
  rc=$?
  case $rc in
    0) checked=$((checked + 1)) ;;
    1) checked=$((checked + 1)); vulnerable=1 ;;
    128) echo "No lockfiles found in $root: nothing to check." ;;
    *) errors=$((errors + 1)); echo "osv-scanner failed on $root (exit code $rc)." >&2 ;;
  esac
done
echo
if [[ $vulnerable == 1 ]]; then echo "Vulnerabilities found (see above)."
elif [[ $checked -gt 0 ]]; then echo "No known vulnerabilities found in $checked of ${#ROOTS[@]} folder(s)."
else echo "Nothing was checked."; fi
if [[ $errors -gt 0 ]]; then echo "$errors folder(s) could not be scanned." >&2; exit 2; fi
exit $vulnerable
