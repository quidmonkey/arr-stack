#!/usr/bin/env bash
# Approve a Moonlight pairing PIN without opening Sunshine's web page.
# Usage (on Nautilus, not as root): ./moonlight-pair.sh <pin> [device name]
# The first run asks for your Sunshine login and saves it, readable only by you.
set -euo pipefail

[[ ${1:-} =~ ^[0-9]{4}$ ]] || { echo "usage: $0 <4-digit pin> [device name]" >&2; exit 1; }
pin=$1
name=${2:-moonlight}
[[ $name != *[\"\\]* ]] || { echo "No quotes or backslashes in the name." >&2; exit 1; }
login=${XDG_CONFIG_HOME:-$HOME/.config}/moonlight-pair.curlrc

if [[ ! -f $login ]]; then
  read -rp "Sunshine username: " user
  read -rsp "Sunshine password: " password; echo
  value="$user:$password"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  (umask 077; printf 'user = "%s"\n' "$value" > "$login")
fi

# The certificate is self-signed; the request never leaves this PC.
# Prints the response body, then the HTTP status on its own line.
api() {
  curl -sk --max-time 15 -K "$login" -w '\n%{http_code}' "$@" https://localhost:47990/api/pin ||
    { echo "Couldn't reach Sunshine. Is it running?" >&2; exit 1; }
}
check_login() {
  [[ ${1##*$'\n'} != 401 ]] && return
  rm -f "$login"
  echo "Wrong username or password; run again." >&2
  exit 1
}

# Sunshine wants the ID of the device that's waiting for its PIN.
waiting=$(api)
check_login "$waiting"
waiting=${waiting%$'\n'*}
count=$(jq '.pairings | length' <<< "$waiting")
if [[ $count != 1 ]]; then
  echo "Expected one device waiting to pair, found $count." >&2
  echo "Start pairing on one device only. Restarting Sunshine clears old requests." >&2
  exit 1
fi
id=$(jq -r '.pairings[0].id' <<< "$waiting")
echo "Pairing the device at $(jq -r '.pairings[0].address' <<< "$waiting")..."

# Origin satisfies Sunshine's CSRF check.
reply=$(api -H 'Content-Type: application/json' -H 'Origin: https://localhost:47990' \
  -d "{\"pin\":\"$pin\",\"name\":\"$name\",\"pairing_id\":\"$id\"}")
check_login "$reply"
code=${reply##*$'\n'}
body=${reply%$'\n'*}

if [[ $code == 200 && $body =~ \"status\"[[:space:]]*:[[:space:]]*\"?true ]]; then
  echo "Paired $name."
else
  echo "Not paired (HTTP $code): $body" >&2
  echo "Check that the PIN is still showing on the device." >&2
  exit 1
fi
