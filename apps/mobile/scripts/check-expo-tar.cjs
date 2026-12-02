const assert = require("node:assert/strict");
const { createHash } = require("node:crypto");
const fs = require("node:fs/promises");
const { createRequire } = require("node:module");
const { tmpdir } = require("node:os");
const path = require("node:path");
const { test } = require("node:test");
const expoRequire = createRequire(require.resolve("expo/package.json"));
const cliPackage = expoRequire.resolve("@expo/cli/package.json");
const tar = createRequire(cliPackage)("tar");
const { extractLocalNpmTarballAsync } = require(path.join(
  path.dirname(cliPackage),
  "build/src/utils/npm.js"
));
test("Expo extracts selected template files and returns the archive checksum", async t => {
  const directory = await fs.mkdtemp(
    path.join(tmpdir(), "miru-expo-template-")
  );
  t.after(() => fs.rm(directory, { recursive: true, force: true }));
  const archive = path.join(directory, "fixture.tar");
  const output = path.join(directory, "out");
  await fs.mkdir(path.join(directory, "package"));
  await fs.writeFile(
    path.join(directory, "package/gitignore"),
    "node_modules\n"
  );
  await fs.writeFile(path.join(directory, "package/other.txt"), "excluded\n");
  await tar.create({ cwd: directory, file: archive }, [
    "package/gitignore",
    "package/other.txt",
  ]);
  await fs.appendFile(archive, Buffer.alloc(128 * 1024));
  const checksum = await extractLocalNpmTarballAsync(archive, {
    cwd: output,
    fileList: ["package/gitignore"],
    checksumAlgorithm: "sha256",
  });
  assert.equal(
    checksum,
    createHash("sha256")
      .update(await fs.readFile(archive))
      .digest("hex")
  );
  assert.deepEqual(await fs.readdir(output), [".gitignore"]);
  assert.equal(
    await fs.readFile(path.join(output, ".gitignore"), "utf8"),
    "node_modules\n"
  );
});
