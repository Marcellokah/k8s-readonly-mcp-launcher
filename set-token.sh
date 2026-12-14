#!/usr/bin/env bash
# Store a bearer token for one token account (see env-token.sh for where it goes).
#
# Why not just edit the file by hand? Because a wrong value (a URL, a hostname, a
# whole kubeconfig) only shows up later as a 401. This script reads the token,
# checks that it looks like a token, saves it, then READS IT BACK and compares.
# It never prints the token: only its length and the first/last 4 characters.
#
# Usage:
#   ./set-token.sh <account>                # prompts (input hidden, paste works), then Enter
#   ./set-token.sh <account> --clipboard    # reads the clipboard (pbpaste / wl-paste / xclip)
#   cat token.txt | ./set-token.sh <account> --stdin
#   add --force to accept a token shorter than 100 characters
set -euo pipefail

ACCOUNT=""
MODE="prompt"
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --clipboard) MODE="clipboard" ;;
    --stdin) MODE="stdin" ;;
    --force) FORCE=1 ;;
    -*) echo "Unknown option: $arg (--clipboard | --stdin | --force)" >&2; exit 1 ;;
    *)
      if [ -n "$ACCOUNT" ]; then echo "Only one account name expected." >&2; exit 1; fi
      ACCOUNT="$arg" ;;
  esac
done
if [ -z "$ACCOUNT" ]; then
  echo "Usage: set-token.sh <account> [--clipboard|--stdin] [--force]" >&2
  exit 1
fi

read_clipboard() {
  if command -v pbpaste >/dev/null 2>&1; then pbpaste
  elif command -v wl-paste >/dev/null 2>&1; then wl-paste --no-newline
  elif command -v xclip >/dev/null 2>&1; then xclip -selection clipboard -o
  else echo "No clipboard tool found (pbpaste, wl-paste or xclip)." >&2; return 1
  fi
}

case "$MODE" in
  clipboard)
    TOKEN="$(read_clipboard)"
    echo "Source: clipboard" >&2
    ;;
  stdin)
    TOKEN="$(cat)"
    echo "Source: stdin" >&2
    ;;
  prompt)
    printf 'Paste the bearer token for "%s" (input is hidden), then press Enter: ' "$ACCOUNT" >&2
    IFS= read -rs TOKEN
    printf '\n' >&2
    ;;
esac

# Strip whitespace: copying often drags a newline or tab along, which would cause a 401.
TOKEN="$(printf '%s' "$TOKEN" | tr -d '\r\n\t ')"

if [ -z "$TOKEN" ]; then
  echo "ERROR: the token is empty. (Empty clipboard? The prompt hides input, but pasting works.)" >&2
  exit 1
fi

# Common mistakes. The hostname case is real: a hostname copied from the browser
# such as "dashboard.dev.example.com" also splits into three dot-separated parts,
# just like a JWT, so a plain "has two dots" shape check would let it through.
# Hostnames are lowercase; a JWT always starts with "eyJ", so it never matches.
case "$TOKEN" in
  http://*|https://*)
    echo "ERROR: this is a URL, not a token. The API server URL belongs in the connection file." >&2
    exit 1 ;;
  *apiVersion:*|*clusters:*)
    echo "ERROR: this is a kubeconfig, not a token. Take the token from its users[].user.token field." >&2
    exit 1 ;;
  *\"*|*\'*|*\\*)
    echo "ERROR: the value contains quotes or backslashes - not a bearer token." >&2
    exit 1 ;;
esac
if [[ "$TOKEN" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+(:[0-9]+)?(/.*)?$ ]]; then
  echo "ERROR: this looks like a hostname, not a token (the clipboard still holds a copied address?)." >&2
  exit 1
fi

# Kubernetes ServiceAccount / dashboard login tokens are JWTs, several hundred
# characters long. Anything under 100 is almost always a copy-paste mistake.
if [ "${#TOKEN}" -lt 100 ] && [ "$FORCE" != 1 ]; then
  echo "ERROR: the token is only ${#TOKEN} characters; Kubernetes ServiceAccount tokens are several hundred." >&2
  echo "The clipboard probably holds something else. If it really is right, repeat with --force." >&2
  exit 1
fi

# For a JWT, show useful claims from the payload - never the token itself.
if [ "$(printf '%s' "$TOKEN" | awk -F. '{print NF}')" = "3" ]; then
  # shellcheck disable=SC2016  # JS template literals, not shell expansions
  printf '%s' "$TOKEN" | node -e '
    let raw = ""
    process.stdin.on("data", (d) => (raw += d)).on("end", () => {
      try {
        const p = JSON.parse(Buffer.from(raw.split(".")[1], "base64url").toString("utf8"))
        const exp = p.exp ? new Date(p.exp * 1000).toISOString() : "<no expiry>"
        const sa = p["kubernetes.io"]?.serviceaccount?.name || p.sub || "<unknown>"
        const ns = p["kubernetes.io"]?.namespace || "<unknown>"
        console.error(`JWT detected - issuer: ${p.iss || "<none>"}`)
        console.error(`  serviceaccount: ${sa}   namespace: ${ns}   expires: ${exp}`)
        if (p.exp && p.exp * 1000 < Date.now()) console.error("  WARNING: this token has ALREADY EXPIRED.")
      } catch { console.error("(Looks like a JWT, but the payload cannot be decoded - continuing.)") }
    })
  ' || true
else
  echo "(Not a JWT - opaque token, fine.)" >&2
fi

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$DIR/env-token.sh" set "$ACCOUNT" "$TOKEN"

# Read it back: this is the point - never believe it is stored when it is not.
BACK="$("$DIR/env-token.sh" get "$ACCOUNT")"
if [ "$BACK" != "$TOKEN" ]; then
  echo "ERROR: the value read back does NOT match what was stored. The entry is unusable." >&2
  exit 1
fi

echo "OK - stored and verified: $("$DIR/env-token.sh" var "$ACCOUNT") (${#TOKEN} characters, ${TOKEN:0:4}…${TOKEN: -4})" >&2
