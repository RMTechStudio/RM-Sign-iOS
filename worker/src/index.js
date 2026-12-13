// RM 簽名「直接安裝」manifest 中繼（Cloudflare Worker）
//
// iOS OTA 安裝要求 manifest plist 必須放在 HTTPS 上，但 IPA 本體可以放在
// 手機本機的 HTTP 伺服器。這個 Worker 只做一件事：依 query 參數即時產生
// manifest XML，不儲存任何資料，IPA 與證書都不會經過這裡。
//
// GET /manifest?bundle=<bundle id>&version=<版本>&title=<名稱>&url=<本機 IPA 網址>
// GET /health -> {"ok":true}
//
// 安全限制：url 的 host 必須是私人/區網 IP 或 .local，避免被當成公開
// manifest 中繼濫用來散布任意 IPA。

const MAX_BUNDLE_LENGTH = 255;
const MAX_VERSION_LENGTH = 64;
const MAX_TITLE_LENGTH = 128;
const MAX_URL_LENGTH = 2048;

export function xmlEscape(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

export function isPrivateHost(hostname) {
  const host = String(hostname || "").toLowerCase();
  if (host === "localhost" || host.endsWith(".local")) return true;
  const parts = host.split(".");
  if (parts.length !== 4) return false;
  const octets = parts.map((part) => (/^\d{1,3}$/.test(part) ? Number(part) : NaN));
  if (octets.some((n) => Number.isNaN(n) || n < 0 || n > 255)) return false;
  const [a, b] = octets;
  if (a === 10) return true; // 10.0.0.0/8
  if (a === 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12
  if (a === 192 && b === 168) return true; // 192.168.0.0/16
  if (a === 127) return true; // loopback
  return false;
}

export function isValidBundleID(bundle) {
  return (
    typeof bundle === "string" &&
    bundle.length > 0 &&
    bundle.length <= MAX_BUNDLE_LENGTH &&
    /^[A-Za-z0-9][A-Za-z0-9.-]*$/.test(bundle) &&
    !bundle.includes("..") &&
    !bundle.endsWith(".") &&
    !bundle.endsWith("-")
  );
}

export function buildManifest({ bundle, version, title, url }) {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key>
          <string>software-package</string>
          <key>url</key>
          <string>${xmlEscape(url)}</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key>
        <string>${xmlEscape(bundle)}</string>
        <key>bundle-version</key>
        <string>${xmlEscape(version)}</string>
        <key>kind</key>
        <string>software</string>
        <key>title</key>
        <string>${xmlEscape(title)}</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
`;
}

function textResponse(body, status = 200, contentType = "text/plain; charset=utf-8") {
  return new Response(body, {
    status,
    headers: {
      "Content-Type": contentType,
      "Cache-Control": "no-store",
    },
  });
}

export function handleRequest(request) {
  const url = new URL(request.url);

  if (request.method !== "GET") {
    return textResponse("Method Not Allowed", 405);
  }

  if (url.pathname === "/health") {
    return new Response(JSON.stringify({ ok: true }), {
      status: 200,
      headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
    });
  }

  if (url.pathname !== "/manifest") {
    return textResponse("Not Found", 404);
  }

  const bundle = url.searchParams.get("bundle") || "";
  const version = url.searchParams.get("version") || "";
  const title = url.searchParams.get("title") || "";
  const assetURL = url.searchParams.get("url") || "";

  if (!isValidBundleID(bundle)) {
    return textResponse("Invalid bundle", 400);
  }
  if (!version || version.length > MAX_VERSION_LENGTH) {
    return textResponse("Invalid version", 400);
  }
  if (!title || title.length > MAX_TITLE_LENGTH) {
    return textResponse("Invalid title", 400);
  }
  if (!assetURL || assetURL.length > MAX_URL_LENGTH) {
    return textResponse("Invalid url", 400);
  }

  let parsed;
  try {
    parsed = new URL(assetURL);
  } catch {
    return textResponse("Invalid url", 400);
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    return textResponse("Invalid url protocol", 400);
  }
  if (!isPrivateHost(parsed.hostname)) {
    return textResponse("url host must be a private/local address", 400);
  }

  const manifest = buildManifest({ bundle, version, title, url: assetURL });
  return textResponse(manifest, 200, "text/xml; charset=utf-8");
}

export default {
  fetch(request) {
    return handleRequest(request);
  },
};
