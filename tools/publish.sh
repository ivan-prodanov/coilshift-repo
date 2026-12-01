#!/bin/bash
# Publishes site/ to the gh-pages branch of this repository, which GitHub Pages serves and
# CoilShift fetches the packages from (index.json + pool/).
#
#   tools/build.sh --site && tools/publish.sh
#
# PUBLIC and outward-facing: everything in site/ (the package archives, i.e. their full
# source, plus the payload images) becomes downloadable by anyone with the URL. The script
# refuses to push if tools/leakscan.sh finds anything in site/ (local.env's LEAK_PATTERN is
# required). The sources on main are pushed with plain git, after `tools/leakscan.sh --git`.
#
# It also refuses unless site/ was built (tools/build.sh --site) from exactly the commit that is
# on origin/main, with no uncommitted or untracked file: the publish replaces the whole site, so
# a stale checkout would roll other people's packages back. PUBLISH_CHECK_ONLY=1 runs those
# checks and stops.
#
# PAGES_REPO=owner/name picks another repository. COMMIT_TRAILER adds lines to the commit
# message. The first run also turns GitHub Pages on (branch gh-pages, root).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
repo=${PAGES_REPO:-ivan-prodanov/coilshift-repo}
branch=gh-pages
owner=${repo%%/*} name=${repo#*/}
url="https://$owner.github.io/$name/"
site=$root/site
work=$root/.pages

[ -f "$site/index.json" ] || { echo "no site/index.json: run tools/build.sh --site first" >&2; exit 1; }

# A publish replaces the WHOLE site, and the rsync --delete below drops every archive the new
# site/ lacks. So site/ must come from exactly what is on origin/main, with nothing uncommitted:
# a site built from a checkout that lacks a commit already pushed rolls that package back and
# deletes its newer archive. On 2026-11-28 a lock-chime publish from a stale main put
# close-on-lock 1.1.0 back to 1.0.3 for 1.5 minutes, and an install on the car failed with
# http_4xx (CoilShift's server takes the bytes by hash, and the archive was gone).
git -C "$root" fetch -q origin main || { echo "refusing to publish: cannot fetch origin/main" >&2; exit 1; }
head=$(git -C "$root" rev-parse HEAD)
remote=$(git -C "$root" rev-parse origin/main)
if [ "$head" != "$remote" ]; then
    if git -C "$root" merge-base --is-ancestor "$head" "$remote"; then
        why="this checkout is behind origin/main: pull (or rebase), then rebuild with tools/build.sh --site"
    elif git -C "$root" merge-base --is-ancestor "$remote" "$head"; then
        why="this checkout has commits that are not on origin/main: push them first, then rebuild"
    else
        why="this checkout and origin/main have diverged: rebase onto origin/main, push, then rebuild"
    fi
    echo "refusing to publish: $why (HEAD ${head:0:7}, origin/main ${remote:0:7})" >&2
    exit 1
fi
if [ -n "$(git -C "$root" status --porcelain)" ]; then
    echo "refusing to publish: the checkout has uncommitted or untracked files (git status), which a site build would include; commit and push them, or move them out" >&2
    exit 1
fi
built=$(cat "$root/dist/site-built-from" 2>/dev/null || echo unknown)
if [ "$built" != "$head" ]; then
    echo "refusing to publish: site/ was not built from this commit (built from: $built; HEAD: ${head:0:7}); run tools/build.sh --site" >&2
    exit 1
fi
if [ -n "${PUBLISH_CHECK_ONLY:-}" ]; then
    echo "publish checks passed: site/ is built from ${head:0:7} = origin/main, nothing uncommitted (PUBLISH_CHECK_ONLY: nothing pushed)"
    exit 0
fi

[ -f "$root/local.env" ] && . "$root/local.env"
[ -n "${LEAK_PATTERN:-}" ] || { echo "refusing to publish: no LEAK_PATTERN in local.env (see local.env.example)" >&2; exit 1; }

# Nothing that identifies the car or this machine may leave: the index and every archive and
# image in pool/, unpacked.
"$root/tools/leakscan.sh" "$site" || { echo "refusing to publish: site/ leaks (above)" >&2; exit 1; }

if [ -d "$work/.git" ]; then
    git -C "$work" fetch -q origin "$branch"
    git -C "$work" checkout -q -B "$branch" "origin/$branch"
else
    gh repo clone "$repo" "$work" -- -q --branch "$branch" --single-branch 2>/dev/null
fi

# The branch holds exactly site/, plus .nojekyll so Pages serves every file as-is, plus the
# CNAME file GitHub writes for the custom domain (coilshift.plus, set in the repo's Pages
# settings): deleting it would drop the domain and leave the DNS records pointing at nothing.
rsync -a --delete --exclude .git --exclude .nojekyll --exclude CNAME "$site/" "$work/"
touch "$work/.nojekyll"
if [ -s "$work/CNAME" ]; then url="https://$(tr -d '[:space:]' < "$work/CNAME")/"; fi

git -C "$work" add -A
if git -C "$work" diff --cached --quiet; then
    echo "nothing changed since the last publish"
else
    summary=$(python3 -I -c 'import json,sys; print(", ".join(p["id"].split(".")[-1] + " " + p["version"] for p in json.load(open(sys.argv[1]))["packages"]))' "$site/index.json")
    msg="Publish: $summary"
    [ -z "${COMMIT_TRAILER:-}" ] || msg=$(printf '%s\n\n%s' "$msg" "$COMMIT_TRAILER")
    git -C "$work" commit -q -m "$msg"
    git -C "$work" push -q origin "$branch"
    echo "pushed: $summary"
fi

if ! gh api "repos/$repo/pages" >/dev/null 2>&1; then
    gh api -X POST "repos/$repo/pages" -f "source[branch]=$branch" -f 'source[path]=/' >/dev/null
    echo "GitHub Pages turned on (the first deploy takes a minute or two)"
fi
echo "repository URL for CoilShift: $url"
