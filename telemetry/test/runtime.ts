import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { readFileSync } from "node:fs";

const config = JSON.parse(readFileSync("wrangler.jsonc", "utf8"));

export async function start(token?: string, key?: string) {
  const quota = config.durable_objects.bindings[0];
  const { outputFiles } = await build({
    entryPoints: [config.main],
    bundle: true,
    external: ["cloudflare:workers"],
    format: "esm",
    write: false,
  });
  return new Miniflare({
    cf: false,
    unsafeInspectDurableObjects: true,
    logRequests: false,
    workers: [{
      config: {
        name: config.name,
        compatibilityDate: config.compatibility_date,
        manifest: {
          mainModule: "worker.mjs",
          modulesRoot: process.cwd(),
          modules: { "worker.mjs": { type: "esm", contents: outputFiles[0]!.text } },
        },
        exports: { [quota.class_name]: { type: "durable-object", storage: "sqlite" } },
        env: {
          [quota.name]: { type: "durable-object", worker: config.name, exportName: quota.class_name },
          [config.d1_databases[0].binding]: { type: "d1", id: "test" },
          [config.r2_buckets[0].binding]: { type: "r2", name: "test-screenshots" },
          ...(key !== undefined ? { INSTALL_HMAC_KEY: { type: "text", value: key } } : {}),
          ...(token ? { SUMMARY_TOKEN: { type: "text", value: token } } : {}),
        },
      },
    }],
  });
}
