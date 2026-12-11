import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";

import {
  PRE_PUSH_SHIM,
  ensureCustomHooksPathPrePush,
  installGitHooks,
} from "./install_git_hooks.mjs";

function git(args, cwd) {
  return execFileSync("git", args, { cwd, encoding: "utf8" }).trim();
}

test("skips hook installation in production", () => {
  let called = false;
  const result = installGitHooks({
    env: { NODE_ENV: "production" },
    runLefthook: () => {
      called = true;
    },
  });

  assert.equal(called, false);
  assert.deepEqual(result, { action: "skipped", reason: "production" });
});

test("installs executable pre-push shim in linked worktree with core.hooksPath=.husky and preserves existing hooks", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "miru-hooks-test-"));
  const originDir = path.join(root, "origin.git");
  const mainRepo = path.join(root, "main");
  const linkedWorktree = path.join(root, "linked");

  try {
    git(["init", "--bare", originDir], root);
    git(["init", "-b", "develop", mainRepo], root);
    git(["config", "user.name", "Test User"], mainRepo);
    git(["config", "user.email", "test@example.com"], mainRepo);
    git(["remote", "add", "origin", originDir], mainRepo);

    fs.mkdirSync(path.join(mainRepo, ".husky"), { recursive: true });
    fs.writeFileSync(
      path.join(mainRepo, ".husky", "pre-commit"),
      "#!/bin/sh\necho custom-pre-commit\n",
      { mode: 0o755 }
    );
    fs.writeFileSync(path.join(mainRepo, "README.md"), "hello\n");
    git(["add", "README.md"], mainRepo);
    git(["commit", "-m", "chore: initial"], mainRepo);
    git(["push", "-u", "origin", "develop"], mainRepo);

    git(["worktree", "add", "-b", "feat/worktree-test", linkedWorktree, "develop"], mainRepo);
    git(["config", "core.hooksPath", ".husky"], linkedWorktree);

    fs.mkdirSync(path.join(linkedWorktree, ".husky"), { recursive: true });
    const existingPreCommit = path.join(linkedWorktree, ".husky", "pre-commit");
    fs.writeFileSync(existingPreCommit, "#!/bin/sh\necho keep-me\n", {
      mode: 0o755,
    });

    const first = installGitHooks({
      cwd: linkedWorktree,
      env: { NODE_ENV: "development" },
      runLefthook: () => {},
    });

    const prePushPath = path.join(linkedWorktree, ".husky", "pre-push");
    assert.equal(first.action, "installed");
    assert.equal(fs.realpathSync(first.path), fs.realpathSync(prePushPath));
    assert.equal(fs.readFileSync(prePushPath, "utf8"), PRE_PUSH_SHIM);
    assert.equal((fs.statSync(prePushPath).mode & 0o111) !== 0, true);
    assert.equal(
      fs.readFileSync(existingPreCommit, "utf8"),
      "#!/bin/sh\necho keep-me\n"
    );
    assert.equal(git(["config", "--get", "core.hooksPath"], linkedWorktree), ".husky");

    // Verify stdin ref/SHA payload and args reach lefthook run pre-push and failure rejects push
    const fakeBin = path.join(root, "fake-lefthook");
    const captureFile = path.join(root, "captured-stdin.txt");
    fs.writeFileSync(
      fakeBin,
      `#!/bin/sh
cat > "${captureFile}"
printf '%s\\n' "$*" > "${captureFile}.args"
exit 1
`,
      { mode: 0o755 }
    );

    const headSha = git(["rev-parse", "HEAD"], linkedWorktree);
    const stdinPayload = `refs/heads/feat/worktree-test ${headSha} refs/heads/feat/worktree-test 0000000000000000000000000000000000000000\n`;
    const runResult = spawnSync(prePushPath, ["origin", originDir], {
      cwd: linkedWorktree,
      env: { ...process.env, LEFTHOOK_BIN: fakeBin },
      input: stdinPayload,
      encoding: "utf8",
    });

    assert.equal(runResult.status, 1);
    assert.equal(fs.readFileSync(captureFile, "utf8"), stdinPayload);
    assert.equal(
      fs.readFileSync(`${captureFile}.args`, "utf8").trim(),
      `run pre-push origin ${originDir}`
    );

    // Preserve already-installed custom pre-push hook without overwriting
    fs.writeFileSync(prePushPath, "#!/bin/sh\necho custom-pre-push\n", {
      mode: 0o755,
    });
    const second = ensureCustomHooksPathPrePush({ cwd: linkedWorktree });
    assert.equal(second.action, "preserved");
    assert.equal(
      fs.readFileSync(prePushPath, "utf8"),
      "#!/bin/sh\necho custom-pre-push\n"
    );
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
