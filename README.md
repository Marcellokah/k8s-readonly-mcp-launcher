# k8s-readonly-mcp-launcher

A **hardened read-only launcher for [kubernetes-mcp-server](https://github.com/containers/kubernetes-mcp-server)**.

This is *not* an MCP server of its own. The MCP server is the open-source `kubernetes-mcp-server` project, and all credit for it goes to its authors. This repository is the small layer of shell and Node around it that I use to give an AI assistant safe, read-only access to several Kubernetes clusters and namespaces. It keeps the bearer token out of every config file, and it fails early and clearly when something is wrong.

## What the launcher adds

| Concern | What `run.sh` does |
| --- | --- |
| **Read-only** | Always starts the server with `--read-only` (only tools marked read-only: get, list, logs, events) **and** `--disable-destructive`, in case a tool's annotations are incomplete. It also passes `--disable-multi-cluster`, so the assistant can't switch context. |
| **No token in the kubeconfig** | The generated kubeconfig has no `token` field. It uses a client-go [exec credential plugin](https://kubernetes.io/docs/reference/access-authn-authz/authentication/#client-go-credential-plugins) (`k8s-token.sh`) that reads the token from a private `chmod 600` dotenv file at request time. The kubeconfig can be regenerated, inspected or leaked without exposing the credential. |
| **Kubeconfig from JSON** | One small JSON file describes every environment: API server URL, default namespace and TLS. The kubeconfig is regenerated from it on every launch, so it never drifts. |
| **`sameAs` inheritance** | Two environments on the same cluster (say `dev` and `test` in different namespaces) share the server, TLS settings and token, but **never** the namespace. One token covers the whole cluster, and `tokenAccount` overrides this when RBAC differs. |
| **Fail fast** | If the token is missing, the launcher exits at startup with the exact command that fixes it, instead of returning a confusing 401 on the assistant's first tool call. |
| **Token input that checks itself** | `set-token.sh` rejects the usual copy-paste mistakes (a URL, a hostname, a whole kubeconfig, a truncated value). It shows the JWT's service account, namespace and expiry without printing the token, then **reads the stored value back** and compares it. |
| **Pinned server version** | `npx kubernetes-mcp-server@<pinned>`, never `@latest`, so the server's behaviour cannot change silently between two launches. |
| **Clean stdio** | `--log-file stderr`. In stdio mode stdout is the MCP protocol channel, and stray log lines there corrupt it. |

## Requirements

- bash, Node.js 22 or newer (for `npx` and the kubeconfig generator)
- A Kubernetes **bearer token** with read access, ideally a ServiceAccount bound to the `view` ClusterRole or a namespace-scoped `Role`. The launcher does not create it for you.
- No `kubectl` needed: `kubernetes-mcp-server` is a Go binary that calls the API directly.

## Setup

```bash
git clone https://github.com/Marcellokah/k8s-readonly-mcp-launcher.git
cd k8s-readonly-mcp-launcher

# 1. Describe your clusters (this file is git-ignored)
cp examples/k8s-connection.example.json k8s-connection.local.json
$EDITOR k8s-connection.local.json

# 2. Store a token per cluster (input hidden, validated, read back)
./set-token.sh dev            # or: ./set-token.sh dev --clipboard / --stdin

# 3. Try it
./run.sh dev
```

### Connection file

```json
{
  "dev":  { "server": "https://k8s-api.dev.example.com:6443", "namespace": "my-app-dev" },
  "test": { "sameAs": "dev", "namespace": "my-app-test" },
  "uat":  { "server": "https://k8s-api.uat.example.com:6443", "namespace": "my-app-uat",
            "certificateAuthority": "certs/uat-ca.pem" }
}
```

Environment names are free-form: every top-level key not starting with `_` is one. Per environment:

| Key | Meaning |
| --- | --- |
| `server` | Kubernetes **API server** URL (from `clusters[].cluster.server` of an existing kubeconfig, *not* the dashboard URL). Required unless `sameAs`. |
| `namespace` | Default namespace for tool calls (default: `default`). Never inherited. |
| `sameAs` | Inherit `server`, TLS and token account from another environment. One level only. |
| `certificateAuthority` / `caData` / `insecureSkipTlsVerify` | TLS: CA file path (relative to the launcher directory), base64 CA data, or no verification (last resort). Mutually exclusive, checked in that order of precedence: insecure, file, data. |
| `tokenAccount` | Which stored token to use (default: the `sameAs` target, or the environment's own name). |

### Environment variables

| Variable | Default | Meaning |
| --- | --- | --- |
| `K8S_CONN_FILE` | `./k8s-connection.local.json` | connection file |
| `K8S_MCP_ENV_FILE` | `~/.config/k8s-readonly-mcp/.env` | private dotenv file holding the tokens |
| `K8S_MCP_TOKEN_PREFIX` | `K8S_MCP` | token variable prefix: `K8S_MCP_<ACCOUNT>_TOKEN` |
| `K8S_MCP_STATE_DIR` | `./.state` | where generated kubeconfigs are written (`chmod 700`, files `600`) |
| `K8S_MCP_VERSION` | pinned in `run.sh` | `kubernetes-mcp-server` version to run |
| `K8S_MCP_CONTEXT_PREFIX` | `mcp` | kubeconfig context name prefix |

### MCP client example

Register one server entry per environment. Claude Code (`.mcp.json`), Claude Desktop and most other clients use this shape:

```json
{
  "mcpServers": {
    "k8s-dev": {
      "command": "/absolute/path/to/k8s-readonly-mcp-launcher/run.sh",
      "args": ["dev"]
    },
    "k8s-uat": {
      "command": "/absolute/path/to/k8s-readonly-mcp-launcher/run.sh",
      "args": ["uat"],
      "env": { "K8S_MCP_ENV_FILE": "/absolute/path/to/private/.env" }
    }
  }
}
```

## Development

```bash
npm ci
npm test      # kubeconfig generation, token scripts and run.sh fail-fast, against temp files
npm run lint  # ESLint + ShellCheck
```

The tests never contact a cluster and never start `kubernetes-mcp-server`.

## Limitations

- **Read-only is enforced by the upstream server's flags.** The launcher relies on `--read-only` / `--disable-destructive` in `kubernetes-mcp-server`. Real protection belongs in RBAC: give the token a read-only role. Treat the flags as a second layer.
- **Bearer tokens only.** No client certificates, OIDC login flows or cloud-provider auth plugins (`aws eks get-token`, `gke-gcloud-auth-plugin`), although `k8s-token.sh` is the place to add one.
- **Tokens are stored in a plain dotenv file** (mode 600), not in an OS keychain. Fine for a developer laptop. Use a secret manager-backed plugin for anything stricter.
- **The first launch downloads** `kubernetes-mcp-server` through `npx`. Pre-install it if your environment is offline.
- **Upstream flags can change.** The flags are known to work with the pinned version. Check the upstream changelog before raising `K8S_MCP_VERSION`.
- **Pod logs can contain secrets.** Read-only still lets the assistant read logs and resource specs (ConfigMaps, and Secrets if your RBAC allows them). Scope the role accordingly.

## License

The launcher scripts are [MIT](LICENSE). `kubernetes-mcp-server` is a separate project under its own license (Apache-2.0); it is downloaded at runtime, not redistributed here.
