import assert from "node:assert/strict";
import test from "node:test";
import { buildManifest, handleRequest, isPrivateHost, isValidBundleID, xmlEscape } from "../src/index.js";

function manifestRequest(params) {
  const query = new URLSearchParams(params).toString();
  return new Request(`https://sign-manifest.example.workers.dev/manifest?${query}`);
}

test("health 回 ok", async () => {
  const res = handleRequest(new Request("https://sign-manifest.example.workers.dev/health"));
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true });
});

test("正常 manifest 產生", async () => {
  const res = handleRequest(manifestRequest({
    bundle: "com.example.app",
    version: "1.2.3",
    title: "測試 App",
    url: "http://192.168.1.20:8765/abc123.ipa",
  }));
  assert.equal(res.status, 200);
  assert.match(res.headers.get("content-type"), /text\/xml/);
  const body = await res.text();
  assert.match(body, /software-package/);
  assert.match(body, /com\.example\.app/);
  assert.match(body, /1\.2\.3/);
  assert.match(body, /測試 App/);
  assert.match(body, /http:\/\/192\.168\.1\.20:8765\/abc123\.ipa/);
});

test("XML escape 防注入", () => {
  assert.equal(xmlEscape(`<a href="x">&'</a>`), "&lt;a href=&quot;x&quot;&gt;&amp;&apos;&lt;/a&gt;");
  const manifest = buildManifest({
    bundle: "com.example.app",
    version: "1.0",
    title: "</string><script>alert(1)</script>",
    url: "http://10.0.0.5:8765/a.ipa?x=1&y=2",
  });
  assert.ok(!manifest.includes("<script>"));
  assert.match(manifest, /&lt;script&gt;/);
  assert.match(manifest, /x=1&amp;y=2/);
});

test("私人 IP 檢查", () => {
  for (const host of ["10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.0.10", "127.0.0.1", "iphone.local", "localhost"]) {
    assert.equal(isPrivateHost(host), true, host);
  }
  for (const host of ["8.8.8.8", "172.32.0.1", "192.169.0.1", "example.com", "evil.local.evil.com", "999.1.1.1", ""]) {
    assert.equal(isPrivateHost(host), false, host);
  }
});

test("公開 host 的 url 被拒絕，避免中繼濫用", async () => {
  const res = handleRequest(manifestRequest({
    bundle: "com.example.app",
    version: "1.0",
    title: "App",
    url: "https://example.com/evil.ipa",
  }));
  assert.equal(res.status, 400);
});

test("bundle 格式驗證", () => {
  assert.equal(isValidBundleID("com.example.app"), true);
  assert.equal(isValidBundleID("com.example.my-app2"), true);
  assert.equal(isValidBundleID(""), false);
  assert.equal(isValidBundleID("com..app"), false);
  assert.equal(isValidBundleID("com.example.app."), false);
  assert.equal(isValidBundleID("<script>"), false);
  assert.equal(isValidBundleID("a".repeat(256)), false);
});

test("參數缺失或過長回 400", async () => {
  const missing = handleRequest(manifestRequest({ bundle: "com.example.app" }));
  assert.equal(missing.status, 400);

  const longTitle = handleRequest(manifestRequest({
    bundle: "com.example.app",
    version: "1.0",
    title: "x".repeat(129),
    url: "http://192.168.1.2:8765/a.ipa",
  }));
  assert.equal(longTitle.status, 400);

  const badProtocol = handleRequest(manifestRequest({
    bundle: "com.example.app",
    version: "1.0",
    title: "App",
    url: "ftp://192.168.1.2/a.ipa",
  }));
  assert.equal(badProtocol.status, 400);
});

test("未知路徑 404、非 GET 405", () => {
  assert.equal(handleRequest(new Request("https://x.example/nope")).status, 404);
  assert.equal(
    handleRequest(new Request("https://x.example/manifest", { method: "POST" })).status,
    405
  );
});
