import { test } from "node:test";
import assert from "node:assert/strict";
import { buildKubeconfig, resolveEnv, clusterEntry, envNames } from "../lib/gen-kubeconfig.mjs";

const cfg = {
  _comment: "ignored",
  dev: { server: "https://k8s-api.dev.example.com:6443", namespace: "my-app-dev", caData: "Q0E=" },
  test: { sameAs: "dev", namespace: "my-app-test" },
  bare: { sameAs: "dev" },
  uat: { server: "https://k8s-api.uat.example.com:6443", namespace: "my-app-uat", tokenAccount: "uat-reader" },
  chained: { sameAs: "test", namespace: "x" },
  broken: { namespace: "no-server" },
};

test("keys starting with _ are comments, not environments", () => {
  assert.deepEqual(envNames(cfg), ["dev", "test", "bare", "uat", "chained", "broken"]);
  assert.throws(() => resolveEnv(cfg, "_comment"), /Unknown env/);
});

test("sameAs inherits server and TLS but never the namespace", () => {
  const e = resolveEnv(cfg, "test");
  assert.equal(e.server, "https://k8s-api.dev.example.com:6443");
  assert.equal(e.caData, "Q0E=");
  assert.equal(e.namespace, "my-app-test");
  const k = buildKubeconfig(cfg, "bare", "/opt/launcher");
  assert.equal(k.contexts[0].context.namespace, "default");
});

test("sameAs shares the cluster's token account; tokenAccount overrides", () => {
  assert.deepEqual(buildKubeconfig(cfg, "test", "/d").users[0].user.exec.args, ["dev"]);
  assert.deepEqual(buildKubeconfig(cfg, "dev", "/d").users[0].user.exec.args, ["dev"]);
  assert.deepEqual(buildKubeconfig(cfg, "uat", "/d").users[0].user.exec.args, ["uat-reader"]);
});

test("errors: unknown env, chained sameAs, missing server", () => {
  assert.throws(() => resolveEnv(cfg, "prod"), /Unknown env: prod \(available: dev, test/);
  assert.throws(() => resolveEnv(cfg, "chained"), /Chained sameAs is not supported/);
  assert.throws(() => resolveEnv(cfg, "broken"), /"server" \(the kube API server URL\) is required/);
  assert.throws(() => resolveEnv({ a: { sameAs: "zzz" } }, "a"), /unknown env: zzz/);
});

test("TLS modes are mutually exclusive, insecure wins, CA path is resolved", () => {
  const s = "https://k8s-api.example.com";
  assert.deepEqual(clusterEntry({ server: s, insecureSkipTlsVerify: true, caData: "x" }, "/d"), {
    server: s,
    "insecure-skip-tls-verify": true,
  });
  assert.deepEqual(clusterEntry({ server: s, certificateAuthority: "ca.pem", caData: "x" }, "/d"), {
    server: s,
    "certificate-authority": "/d/ca.pem",
  });
  assert.equal(clusterEntry({ server: s, certificateAuthority: "/etc/ca.pem" }, "/d")["certificate-authority"], "/etc/ca.pem");
  assert.deepEqual(clusterEntry({ server: s }, "/d"), { server: s });
});

test("generated kubeconfig uses an exec plugin and contains no token", () => {
  const k = buildKubeconfig(cfg, "dev", "/opt/launcher", "acme");
  assert.equal(k["current-context"], "acme-dev");
  const user = k.users[0].user;
  assert.equal(user.token, undefined);
  assert.equal(user.exec.command, "/opt/launcher/k8s-token.sh");
  assert.equal(user.exec.interactiveMode, "Never");
  assert.ok(!JSON.stringify(k).toLowerCase().includes("token\":"));
});
