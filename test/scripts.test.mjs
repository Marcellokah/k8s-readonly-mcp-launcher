// Exercise the shell scripts against a temporary token file (no cluster needed).
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("..", import.meta.url));
// A fake, JWT-shaped token: header {"alg":"none"}, payload with a far-future expiry.
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
const FAKE_JWT = `${b64({ alg: "none" })}.${b64({ sub: "system:serviceaccount:my-namespace:reader", exp: 4102444800, pad: "x".repeat(120) })}.sig`;

function run(script, args, { input, env = {} } = {}) {
  return spawnSync("bash", [join(root, script), ...args], {
    input,
    encoding: "utf8",
    env: { PATH: process.env.PATH, HOME: process.env.HOME, ...env },
  });
}

function sandbox() {
  const dir = mkdtempSync(join(tmpdir(), "k8s-launcher-"));
  return { dir, env: { K8S_MCP_ENV_FILE: join(dir, "sub", ".env") } };
}

test("env-token.sh: var name, set creates a 0600 file, set replaces, get reads back", () => {
  const { env } = sandbox();
  assert.equal(run("env-token.sh", ["var", "my-dev"], { env }).stdout.trim(), "K8S_MCP_MY_DEV_TOKEN");
  assert.equal(run("env-token.sh", ["var", "dev"], { env: { ...env, K8S_MCP_TOKEN_PREFIX: "ACME" } }).stdout.trim(), "ACME_DEV_TOKEN");
  assert.equal(run("env-token.sh", ["get", "dev"], { env }).stdout, "");
  assert.equal(run("env-token.sh", ["set", "dev", "first"], { env }).status, 0);
  assert.equal(run("env-token.sh", ["set", "dev", "second"], { env }).status, 0);
  assert.equal(run("env-token.sh", ["get", "dev"], { env }).stdout, "second");
  assert.equal(readFileSync(env.K8S_MCP_ENV_FILE, "utf8"), "K8S_MCP_DEV_TOKEN=second\n");
  assert.equal(statSync(env.K8S_MCP_ENV_FILE).mode & 0o777, 0o600);
});

test("env-token.sh rejects account names that could break the sed pattern", () => {
  const r = run("env-token.sh", ["get", "a.b/c"], sandbox());
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /Invalid account name/);
});

test("set-token.sh stores a valid token, verifies it and never prints it", () => {
  const { env } = sandbox();
  const r = run("set-token.sh", ["dev", "--stdin"], { input: FAKE_JWT + "\n", env });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /OK - stored and verified: K8S_MCP_DEV_TOKEN/);
  assert.match(r.stderr, /serviceaccount: system:serviceaccount:my-namespace:reader/);
  assert.ok(!r.stderr.includes(FAKE_JWT) && !r.stdout.includes(FAKE_JWT));
  assert.equal(run("env-token.sh", ["get", "dev"], { env }).stdout, FAKE_JWT);
});

for (const [name, value, msg] of [
  ["URL", "https://k8s-api.dev.example.com:6443", /this is a URL/],
  ["hostname", "dashboard.dev.example.com", /looks like a hostname/],
  ["kubeconfig", "apiVersion: v1 clusters: []", /this is a kubeconfig/],
  ["short value", "abc123", /only 6 characters/],
  ["empty", "   ", /the token is empty/],
]) {
  test(`set-token.sh rejects a ${name}`, () => {
    const { env } = sandbox();
    const r = run("set-token.sh", ["dev", "--stdin"], { input: value, env });
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, msg);
  });
}

test("set-token.sh --force accepts a short opaque token", () => {
  const { env } = sandbox();
  const r = run("set-token.sh", ["dev", "--stdin", "--force"], { input: "OpaqueToken42", env });
  assert.equal(r.status, 0, r.stderr);
});

test("k8s-token.sh emits an ExecCredential, or fails clearly without a token", () => {
  const { env } = sandbox();
  const missing = run("k8s-token.sh", ["dev"], { env });
  assert.notEqual(missing.status, 0);
  assert.match(missing.stderr, /No token found \(K8S_MCP_DEV_TOKEN/);
  run("env-token.sh", ["set", "dev", "abc.def.ghi"], { env });
  const cred = JSON.parse(run("k8s-token.sh", ["dev"], { env }).stdout);
  assert.deepEqual(cred, {
    apiVersion: "client.authentication.k8s.io/v1",
    kind: "ExecCredential",
    status: { token: "abc.def.ghi" },
  });
});

test("run.sh fails fast before launching anything when the token is missing", () => {
  const { dir, env } = sandbox();
  const conn = join(dir, "conn.json");
  writeFileSync(conn, JSON.stringify({ dev: { server: "https://k8s-api.dev.example.com:6443", namespace: "my-namespace" } }));
  const r = run("run.sh", ["dev"], { env: { ...env, K8S_CONN_FILE: conn, K8S_MCP_STATE_DIR: join(dir, "state") } });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /No token \(or an empty one\) for account 'dev'/);
  const kcfg = JSON.parse(readFileSync(join(dir, "state", "kubeconfig.dev.json"), "utf8"));
  assert.equal(kcfg.clusters[0].cluster.server, "https://k8s-api.dev.example.com:6443");
});

test("run.sh without an env lists the configured environments", () => {
  const { dir, env } = sandbox();
  const conn = join(dir, "conn.json");
  writeFileSync(conn, JSON.stringify({ _c: 1, staging: { server: "https://a.example.com" }, prod: { server: "https://b.example.com" } }));
  const r = run("run.sh", [], { env: { ...env, K8S_CONN_FILE: conn } });
  assert.equal(r.status, 1);
  assert.match(r.stderr, /Usage: run.sh <staging\|prod>/);
});
