#!/usr/bin/env bash
# Usage: netlify-delete-preview.sh
# Env: NETLIFY_AUTH_TOKEN, NETLIFY_SITE_ID, PREVIEW_ALIAS
set -euo pipefail

: "${NETLIFY_AUTH_TOKEN:?}" "${NETLIFY_SITE_ID:?}" "${PREVIEW_ALIAS:?}"
api=${NETLIFY_API_URL:-https://api.netlify.com/api/v1}

response=$(mktemp)
trap 'rm -f "$response"' EXIT

# Prints the HTTP status and leaves the body in $response. The token goes through
# curl's config on stdin so that it never shows in the process arguments.
netlify() {
  curl -sS -o "$response" -w '%{http_code}' -X "$1" -K - "$api$2" <<<"header = \"Authorization: Bearer $NETLIFY_AUTH_TOKEN\""
}

fail() {
  echo "::error::$1 (HTTP $2): $(jq -c '.message // .' "$response" 2>/dev/null || cat "$response")" >&2
  exit 1
}

# The branch filter of the API is checked again on each deploy: a deploy of
# another alias, or of production, must never be deleted.
deploy_ids=()
for ((page = 1; ; page++)); do
  if ((page > 50)); then
    echo "::error::More than 50 pages of deploys for the alias $PREVIEW_ALIAS: nothing deleted" >&2
    exit 1
  fi
  status=$(netlify GET "/sites/$NETLIFY_SITE_ID/deploys?branch=$PREVIEW_ALIAS&per_page=100&page=$page")
  [ "$status" = 200 ] || fail "Cannot list the deploys of the site" "$status"
  [ "$(jq length "$response")" -gt 0 ] || break
  mapfile -t -O "${#deploy_ids[@]}" deploy_ids < <(jq -r --arg alias "$PREVIEW_ALIAS" '.[] | select(.branch == $alias and .context != "production") | .id' "$response")
done

deleted=0
for id in "${deploy_ids[@]}"; do
  status=$(netlify DELETE "/deploys/$id")
  case $status in
    200 | 204 | 404) deleted=$((deleted + 1)) ;;
    # A deploy stuck in the preparing state cannot be deleted; Netlify drops it
    # with its retention.
    405) echo "::warning::Deploy $id left in place (HTTP 405): $(jq -c '.message // .' "$response" 2>/dev/null || cat "$response")" ;;
    *) fail "Cannot delete the deploy $id" "$status" ;;
  esac
done
echo "Deleted $deleted deploys of the alias $PREVIEW_ALIAS"
