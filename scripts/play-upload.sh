#!/usr/bin/env bash
# Uploads the Play bundle that scripts/release.sh built
# (dist/release-<version>/agentd-app-<version>-<code>.aab) to a Google Play
# track of es.digio.agentd (default: internal) with the Android Publisher API
# v3: edits.insert, edits.bundles.upload (resumable), edits.tracks.update
# (status completed, release notes from the feat/fix commits since the
# previous tag), edits.commit. No browser, no fastlane: bash, curl, openssl, jq.
#
#   scripts/play-upload.sh [--dry-run] [--track NAME] [--notes FILE] [--notes-es FILE]
#                          [--no-review] [vX.Y.Z | FILE.aab]
#
# The version defaults to the tag on HEAD. --dry-run runs every step but
# edits.validate + edits.delete instead of edits.commit: nothing reaches Play
# users. --notes FILE replaces the generated en-US notes (500 characters max),
# --notes-es FILE adds es-ES ones.
#
# production and beta take the bundle without the Android Auto Panel (versionCode
# 5000 + build), the other tracks the one with it (6000 + build): Play rejects
# the Panel outside internal and closed testing (docs/android-auto.md).
#
# Changes already in review are never cancelled (the API does it by default): the
# commit fails instead. --no-review commits without sending anything for review,
# which Play demands after a rejection; send it then from Publishing overview.
#
# Credentials: a Google service account JSON key with release rights on the app
# in Play Console (README "Release"). Path in PLAY_SERVICE_ACCOUNT_JSON, else
# ~/.config/agentd-app/play-service-account.json; it must be mode 0600 and live
# outside the repository. The key and the access token are never printed.
set -euo pipefail

PACKAGE="es.digio.agentd"
SCOPE="https://www.googleapis.com/auth/androidpublisher"
# Overridable for a local fake server only.
API="${PLAY_API_BASE:-https://androidpublisher.googleapis.com}"
NOTES_MAX=500
INTERNAL_CODE_MIN=6000

die() { echo "play-upload: $*" >&2; exit 1; }
say() { echo "play-upload: $*"; }

dry=false
track="internal"
notes_file=""
notes_es_file=""
no_review=false
target=""
while (($#)); do
  case "$1" in
    --dry-run) dry=true ;;
    --track) shift; track="${1:-}"; [[ -n "$track" ]] || die "--track needs a name" ;;
    --notes) shift; notes_file="${1:-}"; [[ -f "$notes_file" ]] || die "--notes needs a file" ;;
    --notes-es) shift; notes_es_file="${1:-}"; [[ -f "$notes_es_file" ]] || die "--notes-es needs a file" ;;
    --no-review) no_review=true ;;
    -h|--help) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    v*|*.aab) target="$1" ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done

for c in curl openssl jq git; do command -v "$c" >/dev/null || die "$c is not installed"; done
cd "$(git rev-parse --show-toplevel)"

# --- bundle and version ---------------------------------------------------
case "$track" in
  production|beta) public=true; codes='5[0-9][0-9][0-9]' ;;
  *) public=false; codes='6[0-9][0-9][0-9]' ;;
esac
if [[ "$target" == *.aab ]]; then
  aab="$target"
  [[ "$(basename "$aab")" =~ ^agentd-app-([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)\.aab$ ]] \
    || die "$aab is not named agentd-app-<version>-<code>.aab"
  version="${BASH_REMATCH[1]}"
  tag="v$version"
else
  tag="$target"
  if [[ -z "$tag" ]]; then
    tag="$(git tag --points-at HEAD --list 'v*' | sort -V | tail -1)"
    [[ -n "$tag" ]] || die "HEAD has no v* tag; pass the tag or the .aab"
  fi
  [[ "$tag" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]] || die "tag $tag is not vX.Y.Z"
  version="${BASH_REMATCH[1]}"
  shopt -s nullglob
  found=(dist/release-"$version"/agentd-app-"$version"-$codes.aab)
  shopt -u nullglob
  ((${#found[@]} == 1)) || die "expected one $track bundle in dist/release-$version/ (run scripts/release.sh $tag first)"
  aab="${found[0]}"
fi
[[ -f "$aab" ]] || die "$aab not found"
[[ "$(basename "$aab")" =~ -([0-9]+)\.aab$ ]] || die "$aab has no versionCode in its name"
code="${BASH_REMATCH[1]}"
release_name="$code ($version)"
if $public && ((code >= INTERNAL_CODE_MIN)); then die "$aab has the Android Auto Panel: Play rejects it on $track"; fi

# --- release notes --------------------------------------------------------
if [[ -n "$notes_file" ]]; then
  notes="$(cat "$notes_file")"
else
  git rev-parse -q --verify "$tag^{commit}" >/dev/null || die "tag $tag not found (pass --notes FILE)"
  prev="$(git describe --tags --abbrev=0 --match 'v*' "$tag^" 2>/dev/null || true)"
  notes="$(git log --no-merges --format='%s' ${prev:+"$prev..$tag"} \
    | sed -n 's/^\(feat\|fix\)\(([^)]*)\)\{0,1\}!\{0,1\}: */- /p')"
  [[ -n "$notes" ]] || notes="- Maintenance release $version."
fi
if ((${#notes} > NOTES_MAX)); then
  notes="${notes:0:$((NOTES_MAX - 2))}"
  notes="${notes%$'\n'*}"$'\n…'
fi
notes_es=""
if [[ -n "$notes_es_file" ]]; then
  notes_es="$(cat "$notes_es_file")"
  ((${#notes_es} <= NOTES_MAX)) || die "--notes-es is longer than $NOTES_MAX characters"
fi

# --- credentials ----------------------------------------------------------
key="${PLAY_SERVICE_ACCOUNT_JSON:-$HOME/.config/agentd-app/play-service-account.json}"
[[ -f "$key" ]] || die "service account key not found: $key (README \"Release\")"
mode="$(stat -c %a "$key" 2>/dev/null || stat -f %Lp "$key")"
[[ "$mode" == 600 || "$mode" == 400 ]] || die "$key must be mode 0600 (chmod 600), it is $mode"
case "$(cd "$(dirname "$key")" && pwd -P)/" in
  "$(pwd -P)"/*) die "$key is inside the repository; keep it out (~/.config/agentd-app/)" ;;
esac
email="$(jq -er .client_email "$key")" || die "$key has no client_email"
token_uri="$(jq -er '.token_uri // "https://oauth2.googleapis.com/token"' "$key")"

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now="$(date +%s)"
header="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)"
claims="$(jq -cn --arg iss "$email" --arg scope "$SCOPE" --arg aud "$token_uri" --argjson iat "$now" \
  '{iss:$iss,scope:$scope,aud:$aud,iat:$iat,exp:($iat+3600)}' | b64url)"
# The private key goes to openssl through a pipe, never to disk or argv.
sig="$(printf '%s.%s' "$header" "$claims" \
  | openssl dgst -sha256 -sign <(jq -r .private_key "$key") -binary | b64url)" \
  || die "could not sign the token request with $key"
token="$(curl -sS --fail-with-body "$token_uri" \
  --data-urlencode 'grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer' \
  --data-urlencode "assertion=$header.$claims.$sig" | jq -er .access_token)" \
  || die "token request failed for $email"

# api METHOD PATH [curl args...]: JSON API call; the token travels in a curl
# config on a pipe, so it is not in any process's argv.
api() {
  local method="$1" path="$2"; shift 2
  local out
  out="$(curl -sS --fail-with-body -X "$method" --config <(printf 'header = "Authorization: Bearer %s"\n' "$token") \
    "$@" "$API$path")" || { echo "$out" >&2; return 1; }
  printf '%s' "$out"
}

base="/androidpublisher/v3/applications/$PACKAGE/edits"
edit=""
cleanup() {
  if [[ -n "$edit" ]]; then
    api DELETE "$base/$edit" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

say "$PACKAGE $release_name -> track $track$($dry && echo ' (dry run)')"
edit="$(api POST "$base" -H 'Content-Type: application/json' -d '{}' | jq -er .id)" || die "edits.insert failed"
say "edit $edit opened"

# Resumable upload: start a session, then send the whole file to it.
size="$(wc -c <"$aab" | tr -d ' ')"
session="$(curl -sS --fail-with-body -D - -o /dev/null -X POST \
  --config <(printf 'header = "Authorization: Bearer %s"\n' "$token") \
  -H 'Content-Type: application/json' -H 'X-Upload-Content-Type: application/octet-stream' \
  -H "X-Upload-Content-Length: $size" -d '{}' \
  "$API/upload$base/$edit/bundles?uploadType=resumable" \
  | tr -d '\r' | sed -n 's/^[Ll]ocation: *//p')" || die "bundle upload session failed"
[[ -n "$session" ]] || die "bundle upload session returned no Location"
say "uploading $aab ($size bytes)"
uploaded="$(curl -sS --fail-with-body -X PUT \
  --config <(printf 'header = "Authorization: Bearer %s"\n' "$token") \
  -H 'Content-Type: application/octet-stream' --data-binary "@$aab" "$session" \
  | jq -er .versionCode)" || die "bundle upload failed"
[[ "$uploaded" == "$code" ]] || die "Play read versionCode $uploaded, the file name says $code"
say "bundle versionCode $uploaded uploaded"

body="$(jq -cn --arg track "$track" --arg name "$release_name" --arg code "$code" --arg notes "$notes" --arg es "$notes_es" \
  '{track:$track,releases:[{name:$name,versionCodes:[$code],status:"completed",
    releaseNotes:([{language:"en-US",text:$notes}] + if $es == "" then [] else [{language:"es-ES",text:$es}] end)}]}')"
api PUT "$base/$edit/tracks/$track" -H 'Content-Type: application/json' -d "$body" >/dev/null \
  || die "tracks.update $track failed"
say "release \"$release_name\" set on $track"

if $dry; then
  api POST "$base/$edit:validate" >/dev/null || die "edits.validate failed"
  say "dry run: edit validated, deleting it; nothing published"
  exit 0
fi

commit="$base/$edit:commit?changesInReviewBehavior=ERROR_IF_IN_REVIEW"
if $no_review; then commit+="&changesNotSentForReview=true"; fi
api POST "$commit" >/dev/null || die "edits.commit failed (changes in review: wait; after a rejection: --no-review)"
edit=""
if $no_review; then
  say "committed $release_name to $track, nothing sent for review (Play Console > Publishing overview)"
else
  say "published $release_name to $track"
fi
