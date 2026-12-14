#!/usr/bin/env node
// Generate a kubeconfig (as JSON - valid YAML, so no quoting pitfalls) for one
// environment of the connection file. The result contains NO secret: the bearer
// token is fetched at request time by the exec credential plugin (k8s-token.sh).
//
// Usage: gen-kubeconfig.mjs <connection.json> <env> <launcher-dir> [context-prefix]
import { readFileSync } from "node:fs";
import { isAbsolute, join } from "node:path";
import { fileURLToPath } from "node:url";

export class ConfigError extends Error {}

/** Environment names: every top-level key that does not start with "_". */
export function envNames(cfg) {
  return Object.keys(cfg).filter((k) => !k.startsWith("_"));
}

/**
 * Resolve one environment, applying "sameAs" inheritance.
 * sameAs inherits the cluster settings (server, TLS, tokenAccount) but NEVER the
 * namespace: two environments on the same cluster live in different namespaces.
 */
export function resolveEnv(cfg, name) {
  let e = name.startsWith("_") ? undefined : cfg[name];
  if (!e) throw new ConfigError(`Unknown env: ${name} (available: ${envNames(cfg).join(", ")})`);
  if (e.sameAs) {
    const base = cfg[e.sameAs];
    if (!base || e.sameAs.startsWith("_")) throw new ConfigError(`"${name}".sameAs points to an unknown env: ${e.sameAs}`);
    if (base.sameAs) throw new ConfigError(`Chained sameAs is not supported (${name} -> ${e.sameAs} -> ${base.sameAs})`);
    // eslint-disable-next-line no-unused-vars
    const { namespace: _dropped, ...inherited } = base;
    e = { ...inherited, ...e };
  }
  if (!e.server) throw new ConfigError(`Incomplete config (${name}): "server" (the kube API server URL) is required`);
  return e;
}

/** The three TLS modes are mutually exclusive; client-go rejects a cluster with two. */
export function clusterEntry(e, dir) {
  const cluster = { server: e.server };
  if (e.insecureSkipTlsVerify) {
    cluster["insecure-skip-tls-verify"] = true;
  } else if (e.certificateAuthority) {
    cluster["certificate-authority"] = isAbsolute(e.certificateAuthority)
      ? e.certificateAuthority
      : join(dir, e.certificateAuthority);
  } else if (e.caData) {
    cluster["certificate-authority-data"] = e.caData;
  }
  return cluster;
}

export function buildKubeconfig(cfg, name, dir, prefix = "mcp") {
  const e = resolveEnv(cfg, name);
  // sameAs means "same cluster", hence the same credential: one token serves
  // every namespace on that cluster. Override with "tokenAccount" for separate RBAC.
  const tokenAccount = e.tokenAccount || e.sameAs || name;
  const ctx = `${prefix}-${name}`;
  return {
    apiVersion: "v1",
    kind: "Config",
    clusters: [{ name: ctx, cluster: clusterEntry(e, dir) }],
    users: [
      {
        name: ctx,
        user: {
          exec: {
            apiVersion: "client.authentication.k8s.io/v1",
            command: join(dir, "k8s-token.sh"),
            args: [tokenAccount],
            interactiveMode: "Never",
            provideClusterInfo: false,
          },
        },
      },
    ],
    contexts: [{ name: ctx, context: { cluster: ctx, user: ctx, namespace: e.namespace || "default" } }],
    "current-context": ctx,
  };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [confPath, name, dir, prefix] = process.argv.slice(2);
  if (!confPath || !name || !dir) {
    console.error("Usage: gen-kubeconfig.mjs <connection.json> <env> <launcher-dir> [context-prefix]");
    process.exit(2);
  }
  try {
    const cfg = JSON.parse(readFileSync(confPath, "utf8"));
    process.stdout.write(JSON.stringify(buildKubeconfig(cfg, name, dir, prefix || undefined), null, 2) + "\n");
  } catch (err) {
    console.error(err instanceof ConfigError ? err.message : `Cannot read ${confPath}: ${err.message}`);
    process.exit(1);
  }
}
