import { build } from 'esbuild';
import { copyFile, mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const directory = dirname(fileURLToPath(import.meta.url));
const root = resolve(directory, '../..');
const output = resolve(directory, 'dist');
await mkdir(output, { recursive: true });
const result = await build({
  entryPoints: [resolve(directory, 'src/main.js')], outfile: resolve(output, 'pocketai.js'),
  bundle: true, platform: 'browser', format: 'iife', target: ['es2020'], minify: false,
  metafile: true, legalComments: 'eof', sourcemap: true,
  plugins: [{ name: 'local-inference-only', setup(builder) {
    builder.onResolve({ filter: /^@mariozechner\/pi-ai$/ }, () => ({
      path: resolve(root, 'packages/agent-core/src/browser-pi-ai.js'),
    }));
  } }],
});
for (const name of ['index.html', 'pocketai.css']) await copyFile(resolve(directory, 'src', name), resolve(output, name));
await writeFile(resolve(output, 'bundle-meta.json'), JSON.stringify(result.metafile, null, 2));
const notice = await readFile(resolve(directory, 'THIRD-PARTY-NOTICES.txt'), 'utf8');
await writeFile(resolve(output, 'THIRD-PARTY-NOTICES.txt'), notice);
const inputs = Object.keys(result.metafile.inputs);
if (!inputs.some((name) => name.includes('@mariozechner/pi-agent-core/dist/agent-loop.js'))) {
  throw new Error('The browser bundle does not contain the upstream Pi Agent loop');
}
if (inputs.some((name) => /(?:@aws-sdk|@anthropic-ai|node_modules\/openai|register-builtins\.js)/.test(name.replaceAll('\\', '/')))) {
  throw new Error('Unexpected cloud provider SDK in local-only browser bundle');
}
console.log(`Built offline UI with genuine Pi Agent 0.73.1: ${output}`);
