import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

// Attest reviewed runtime bytes, not a clean audit. See patches/README.md.
const proofs = {
  "minimatch@3.1.5": {
    "package.json":
      "eefa1c89527d52bbb2e8b053fe8ecf3e3ced399bdba82cf27e0e92edfd833938",
    "minimatch.js":
      "746849f267c4868a53729225bd85c7dccd387712136fb305fcc0a3eadd4a3d9d",
  },
  "minimatch@11.0.10": {
    "package.json":
      "61fb2aeeb35887e9235d34ac6826005ee347406b93cc859e16d223bfdd2c8cca",
    "dist/commonjs/index.js":
      "3a1b002635ceba395e129af8cb390d6d85da6ff3009fdec6d6eddc33faa6257d",
    "dist/commonjs/assert-valid-pattern.js":
      "fcd3b0e6efee67b11249804cc64bf4d22c883395491f79bfb484869d61823600",
    "dist/commonjs/escape.js":
      "951ec60f05bb2ce5b802a81a25608b08b8fc6e972351152477aff6af8425c6dd",
    "dist/commonjs/unescape.js":
      "62202d293ceb3484667a75ad0d0a72f4d418288809bed1abf8ecf226ab8146b4",
    "dist/esm/index.js":
      "10de32724dc2c9971a1d6a4c3f78a992b8f5c8c1d140d7be092e9ca3eb0928d9",
    "dist/esm/assert-valid-pattern.js":
      "90e8d3327d573b9d2391edf03dc7d50c1c0b468d720a4c0fb4a08a36ee5c50dc",
    "dist/esm/escape.js":
      "866b7036b62593530a94d0ba5e491ba35b9f41adbccf5cde6174638ad5377592",
    "dist/esm/unescape.js":
      "be743543d520b616a924c9f58c1ff34413cc3bbb39d1ea4f234ce53b16a5554b",
  },
  "@isaacs/nonrecursive-glob-match@1.1.0": {
    "package.json":
      "8c5a050303b8ac93b506cbd1e67cc8e1a77b331b8fb16309581f4e4c97b20f60",
    "dist/commonjs/index.js":
      "db3fde86155ed1afb7bc7500ea5c2c6582b0c6322a64d03c3c7540cc614bf164",
    "dist/commonjs/parse-class.js":
      "7cb0ca86cf8daffc46ddacc8de1a835935bb6176761819d3bb98216fd25bbf5e",
    "dist/commonjs/numeric-range.js":
      "4c94f34dadcb418b41ee4cb4b0b96a0824e49ad106be1eabb1283fc1447ef868",
    "dist/commonjs/package.json":
      "8005a3491db7d92f36ac66369861589f9c47123d3a7c71e643fc2c06168cd45a",
    "dist/esm/index.js":
      "8d93365228c0d33af196fcd8a871e23d219b860a00d31f86e6d395bb3d5a0ee6",
    "dist/esm/parse-class.js":
      "26995e1481cf6853c33a541ebf30ee198e9d3796b15441f1cfdc128e3dbd0ab5",
    "dist/esm/numeric-range.js":
      "7ef4d4f83adb694298ac879aa5e9c43bce62f9ff30a990478a86c838384f59c3",
    "dist/esm/package.json":
      "3ca9d4afd21425087cf31893b8f9f63c81b0b8408db5e343ca76e5f8aa26ab9a",
  },
  "glob@14.0.6": {
    "package.json":
      "74728c4d0146f32e726f9cd2edc922733a101945686871cd0e236f05d80ff066",
    "dist/commonjs/index.js":
      "be0581401dff74824abe8ecd4f177d96535fdc1fe1b6698a9b4a4a9c4448bb61",
    "dist/commonjs/glob.js":
      "4d3e7409894bf7ea62c26a6503c8e3276215687d582eeae2ae052ddcca25317e",
    "dist/commonjs/has-magic.js":
      "d795c663fbdc40e41275b3d4745d73eb5fe8745eb841a740f1329a3d86db1c95",
    "dist/commonjs/ignore.js":
      "4b6bb754221c3ee351730ff87eb6544ed52aa5b268e5632f9b30b51556bcf512",
    "dist/commonjs/pattern.js":
      "1608dc63d9a395dfce8ec61e4fb73f459ff213b624c5323e4bfbc8b6e2778c38",
    "dist/commonjs/processor.js":
      "6ed7bff55123d39c38a33dd4d910c09349410aad4a9789e07e631f511bf51d03",
    "dist/commonjs/walker.js":
      "01c5ee096dbe9aa7266f6bf859ebabc233dde2160322cee321eed734958e5b6e",
    "dist/esm/index.js":
      "c1c6edeb1f365b61dba99c88592aba8bf36fde8bc6d9f7c515e78086d87e2380",
    "dist/esm/glob.js":
      "0c860d405b7856a292888cda14ba024319ab983cbf861574237ca0cfb1b66e06",
    "dist/esm/has-magic.js":
      "63e4c0b96c89e30b6dcee52579f9024bccbd9a98caaa012a6d5e408c3729e7bd",
    "dist/esm/ignore.js":
      "77c93689ac2fe357cfab6c7a5745512da49d09fec39c0028978e4ca73db93f79",
    "dist/esm/pattern.js":
      "25151d7323d21e3df22036ef104d814fc03a30614b0f602fc3fa8647820c9325",
    "dist/esm/processor.js":
      "2e48ffab67ede96c9ec710775171e66a77277adff4fe2803b8f9c17cd0d92d33",
    "dist/esm/walker.js":
      "20446f7048e8234e1fc1ac2c754ebd41217168d7b3a1bebf4d8d00f773aa4cbf",
    "dist/commonjs/package.json":
      "8005a3491db7d92f36ac66369861589f9c47123d3a7c71e643fc2c06168cd45a",
    "dist/esm/package.json":
      "3ca9d4afd21425087cf31893b8f9f63c81b0b8408db5e343ca76e5f8aa26ab9a",
  },
  "glob@7.2.3": {
    "package.json":
      "b00b6d35eda6d4aa6893baf19e53b7d005019ed840e4fa116c926a532ec577cf",
    "glob.js":
      "b8f35657ca927593d0f9e1aae3a8cfe9c33c697bf3c5733c2f6727f25ae25be1",
    "sync.js":
      "0f61227f4b55297f1ad16798c53e6a6dd55d633856f153133716413b7c5f61ad",
    "common.js":
      "b867e089ab5d4ab19a83e5b34da3dd7f4018fdf255fcacc681aab87d41dc77e8",
  },
  "deepmerge@2.2.1": {
    "package.json":
      "db1a2767e638e6461dd154da0aa04ea47c66305c597da4a11a46975bdc889cc5",
    "dist/cjs.js":
      "64c0872ac5c682f9e789026026128c0bf611bb66dbb45c1cfd36bde6a39f306e",
    "dist/es.js":
      "26f39d74daec089bcb7e7ddd947c55307d87e0a9415046275dead3099605f527",
    "dist/umd.js":
      "2f403d46484553737d75e5538d3b29e9d149c77306eafac13881be74629a28d8",
  },
  "deepmerge@4.3.1": {
    "package.json":
      "f56978e7a6da1a3c6edee41abb54f98584a2fa2680458c48db820ae772fef0c9",
    "dist/cjs.js":
      "f30c7f31ea7f1f2d13662769030826bf3bffc9116c403ee5ef3d2f9226b37bc2",
    "dist/umd.js":
      "de176ab8fdc9931ae78bd47f68879f975cefd35716991aa73a4b0f63c5782c32",
  },
};
const known = {
  "https://github.com/advisories/GHSA-g3hv-75wg-m249": [
    "minimatch",
    "moderate",
    "CVE-2026-118764",
  ],
  "https://github.com/advisories/GHSA-gcqx-w48m-w2h4": [
    "deepmerge",
    "low",
    "CVE-2026-93753",
  ],
};
const reviewGuidance =
  "Ask a Miru maintainer to review tmp/security-audit/ using patches/README.md; do not refresh hashes just to silence this failure.";

/**
 * Verify reviewed runtime bytes and unsuppressed audit findings.
 * Returns the affected package-version count; throws on unreviewed or inconsistent input.
 */
export function verifyAudit(report, installed) {
  assert.ok(
    report &&
      !report.error &&
      report.advisories &&
      !Array.isArray(report.advisories),
    "invalid audit report"
  );
  assert.deepEqual(report.muted, [], "muted advisories are forbidden");
  assert.ok(
    Array.isArray(installed) && installed.length > 0,
    "missing installed dependencies"
  );
  const counts = { info: 0, low: 0, moderate: 0, high: 0, critical: 0 };
  const verified = new Set();
  for (const pkg of installed) {
    if (!["minimatch", "deepmerge", "glob", "@isaacs/nonrecursive-glob-match"].includes(pkg.name)) continue;
    const id = `${pkg.name}@${pkg.version}`;
    assert.ok(proofs[id], `unreviewed installed version: ${id}`);
    for (const [file, expected] of Object.entries(proofs[id])) {
      const hash = createHash("sha256")
        .update(readFileSync(resolve(pkg.path, file)))
        .digest("hex");
      assert.equal(
        hash,
        expected,
        `unverified installed file: ${pkg.path}/${file}`
      );
    }
    verified.add(id);
  }
  assert.ok(verified.size > 0, "no protected dependency was verified");
  if (verified.has("minimatch@11.0.10")) {
    assert.ok(verified.has("@isaacs/nonrecursive-glob-match@1.1.0"), "missing minimatch runtime helper");
  }
  const checked = new Set();
  for (const advisory of Object.values(report.advisories)) {
    assert.deepEqual(
      [advisory.module_name, advisory.severity, ...advisory.cves],
      known[advisory.url],
      `unreviewed advisory: ${advisory.url}`
    );
    assert.ok(
      Array.isArray(advisory.findings) && advisory.findings.length > 0,
      "missing findings"
    );
    for (const finding of advisory.findings) {
      const id = `${advisory.module_name}@${finding.version}`;
      assert.ok(
        proofs[id] && !id.startsWith("minimatch@11.") && !id.startsWith("@isaacs/nonrecursive-glob-match@"),
        `unreviewed advisory version: ${id}`
      );
      assert.ok(verified.has(id), `no installed copy for ${id}`);
      counts[advisory.severity]++;
      checked.add(id);
    }
  }
  assert.deepEqual(
    report.metadata?.vulnerabilities,
    counts,
    "inconsistent vulnerability totals"
  );
  return checked.size;
}

if (
  process.argv[1] &&
  resolve(process.argv[1]) === fileURLToPath(import.meta.url)
) {
  mkdirSync("tmp/security-audit", { recursive: true });
  let failed = false;
  for (const [name, dir] of [
    ["web", "."],
    ["docs", "docs"],
    ["mobile", "apps/mobile"],
  ]) {
    const reportPath = `tmp/security-audit/${name}.json`;
    let retained = false;
    try {
      rmSync(reportPath, { force: true });
      const result = spawnSync("pnpm", ["--dir", dir, "audit", "--json"], {
        encoding: "utf8",
        maxBuffer: 10 * 1024 * 1024,
      });
      if (result.stdout?.trim()) {
        writeFileSync(reportPath, result.stdout);
        retained = true;
      }
      assert.ok(
        [0, 1].includes(result.status) && !result.error,
        `audit command failed: ${result.stderr ?? ""} ${
          result.error?.message ?? ""
        }`
      );
      const packages = spawnSync(
        "npm",
        [
          "query",
          '[name="minimatch"], [name="deepmerge"], [name="glob"], [name="@isaacs/nonrecursive-glob-match"]',
          "--prefix",
          dir,
        ],
        { encoding: "utf8", maxBuffer: 10 * 1024 * 1024 }
      );
      assert.equal(
        packages.status,
        0,
        `installed dependency query failed: ${packages.stderr ?? ""} ${
          packages.error?.message ?? ""
        }`
      );
      const report = JSON.parse(result.stdout);
      const count = verifyAudit(report, JSON.parse(packages.stdout));
      assert.equal(
        result.status,
        Object.keys(report.advisories).length ? 1 : 0,
        "unexpected audit exit status"
      );
      console.log(
        `${name}: ${count} upstream findings verified against reviewed installed code; raw report retained`
      );
    } catch (error) {
      failed = true;
      console.error(
        `${name}: ${error.message}\n` +
          (retained
            ? `Raw audit report: ${reportPath} (workspace: ${dir}).\n`
            : `No audit report was emitted (workspace: ${dir}).\n`) +
          (error.message.startsWith("unreviewed installed version:")
            ? `Run pnpm install --frozen-lockfile --ignore-scripts in ${dir}, then rerun the checks in docs/ai/dependency-security.md.\n` +
              "If this persists after a fresh frozen install, the lockfile resolves an unreviewed version; maintainer review is required.\n"
            : "") +
          reviewGuidance
      );
    }
  }
  process.exitCode = failed ? 1 : 0;
}
