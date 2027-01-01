// Test the generated browser bundle and real native CLI without network.
// Node 24+; usage: node tests/test_pocketweb_interop.cjs <native binary> [bundle]
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const vm = require("node:vm");
const crypto = require("node:crypto");
const zlib = require("node:zlib");
const cp = require("node:child_process");
const binary = path.resolve(process.argv[2]);
const bundle = path.resolve(process.argv[3] || "docs/pocket.js");
const box = {Blob, Response, CompressionStream, DecompressionStream,
  TextEncoder, TextDecoder, crypto: crypto.webcrypto, decodeURIComponent};
vm.createContext(box);
vm.runInContext(fs.readFileSync(bundle, "utf8"), box);
const hash = text => crypto.createHash("sha256").update(text).digest("hex");
const decompress = data => zlib.inflateRawSync(Buffer.from(data, "base64url")).toString("utf8");
let count = 0;
async function check(name, body) {
  await body(); count++; console.log("[OK]", name);
}
async function main() {
  for (const [label, original] of [
    ["empty", ""], ["ASCII", "Hello PocketWeb"],
    ["Unicode", "Olá! ação ç ☀️ 漢字"],
    ["HTML", "<h1>Neutral</h1><p>test &amp; text</p>"],
    ["repetitive", "Olá, teste Nim. UTF-8: ação, ç, ☀️.\n".repeat(2000)],
  ]) {
    await check("web round trip " + label, async () => {
      const payload = await box.pocketPack(original);
      const a = payload.split(";");
      assert.equal(a.length, 5);
      assert.equal(a[3], hash(original));
      assert.equal(decompress(a[4]), original);
      assert.equal(await box.pocketUnpack(payload), original);
    });
  }
  const work = fs.mkdtempSync(path.join(os.tmpdir(), "floppy-interop-"));
  let native;
  try {
    native = JSON.parse(cp.execFileSync(binary, ["--pack", "https://example.invalid/fixture"], {
      cwd: work, encoding: "utf8", timeout: 10000,
      env: {...process.env, HOME: work, USERPROFILE: work}
    }));
  } finally { fs.rmSync(work, {recursive: true, force: true}); }
  const fragment = native.boot_url.split("#")[1];
  const n = fragment.split(";");
  await check("native CLI link recovered by browser reader", async () => {
    assert.equal(n.length, 6);
    assert.equal(n[3], native.sha256);
    assert.equal(n[4], hash(n[5]));
    const expected = decompress(n[5]);
    assert.ok(expected.includes("PocketWeb Pure Nim"));
    assert.ok(expected.includes("https://example.invalid/fixture"));
    assert.equal(await box.pocketUnpack(fragment), expected);
    assert.equal(await box.pocketUnpack("#" + fragment), expected);
  });
  const web = (await box.pocketPack("neutral test")).split(";");
  const badCases = [
    ["web hash mismatch", [...web.slice(0,3), "0".repeat(64), web[4]]],
    ["web missing hash", [...web.slice(0,3), "", web[4]]],
    ["web malformed hash", [...web.slice(0,3), "G".repeat(64), web[4]]],
    ["wrong part", [web[0], web[1], "[1/2]", ...web.slice(3)]],
    ["invalid base64", [...web.slice(0,4), web[4] + "!"]],
    ["noncanonical base64", [...web.slice(0,4), web[4] + "="]],
    ["native unequal hashes", [...n.slice(0,4), "0".repeat(64), n[5]]],
    ["native encoded digest mismatch", [...n.slice(0,3), "0".repeat(64), "0".repeat(64), n[5]]],
    ["native encoded data corrupted", [...n.slice(0,5), (n[5][0] === "A" ? "B" : "A") + n[5].slice(1)]],
  ];
  for (const [name, parts] of badCases) {
    await check(name + " rejected", async () => {
      await assert.rejects(() => box.pocketUnpack(parts.join(";")));
    });
  }
  console.log(count + "/" + count + " interop checks passed");
}
main().catch(err => { console.error(err); process.exitCode = 1; });
