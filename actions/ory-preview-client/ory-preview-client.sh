#!/usr/bin/env bash
# Usage: ory-preview-client.sh add|remove
# Env: ORY_API_KEY, ORY_URL, ORY_CLIENT_ID, ORY_REDIRECT_URI, ORY_POST_LOGOUT_REDIRECT_URI
set -euo pipefail

mode=${1:-}
case $mode in
  add | remove) ;;
  *) echo "usage: $0 add|remove" >&2; exit 2 ;;
esac
: "${ORY_API_KEY:?}" "${ORY_URL:?}" "${ORY_CLIENT_ID:?}" "${ORY_REDIRECT_URI:?}" "${ORY_POST_LOGOUT_REDIRECT_URI:?}"
max_writes=${ORY_MAX_WRITES:-6}

response=$(mktemp)
trap 'rm -f "$response"' EXIT

# Prints the HTTP status and leaves the body in $response. The key goes through
# curl's config on stdin so that it never shows in the process arguments.
ory_client() {
  local method=$1 body=${2:-}
  local args=(-sS -o "$response" -w '%{http_code}' -X "$method" -H 'Content-Type: application/json')
  [ -n "$body" ] && args+=(--data "$body")
  curl "${args[@]}" -K - "$ORY_URL/admin/clients/$ORY_CLIENT_ID" <<<"header = \"Authorization: Bearer $ORY_API_KEY\""
}

fail() {
  echo "::error::$1 (HTTP $2): $(jq -c '.error // .' "$response" 2>/dev/null || cat "$response")" >&2
  exit 1
}

# Ory Network answers 429 to bursts of writes on a client, far below the limits
# of its x-ratelimit headers, and lifts the block within a minute.
backoff() {
  echo "Ory answered HTTP $1, retrying"
  sleep "$(((1 << $2) + RANDOM % 3)).$((RANDOM % 10))"
}

# Ory applies a PATCH by reading, patching and writing the whole client, and
# supports no JSON Patch "test": of two concurrent PATCHes, the last one erases
# the other. Both lists therefore change in a single PATCH, checked by reading
# the client again.
writes=0
read_errors=0
while true; do
  status=$(ory_client GET)
  case $status in
    200) ;;
    429 | 5??)
      read_errors=$((read_errors + 1))
      ((read_errors < 7)) || fail "Cannot read the OAuth2 client $ORY_CLIENT_ID" "$status"
      backoff "$status" "$read_errors"
      continue
      ;;
    *) fail "Cannot read the OAuth2 client $ORY_CLIENT_ID" "$status" ;;
  esac

  patch=$(jq -c --arg mode "$mode" --arg redirect "$ORY_REDIRECT_URI" --arg logout "$ORY_POST_LOGOUT_REDIRECT_URI" '
    . as $client
    | [["post_logout_redirect_uris", $logout], ["redirect_uris", $redirect]]
    | map(.[0] as $list | .[1] as $uri | ($client[$list] // [] | index($uri)) as $index
      | if $mode == "add" then
          if $index == null then {op: "add", path: "/\($list)/-", value: $uri} else empty end
        else
          if $index != null then {op: "remove", path: "/\($list)/\($index)"} else empty end
        end)
    | if $mode == "add" then reverse else . end' "$response")

  if [ "$patch" = "[]" ]; then
    echo "$ORY_REDIRECT_URI and $ORY_POST_LOGOUT_REDIRECT_URI $([ "$mode" = add ] && echo present || echo absent) in the OAuth2 client $ORY_CLIENT_ID"
    exit 0
  fi
  if ((writes == max_writes)); then
    echo "::error::$mode still not applied after $max_writes writes" >&2
    exit 1
  fi

  writes=$((writes + 1))
  status=$(ory_client PATCH "$patch")
  case $status in
    200) sleep "$((1 + RANDOM % 3)).$((RANDOM % 10))" ;;
    429 | 5??) backoff "$status" "$writes" ;;
    *) fail "Cannot update the OAuth2 client $ORY_CLIENT_ID" "$status" ;;
  esac
done
