#!/bin/bash
# Offline tests. The app and gh are stand-ins. jq evaluates gh's actual --jq filter.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export tmp
app="$tmp/Mock.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/MacOS/VoXcribe" <<'APP'
#!/bin/bash
[[ "$1" == --check-update ]] || exit 2
echo "$reply"
exit "$status"
APP
cat > "$tmp/gh" <<'GH'
#!/bin/bash
set -eu
[[ "$GH_HOST" == github.com && "$GH_PROMPT_DISABLED" == 1 ]]
case "$1" in
  auth)
    [[ "$*" == "auth status --hostname github.com --active" ]]
    echo auth >> "$tmp/calls"
    echo "private auth output"
    exit "$auth"
    ;;
  api)
    [[ "$2 $3 $4 $5" == "--hostname github.com repos/lesa80/VoXcribe/releases?per_page=100 --jq" ]]
    echo api >> "$tmp/calls"
    [[ "$api" == 0 ]] || exit 1
    jq -r "$6" < "$tmp/releases"
    ;;
  *) exit 1 ;;
esac
GH
chmod +x "$app/Contents/MacOS/VoXcribe" "$tmp/gh"
# Source only the functions so the test never replaces or launches an application.
sed '/^main "\$@"$/d' Tools/update.sh > "$tmp/functions"
source "$tmp/functions"
caller_path=$tmp
curl() {
  if [[ "$*" == *https://raw.githubusercontent.com/lesa80/VoXcribe/main/latest.json ]]; then
    echo manifest >> "$tmp/calls"
    [[ -n "$manifest_data" ]] || return 22
    printf '%s' "$manifest_data"
    return
  fi
  [[ "$*" == *https://api.github.com/rate_limit ]] || return 1
  printf '{"resources":{"core":{"remaining":%s}}}' "$mock_remaining"
}
export status=0 reply=current auth=0 api=0
mock_remaining=0
installed=0.19.27
hash=$(printf 'a%.0s' {1..64})
cat > "$tmp/releases" <<JSON
[
 {"draft":true, "tag_name":"v9.0.0"},
 {"draft":false, "tag_name":"v2.0.0-rc1"},
 {"draft":false, "tag_name":"v0.20.9", "assets":[]},
 {"draft":false, "tag_name":"v0.20.10", "prerelease":true, "assets":[
   {"name":"VoXcribe-0.20.10.zip","state":"uploaded","digest":"sha256:$hash"}]}
]
JSON

expect() {
  : > "$tmp/calls"
  local out
  if out=$(check_release 2>"$tmp/stderr"); then
    [[ "$out" == "$1" ]] || { echo "Unexpected result: $out"; exit 1; }
  else
    [[ "$1" == failed ]] || { cat "$tmp/stderr"; exit 1; }
  fi
  [[ "$(paste -sd, "$tmp/calls")" == "$2" ]] || { echo "Unexpected gh calls"; exit 1; }
  if grep -q 'private auth output' "$tmp/stderr"; then exit 1; fi
}

expect current ""
status=1 reply=offline
expect failed ""
status=75
expect "0.20.10 $hash" auth,api
installed=0.21.0
expect current auth,api
# Even when a legacy app would report an exhausted quota, a valid manifest
# takes precedence. Never consult the API when the manifest is malformed.
installed=0.19.26
manifest_data='{"version":"0.20.10","prerelease":true,"sha256":{"zip":"'"$hash"'","dmg":"'"$hash"'"}}'
expect "0.20.10 $hash" manifest
valid=$manifest_data
manifest_data=${valid/0.20.10/0.19.26}
expect current manifest
manifest_data=${valid/0.20.10/0.19.9}
expect current manifest
manifest_data=${valid/0.20.10/0.20.10-invalid}
expect failed manifest
manifest_data=${valid/$hash/bad}
expect failed manifest
manifest_data='{}'
expect failed manifest
manifest_data=
installed=0.19.25
status=1 reply="GitHub не ответил на запрос. Повторите проверку позже."
mock_remaining=8
expect failed manifest
mock_remaining=0
expect "0.20.10 $hash" manifest,auth,api
installed=0.19.27
status=75 auth=1
expect failed auth
auth=0 api=1
expect failed auth,api
api=0
sed -i '' 's/sha256:/invalid:/' "$tmp/releases"
expect failed auth,api
# Ensure the missing CLI case is isolated even if Homebrew is present.
type() { return 1; }
expect failed ""
echo "PASS latest.json, public update, quota, legacy check, gh login, release selection and checksum errors"
