import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

export const PRE_PUSH_SHIM = `#!/bin/sh
# Installed by scripts/install_git_hooks.mjs for custom core.hooksPath
if [ "$LEFTHOOK_VERBOSE" = "1" ] || [ "$LEFTHOOK_VERBOSE" = "true" ]; then
  set -x
fi

if [ "$LEFTHOOK" = "0" ]; then
  exit 0
fi

dir="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

if [ -n "$LEFTHOOK_BIN" ] && [ -x "$LEFTHOOK_BIN" ]; then
  exec "$LEFTHOOK_BIN" run pre-push "$@"
elif command -v lefthook >/dev/null 2>&1; then
  exec lefthook run pre-push "$@"
elif [ -x "$dir/node_modules/.bin/lefthook" ]; then
  exec "$dir/node_modules/.bin/lefthook" run pre-push "$@"
elif command -v pnpm >/dev/null 2>&1; then
  exec pnpm exec lefthook run pre-push "$@"
fi

echo "ERROR: lefthook not found; cannot run pre-push checks." >&2
exit 1
`;

function gitOutput(args, cwd) {
  const result = spawnSync("git", args, {
    cwd,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "ignore"],
  });

  if (result.status !== 0) {
    return "";
  }

  return (result.stdout || "").trim();
}

export function ensureCustomHooksPathPrePush({ cwd = process.cwd() } = {}) {
  const repoRoot = gitOutput(["rev-parse", "--show-toplevel"], cwd);
  if (!repoRoot) {
    return { action: "skipped", reason: "not_a_git_repo" };
  }

  const hooksPath = gitOutput(["config", "--get", "core.hooksPath"], cwd);
  if (!hooksPath) {
    return { action: "skipped", reason: "default_hooks_path" };
  }

  const hooksDir = path.resolve(repoRoot, hooksPath);
  const prePushPath = path.join(hooksDir, "pre-push");

  if (fs.existsSync(prePushPath)) {
    return { action: "preserved", path: prePushPath };
  }

  fs.mkdirSync(hooksDir, { recursive: true });
  fs.writeFileSync(prePushPath, PRE_PUSH_SHIM, { mode: 0o755 });
  fs.chmodSync(prePushPath, 0o755);

  return { action: "installed", path: prePushPath };
}

export function installGitHooks({
  cwd = process.cwd(),
  env = process.env,
  runLefthook = () =>
    execFileSync("lefthook", ["install"], { cwd, env, stdio: "inherit" }),
} = {}) {
  if (env.NODE_ENV === "production") {
    return { action: "skipped", reason: "production" };
  }

  runLefthook();
  return ensureCustomHooksPathPrePush({ cwd });
}

if (
  process.argv[1] &&
  path.resolve(process.argv[1]) ===
    path.resolve(new URL(import.meta.url).pathname)
) {
  installGitHooks();
}
