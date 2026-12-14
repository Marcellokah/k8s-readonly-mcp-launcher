#!/usr/bin/env bash
# Read/write the bearer token of one token account in a private dotenv file.
#
#   env-token.sh var <account>          -> prints the variable name, e.g. K8S_MCP_DEV_TOKEN
#   env-token.sh get <account>          -> prints the token (for scripts, not for humans)
#   env-token.sh set <account> <token>  -> adds or replaces the line, keeps the file chmod 600
#
# Configuration:
#   K8S_MCP_ENV_FILE      dotenv file (default: ~/.config/k8s-readonly-mcp/.env)
#   K8S_MCP_TOKEN_PREFIX  variable prefix (default: K8S_MCP -> K8S_MCP_<ACCOUNT>_TOKEN)
set -euo pipefail

ENVFILE="${K8S_MCP_ENV_FILE:-$HOME/.config/k8s-readonly-mcp/.env}"
PREFIX="${K8S_MCP_TOKEN_PREFIX:-K8S_MCP}"
CMD="${1:?usage: env-token.sh var|get|set <account> [token]}"
ACC="${2:?account name required}"

if ! [[ "$ACC" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "Invalid account name: '$ACC' (allowed: letters, digits, '-' and '_')" >&2
  exit 1
fi
if ! [[ "$PREFIX" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
  echo "Invalid K8S_MCP_TOKEN_PREFIX: '$PREFIX'" >&2
  exit 1
fi
VAR="${PREFIX}_$(printf '%s' "$ACC" | tr '[:lower:]-' '[:upper:]_')_TOKEN"

case "$CMD" in
  var) echo "$VAR" ;;
  get)
    [ -f "$ENVFILE" ] || exit 0
    sed -n "s/^${VAR}=//p" "$ENVFILE" | tail -1 | sed "s/^[\"']//; s/[\"']\$//" | tr -d '\r\n'
    ;;
  set)
    TOKEN="${3:?token required}"
    mkdir -p "$(dirname "$ENVFILE")"
    touch "$ENVFILE"
    chmod 600 "$ENVFILE"
    TMP="$(mktemp)"
    chmod 600 "$TMP"
    # The token is passed through the environment, never on a command line (ps).
    TOKEN="$TOKEN" VAR="$VAR" awk '
      $0 ~ "^" ENVIRON["VAR"] "=" { print ENVIRON["VAR"] "=" ENVIRON["TOKEN"]; f=1; next }
      { print }
      END { if (!f) print ENVIRON["VAR"] "=" ENVIRON["TOKEN"] }' "$ENVFILE" > "$TMP"
    cat "$TMP" > "$ENVFILE"
    rm -f "$TMP"
    ;;
  *)
    echo "Unknown command: $CMD (var | get | set)" >&2
    exit 1
    ;;
esac
