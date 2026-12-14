#!/usr/bin/env bash
# client-go exec credential plugin: hands the bearer token to the Kubernetes API
# client at request time, read from the private dotenv file (see env-token.sh).
#
# That is why the generated kubeconfig contains NO token, only a reference to this script.
#
# Usage (called by the kubeconfig, not by you): k8s-token.sh <token-account>
set -euo pipefail

ACCOUNT="${1:-}"
if [ -z "$ACCOUNT" ]; then
  echo "Usage: k8s-token.sh <token-account>" >&2
  exit 1
fi

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOKEN="$("$DIR/env-token.sh" get "$ACCOUNT")"
if [ -z "$TOKEN" ]; then
  echo "No token found ($("$DIR/env-token.sh" var "$ACCOUNT") in ${K8S_MCP_ENV_FILE:-$HOME/.config/k8s-readonly-mcp/.env})." >&2
  echo "Add it with:  $DIR/set-token.sh $ACCOUNT" >&2
  exit 1
fi

# Tokens are base64/JWT-safe characters, so plain printf is safe JSON here;
# set-token.sh rejects whitespace and quotes on the way in.
printf '{"apiVersion":"client.authentication.k8s.io/v1","kind":"ExecCredential","status":{"token":"%s"}}\n' "$TOKEN"
