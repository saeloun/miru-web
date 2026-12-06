import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { verifyAudit } from "./dependency_audit.mjs";

const installed = JSON.parse(
  execFileSync(
    "npm",
    [
      "query",
      '[name="minimatch"], [name="deepmerge"], [name="glob"], [name="@isaacs/nonrecursive-glob-match"]',
      "--prefix",
      "docs",
    ],
    { encoding: "utf8" }
  )
);
for (const dir of [".", "apps/mobile"])
  installed.push(
    ...JSON.parse(
      execFileSync("npm", ["query", '[name="glob"]', "--prefix", dir], {
        encoding: "utf8",
      })
    )
  );
const advisory = {
  module_name: "deepmerge",
  severity: "low",
  cves: ["CVE-2026-93753"],
  url: "https://github.com/advisories/GHSA-gcqx-w48m-w2h4",
  findings: [{ version: "4.3.1", paths: [] }],
};
const report = () => ({
  advisories: { 1: structuredClone(advisory) },
  muted: [],
  metadata: {
    vulnerabilities: { info: 0, low: 1, moderate: 0, high: 0, critical: 0 },
  },
});

test("recognizes only exact installed remediation without hiding the advisory", () => {
  const raw = report();
  assert.equal(verifyAudit(raw, installed), 1);
  assert.equal(Object.keys(raw.advisories).length, 1);
});
test("rejects new advisories, versions, severity changes and malformed reports", () => {
  const newFinding = report();
  newFinding.advisories[1].url =
    "https://github.com/advisories/GHSA-new-finding";
  assert.throws(
    () => verifyAudit(newFinding, installed),
    /unreviewed advisory:/
  );
  for (const change of [
    p => {
      p.advisories[1].url = "https://github.com/advisories/GHSA-new-finding";
    },
    p => {
      p.advisories[1].findings[0].version = "4.3.2";
    },
    p => {
      p.advisories[1].severity = "high";
    },
    p => {
      p.metadata.vulnerabilities.low = 0;
    },
    p => {
      p.muted = [{ id: 123 }];
    },
    p => {
      p.error = { code: "ECONNRESET" };
    },
    p => {
      delete p.advisories;
    },
  ]) {
    const raw = report();
    change(raw);
    assert.throws(() => verifyAudit(raw, installed));
  }
});
test("rejects an absent or incompletely installed dependency tree", () => {
  assert.throws(() => verifyAudit(report(), []));
  assert.throws(() =>
    verifyAudit(
      report(),
      installed.filter(p => p.name !== "deepmerge")
    )
  );
});
test("rejects extra stale versions even when absent from the lockfile report", () => {
  for (const [name, version] of [
    ["deepmerge", "4.3.0"],
    ["minimatch", "10.2.6"],
    ["minimatch", "11.0.3"],
    ["minimatch", "11.0.5"],
    ["minimatch", "11.0.8"],
  ]) {
    assert.throws(
      () =>
        verifyAudit(report(), [
          ...installed,
          {
            name,
            version,
            path: "/nonexistent/stale-copy",
          },
        ]),
      error => {
        assert.ok(error.message.includes(`${name}@${version}`));
        return true;
      }
    );
  }
});
test("accepts a complete clean report and rejects a malformed clean report", () => {
  const clean = report();
  clean.advisories = {};
  clean.metadata.vulnerabilities.low = 0;
  assert.equal(verifyAudit(clean, installed), 0);
  assert.throws(() =>
    verifyAudit(clean, [{ name: "unrelated", version: "1.0.0" }])
  );
  delete clean.metadata;
  assert.throws(() => verifyAudit(clean, installed));
});

test("rejects stale vulnerable minimatch 11 copies even on a clean report", () => {
  const clean = report();
  clean.advisories = {};
  clean.metadata.vulnerabilities.low = 0;
  for (const version of ["11.0.3", "11.0.5", "11.0.7"]) {
    assert.throws(
      () =>
        verifyAudit(clean, [
          ...installed,
          {
            name: "minimatch",
            version,
            path: "/nonexistent/stale-copy",
          },
        ]),
      /unreviewed installed version: minimatch@11/
    );
  }
});

test("rejects altered glob entry metadata and transitive helpers on a clean report", () => {
  const clean = report();
  clean.advisories = {};
  clean.metadata.vulnerabilities.low = 0;
  for (const [version, files] of [
    [
      "14.0.6",
      [
        "package.json",
        "dist/commonjs/walker.js",
        "dist/esm/processor.js",
        "dist/esm/package.json",
      ],
    ],
    ["7.2.3", ["common.js"]],
  ]) {
    const original = installed.find(
      p => p.name === "glob" && p.version === version
    );
    assert.ok(original, `glob ${version} must be installed`);
    for (const file of files) {
      const scratch = mkdtempSync(join(tmpdir(), "miru-glob-audit-"));
      try {
        cpSync(original.path, scratch, { recursive: true });
        writeFileSync(join(scratch, file), "synthetic altered runtime file");
        assert.throws(
          () =>
            verifyAudit(clean, [...installed, { ...original, path: scratch }]),
          /unverified installed file:/
        );
      } finally {
        rmSync(scratch, { recursive: true, force: true });
      }
    }
  }
});

test("does not allow the new high severity minimatch advisory", () => {
  const raw = report();
  raw.advisories[2] = {
    module_name: "minimatch",
    severity: "high",
    cves: ["CVE-2026-140008"],
    url: "https://github.com/advisories/GHSA-cf2h-pxjq-68xw",
    findings: [{ version: "11.0.5", paths: [] }],
  };
  raw.metadata.vulnerabilities.high = 1;
  assert.throws(() => verifyAudit(raw, installed), /unreviewed advisory:/);
});

test("rejects an altered copy even when another installed copy is patched", () => {
  const scratch = mkdtempSync(join(tmpdir(), "miru-dependency-audit-"));
  try {
    const original = installed.find(p => p.name === "deepmerge");
    cpSync(original.path, scratch, { recursive: true });
    writeFileSync(join(scratch, "dist/umd.js"), "module.exports = {};");
    assert.throws(() =>
      verifyAudit(report(), [...installed, { ...original, path: scratch }])
    );
    const clean = report();
    clean.advisories = {};
    clean.metadata.vulnerabilities.low = 0;
    assert.throws(() =>
      verifyAudit(clean, [...installed, { ...original, path: scratch }])
    );
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
});

test("rejects altered minimatch 11 runtime files even on a clean report", () => {
  const original = installed.find(
    p => p.name === "minimatch" && p.version === "11.0.10"
  );
  assert.ok(original, "docs must install the reviewed minimatch release");
  const clean = report();
  clean.advisories = {};
  clean.metadata.vulnerabilities.low = 0;
  for (const file of [
    "package.json",
    "dist/commonjs/index.js",
    "dist/commonjs/assert-valid-pattern.js",
    "dist/commonjs/escape.js",
    "dist/commonjs/unescape.js",
    "dist/esm/index.js",
    "dist/esm/assert-valid-pattern.js",
    "dist/esm/escape.js",
    "dist/esm/unescape.js",
  ]) {
    const scratch = mkdtempSync(join(tmpdir(), "miru-minimatch-audit-"));
    try {
      cpSync(original.path, scratch, { recursive: true });
      writeFileSync(join(scratch, file), "synthetic altered runtime file");
      assert.throws(
        () =>
          verifyAudit(clean, [...installed, { ...original, path: scratch }]),
        /unverified installed file:/
      );
    } finally {
      rmSync(scratch, { recursive: true, force: true });
    }
  }
});

test("requires the exact installed minimatch runtime helper", () => {
  const name = "@isaacs/nonrecursive-glob-match";
  const original = installed.find(pkg => pkg.name === name);
  assert.equal(original?.version, "1.1.0");
  assert.throws(
    () => verifyAudit(report(), installed.filter(pkg => pkg.name !== name)),
    /missing minimatch runtime helper/
  );
  const scratch = mkdtempSync(join(tmpdir(), "miru-glob-match-audit-"));
  try {
    cpSync(original.path, scratch, { recursive: true });
    writeFileSync(join(scratch, "dist/commonjs/parse-class.js"), "synthetic change");
    assert.throws(
      () => verifyAudit(report(), [...installed, { ...original, path: scratch }]),
      /unverified installed file:/
    );
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
});

test("does not excuse an advisory against upstream-fixed minimatch 11", () => {
  const raw = report();
  raw.advisories[2] = {
    module_name: "minimatch",
    severity: "moderate",
    cves: ["CVE-2026-118764"],
    url: "https://github.com/advisories/GHSA-g3hv-75wg-m249",
    findings: [{ version: "11.0.10", paths: [] }],
  };
  raw.metadata.vulnerabilities.moderate = 1;
  assert.throws(
    () => verifyAudit(raw, installed),
    /unreviewed advisory version: minimatch@11\.0\.10/
  );
});

test("CLI success and failures retain reports and explain safe recovery only when needed", () => {
  const scratch = mkdtempSync(join(tmpdir(), "miru-audit-cli-"));
  try {
    const bin = join(scratch, "bin");
    mkdirSync(bin);
    for (const [command, prefix] of [
      ["pnpm", "AUDIT"],
      ["npm", "QUERY"],
    ]) {
      const stub = join(bin, command);
      writeFileSync(
        stub,
        `#!/bin/sh
printf '%s' "$MIRU_TEST_${prefix}_OUTPUT"
printf '%s' "$MIRU_TEST_${prefix}_ERROR" >&2
exit "$MIRU_TEST_${prefix}_STATUS"
`
      );
      chmodSync(stub, 0o755);
    }
    const missingFindings = report();
    missingFindings.advisories[1].findings = [];
    const inconsistentTotals = report();
    inconsistentTotals.metadata.vulnerabilities.low = 0;
    const unknownAdvisory = report();
    unknownAdvisory.advisories[2] = {
      module_name: "synthetic",
      severity: "high",
      cves: ["CVE-SYNTHETIC"],
      url: "https://github.com/advisories/GHSA-synthetic-unreviewed",
      findings: [{ version: "1.0.0", paths: [] }],
    };
    for (const scenario of [
      { success: true },
      { auditStatus: "0", cause: "unexpected audit exit status" },
      { raw: "{", cause: "JSON" },
      { raw: "", cause: "JSON" },
      { raw: "{}", cause: "invalid audit report" },
      {
        raw: "",
        auditStatus: "2",
        auditError: "synthetic registry failure",
        cause: "synthetic registry failure",
      },
      {
        queryStatus: "2",
        queryError: "synthetic query failure",
        cause: "synthetic query failure",
      },
      { spawnErrorCommand: "pnpm", cause: "spawnSync pnpm EACCES" },
      { spawnErrorCommand: "npm", cause: "spawnSync npm EACCES" },
      { packages: "[]", cause: "missing installed dependencies" },
      {
        packages: JSON.stringify([
          ...installed,
          {
            name: "minimatch",
            version: "10.2.4",
            path: "/nonexistent/stale-copy",
          },
        ]),
        cause: "unreviewed installed version: minimatch@10.2.4",
        reinstall: true,
      },
      { raw: JSON.stringify(unknownAdvisory), cause: "unreviewed advisory:" },
      { raw: JSON.stringify(missingFindings), cause: "missing findings" },
      {
        raw: JSON.stringify(inconsistentTotals),
        cause: "inconsistent vulnerability totals",
      },
    ]) {
      const raw = scenario.raw ?? JSON.stringify(report());
      if (scenario.spawnErrorCommand)
        chmodSync(join(bin, scenario.spawnErrorCommand), 0o644);
      const result = spawnSync(
        process.execPath,
        [fileURLToPath(new URL("./dependency_audit.mjs", import.meta.url))],
        {
          cwd: scratch,
          encoding: "utf8",
          timeout: 10000,
          env: {
            ...process.env,
            PATH: bin,
            MIRU_TEST_AUDIT_OUTPUT: raw,
            MIRU_TEST_AUDIT_ERROR: scenario.auditError ?? "",
            MIRU_TEST_AUDIT_STATUS: scenario.auditStatus ?? "1",
            MIRU_TEST_QUERY_OUTPUT:
              scenario.packages ?? JSON.stringify(installed),
            MIRU_TEST_QUERY_ERROR: scenario.queryError ?? "",
            MIRU_TEST_QUERY_STATUS: scenario.queryStatus ?? "0",
          },
        }
      );
      if (scenario.spawnErrorCommand)
        chmodSync(join(bin, scenario.spawnErrorCommand), 0o755);
      assert.equal(result.error, undefined);
      assert.equal(result.status, scenario.success ? 0 : 1, scenario.cause);
      if (scenario.success) assert.equal(result.stderr, "");
      else {
        assert.equal(result.stdout, "");
        assert.ok(result.stderr.includes(scenario.cause), result.stderr);
      }
      for (const [name, dir] of [
        ["web", "."],
        ["docs", "docs"],
        ["mobile", "apps/mobile"],
      ]) {
        const reportPath = `tmp/security-audit/${name}.json`;
        const savedReport = join(scratch, reportPath);
        const retained = scenario.spawnErrorCommand !== "pnpm" && raw !== "";
        assert.equal(existsSync(savedReport), retained, reportPath);
        if (retained) assert.equal(readFileSync(savedReport, "utf8"), raw);
        if (scenario.success) {
          assert.ok(
            result.stdout.includes(`${name}: 1 upstream findings verified`),
            result.stdout
          );
        }
        assert.equal(
          result.stderr.includes(
            retained
              ? `Raw audit report: ${reportPath} (workspace: ${dir}).`
              : `No audit report was emitted (workspace: ${dir}).`
          ),
          !scenario.success,
          result.stderr
        );
        const installHint = `Run pnpm install --frozen-lockfile --ignore-scripts in ${dir}, then rerun the checks in docs/ai/dependency-security.md.`;
        assert.equal(
          result.stderr.includes(installHint),
          !!scenario.reinstall,
          result.stderr
        );
        assert.equal(
          result.stderr.includes(
            "If this persists after a fresh frozen install, the lockfile resolves an unreviewed version; maintainer review is required."
          ),
          !!scenario.reinstall,
          result.stderr
        );
      }
      assert.equal(
        result.stderr.split("Ask a Miru maintainer").length - 1,
        scenario.success ? 0 : 3,
        result.stderr
      );
      assert.equal(
        result.stderr.split("pnpm install --frozen-lockfile").length - 1,
        scenario.reinstall ? 3 : 0,
        result.stderr
      );
      assert.equal(
        result.stderr.includes("do not refresh hashes"),
        !scenario.success
      );
    }
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
});
