#!/usr/bin/env bash
# Hardened, read-only launcher for kubernetes-mcp-server
# (https://github.com/containers/kubernetes-mcp-server).
#
# - No kubectl needed: the server is a Go binary that calls the Kubernetes API directly.
# - The bearer token is NOT written into the kubeconfig. It comes from a private
#   dotenv file at request time, through the k8s-token.sh exec credential plugin.
# - The API server URL and namespace come from the (git-ignored) connection file.
# - Fails fast if the token is missing, instead of a 401 on the first tool call.
#
# Usage: run.sh <env>      (env = any top-level key of the connection file, e.g. dev)
#
# Configuration (all optional):
#   K8S_CONN_FILE          connection file     (default: <this dir>/k8s-connection.local.json)
#   K8S_MCP_STATE_DIR      where generated kubeconfigs go (default: <this dir>/.state)
#   K8S_MCP_VERSION        kubernetes-mcp-server version (default: pinned below)
#   K8S_MCP_CONTEXT_PREFIX kubeconfig context name prefix (default: mcp)
#   K8S_MCP_ENV_FILE, K8S_MCP_TOKEN_PREFIX  token storage, see env-token.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF="${K8S_CONN_FILE:-$DIR/k8s-connection.local.json}"
STATE_DIR="${K8S_MCP_STATE_DIR:-$DIR/.state}"
# Pinned on purpose: "@latest" via npx can silently change server behaviour
# between two launches. Bump deliberately: K8S_MCP_VERSION=x.y.z run.sh dev
VERSION="${K8S_MCP_VERSION:-0.0.66}"

if [ ! -f "$CONF" ]; then
  echo "Missing connection file: $CONF" >&2
  echo "Copy examples/k8s-connection.example.json there and fill in the API server URLs." >&2
  exit 1
fi

ENV_NAME="${1:-}"
if [ -z "$ENV_NAME" ]; then
  AVAIL="$(node -e 'const c=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(Object.keys(c).filter(k=>!k.startsWith("_")).join("|"))' "$CONF")"
  echo "Usage: run.sh <${AVAIL}>" >&2
  exit 1
fi
if ! [[ "$ENV_NAME" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "Invalid env name: '$ENV_NAME'" >&2
  exit 1
fi

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"
KCFG="$STATE_DIR/kubeconfig.$ENV_NAME.json"

# Regenerated on every launch from the connection file. Contains no secret.
if ! node "$DIR/lib/gen-kubeconfig.mjs" "$CONF" "$ENV_NAME" "$DIR" "${K8S_MCP_CONTEXT_PREFIX:-mcp}" > "$KCFG.tmp"; then
  rm -f "$KCFG.tmp"
  exit 1
fi
chmod 600 "$KCFG.tmp"
mv "$KCFG.tmp" "$KCFG"

# Which token account? Read it back from the generated kubeconfig, so the
# decision (sameAs -> the cluster's account) is made in exactly one place.
TOKEN_ACCOUNT="$(node -e '
  const k = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))
  process.stdout.write(k.users[0].user.exec.args[0])
' "$KCFG")"

# Fail fast: complain now, not with a 401 on the first tool call.
# The token itself is never printed; only its length is checked.
TOKEN_LEN="$("$DIR/env-token.sh" get "$TOKEN_ACCOUNT" | wc -c | tr -d ' ')"
if [ "${TOKEN_LEN:-0}" = "0" ]; then
  echo "No token (or an empty one) for account '$TOKEN_ACCOUNT' ($("$DIR/env-token.sh" var "$TOKEN_ACCOUNT"))." >&2
  echo "" >&2
  echo "Simplest fix (prompts, validates, reads back):" >&2
  echo "  $DIR/set-token.sh $TOKEN_ACCOUNT" >&2
  exit 1
fi

export KUBECONFIG="$KCFG"

# --read-only:             only tools with readOnlyHint (get/list/logs/events) are exposed
# --disable-destructive:   belt and braces, in case a tool's hints are incomplete
# --disable-multi-cluster: one context; do not offer context-switching tools
# --log-file stderr:       in stdio mode stdout is the protocol channel - logs go to stderr only
exec npx -y "kubernetes-mcp-server@$VERSION" \
  --read-only \
  --disable-destructive \
  --disable-multi-cluster \
  --cluster-provider kubeconfig \
  --kubeconfig "$KCFG" \
  --log-file stderr
