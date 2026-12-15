#!/usr/bin/env bash
#* Rename the GitHub repository Selector0073/AuroraBorealis-SCTB-V2 -> Selector0073/Varden
#* and repoint this checkout's `origin` at the new URL.
#*
#* Usage:
#*   GH_TOKEN=<pat with "Administration: write" scope> bash migrate-repo.sh
#*
#* GitHub redirects the old URL for ~a year after a rename, but update any
#* external integrations (Netlify site, Actions badges, clones) afterwards.

set -euo pipefail

OLD_FULL="Selector0073/AuroraBorealis-SCTB-V2"
NEW_NAME="Varden"

if [[ -z "${GH_TOKEN:-}" ]]; then
    echo "GH_TOKEN is not set." >&2
    echo "Create a fine-grained token with 'Administration: write' on ${OLD_FULL}," >&2
    echo "then re-run:  GH_TOKEN=<token> bash migrate-repo.sh" >&2
    exit 1
fi

api() {
    curl -fsSL \
        -H "Accept: application/vnd.github+json" \
        -H "Authorization: Bearer ${GH_TOKEN}" \
        -H "X-GitHub-Api-Version: 2022-11-28" \
        "$@"
}

echo "==> Current repository identity"
api "https://api.github.com/repos/${OLD_FULL}" \
    | grep -E '"(full_name|name|html_url)"' | head -3

echo "==> Renaming ${OLD_FULL} -> ${NEW_NAME}"
api -X PATCH "https://api.github.com/repos/${OLD_FULL}" \
    -d "{\"name\":\"${NEW_NAME}\"}" \
    | grep -E '"(full_name|html_url)"' | head -3

NEW_FULL="Selector0073/${NEW_NAME}"
echo "==> Repointing git remote origin to https://github.com/${NEW_FULL}.git"
git remote set-url origin "https://github.com/${NEW_FULL}.git"
git remote -v

echo "==> Verifying the new remote answers"
git ls-remote --heads origin >/dev/null && echo "origin reachable"

cat <<EOF

Done. Remaining manual steps:
  * Netlify: the docs link now points at https://varden.netlify.app/ -- rename or
    re-alias the Netlify site, or revert that line in README.md.
  * GitHub Pages custom URL changes to https://selector0073.github.io/Varden/
    (check Settings -> Pages).
  * Any other clones should switch to: git remote set-url origin https://github.com/${NEW_FULL}.git
EOF
