// TODO: remove this file and the NODE_OPTIONS/preStart wiring in default.nix
// once https://github.com/Dokploy/dokploy/pull/6033 is released. Dokploy gives
// every Railpack build a random buildx builder and removes it afterwards,
// discarding the builder state and with it the layer and cache-mount cache.
// This keeps one builder per project, so all apps in a project share the cache;
// upstream keeps one per app.
const { readFileSync, writeFileSync } = require("node:fs");

const target =
  "/app/node_modules/.pnpm/@dokploy+server@file+packages+server_476df869b6877ab75db7df702a754b0b/node_modules/@dokploy/server/dist/utils/builders/railpack.js";

try {
  let source = readFileSync(target, "utf8");

  if (!source.includes("--max-used-space")) {
    source = source
      .replace(
        "const builderName = `railpack-${appName}-${nanoid(6)}`;",
        "const builderName = `railpack-project-${application.environment.project.projectId}`;",
      )
      .replace(/\n\tdocker buildx rm \$\{builderName\} \|\| true/g, "")
      .replace(
        'echo "✅ Railpack build completed." ;\ndocker buildx rm ${builderName} || true',
        'echo "✅ Railpack build completed." ;\ndocker buildx prune --builder ${builderName} --max-used-space 10gb -f >/dev/null 2>&1 || true',
      );

    if (
      !source.includes("--max-used-space") ||
      !source.includes("railpack-project-") ||
      source.includes("docker buildx rm ${builderName}")
    ) {
      throw new Error("railpack.js did not match the expected v0.31.4 source");
    }

    writeFileSync(target, source);
  }
} catch (error) {
  console.error("dokploy railpack patch failed:", error);
}
