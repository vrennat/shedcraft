import { build } from "esbuild";
import { Miniflare } from "miniflare";
import { readFileSync } from "node:fs";

const config = JSON.parse(readFileSync("wrangler.jsonc", "utf8"));

export async function start(token?: string, key?: string) {
  const { outputFiles } = await build({
    entryPoints: [config.main],
    bundle: true,
    format: "esm",
    write: false,
  });
  return new Miniflare({
    cf: false,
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
        env: {
          [config.d1_databases[0].binding]: { type: "d1", id: "test" },
          ...(key !== undefined ? { INSTALL_HMAC_KEY: { type: "text", value: key } } : {}),
          ...(token ? { SUMMARY_TOKEN: { type: "text", value: token } } : {}),
        },
      },
    }],
  });
}
