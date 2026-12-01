import fs from 'node:fs/promises';
import path from 'node:path';

const MAX_FILE_BYTES = 64 * 1024;
export const TOOL_SCHEMAS = [
  { type: 'function', function: { name: 'list_files', description: 'List files in the local workspace. Paths are relative to the workspace.', parameters: { type: 'object', properties: { path: { type: 'string' } }, additionalProperties: false } } },
  { type: 'function', function: { name: 'read_file', description: 'Read one UTF-8 text file in the local workspace.', parameters: { type: 'object', properties: { path: { type: 'string' } }, required: ['path'], additionalProperties: false } } },
  { type: 'function', function: { name: 'write_file', description: 'Create or replace one UTF-8 text file in the local workspace.', parameters: { type: 'object', properties: { path: { type: 'string' }, content: { type: 'string' } }, required: ['path', 'content'], additionalProperties: false } } }
];

function restrictedSegment(segment) {
  return /^\.(?:git|ssh|aws|azure|gnupg)$/i.test(segment) || /^\.env(?:\.|$)/i.test(segment) || /\.(?:pem|key|p12|pfx|dpapi|jks|keystore)$/i.test(segment);
}
function inside(candidate, root) {
  const relative = path.relative(root, candidate);
  return relative === '' || (!path.isAbsolute(relative) && relative !== '..' && !relative.startsWith(`..${path.sep}`));
}
export async function createFileTools(workspace) {
  await fs.mkdir(workspace, { recursive: true });
  const root = await fs.realpath(workspace);
  async function resolveSafe(input = '.') {
    if (typeof input !== 'string' || input.length > 1024 || /[\0:]/.test(input)) throw new Error('Use a relative workspace path without drive letters or streams.');
    const target = path.resolve(root, input);
    if (!inside(target, root)) throw new Error('Path is outside the workspace.');
    const relative = path.relative(root, target);
    const segments = relative ? relative.split(path.sep) : [];
    if (segments.some(s => restrictedSegment(s) || /[. ]$/.test(s) || /^(con|prn|aux|nul|com\d|lpt\d)(\.|$)/i.test(s))) throw new Error('This path is not available to the Agent.');
    let current = root;
    for (const segment of segments) {
      current = path.join(current, segment);
      try {
        const info = await fs.lstat(current);
        if (info.isSymbolicLink()) throw new Error('Symbolic links and junctions are not available to the Agent.');
        if (!inside(await fs.realpath(current), root)) throw new Error('Resolved path is outside the workspace.');
      } catch (error) { if (error.code !== 'ENOENT') throw error; }
    }
    return target;
  }
  async function execute(name, args) {
    if (!args || typeof args !== 'object' || Array.isArray(args)) throw new Error('Tool arguments must be a JSON object.');
    const accepted = name === 'write_file' ? ['path', 'content'] : ['path'];
    if (Object.keys(args).some(key => !accepted.includes(key))) throw new Error('Unknown tool argument.');
    if (name === 'list_files') {
      const target = await resolveSafe(args.path ?? '.');
      const entries = await fs.readdir(target, { withFileTypes: true });
      const filtered = entries.filter(entry => !restrictedSegment(entry.name));
      return { path: path.relative(root, target) || '.', entries: filtered.slice(0, 500).map(entry => ({ name: entry.name, type: entry.isSymbolicLink() ? 'link (unavailable)' : entry.isDirectory() ? 'directory' : 'file' })), truncated: filtered.length > 500 };
    }
    if (name !== 'read_file' && name !== 'write_file') throw new Error('Unknown tool.');
    if (typeof args.path !== 'string' || !args.path.trim()) throw new Error('A file path is required.');
    const target = await resolveSafe(args.path);
    if (target === root) throw new Error('A file path is required.');
    if (name === 'read_file') {
      const stat = await fs.stat(target);
      if (!stat.isFile() || stat.size > MAX_FILE_BYTES) throw new Error('Read requires a text file no larger than 64 KiB.');
      const bytes = await fs.readFile(target);
      if (bytes.includes(0)) throw new Error('Binary files cannot be read with this tool.');
      const content = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
      return { path: path.relative(root, target), content };
    }
    if (typeof args.content !== 'string' || Buffer.byteLength(args.content, 'utf8') > MAX_FILE_BYTES) throw new Error('Write requires UTF-8 text no larger than 64 KiB.');
    await fs.mkdir(path.dirname(target), { recursive: true });
    await resolveSafe(args.path);
    const temporary = `${target}.pocketai-${crypto.randomUUID()}.tmp`;
    try { await fs.writeFile(temporary, args.content, { encoding: 'utf8', flag: 'wx' }); await fs.rename(temporary, target); }
    finally { await fs.unlink(temporary).catch(() => {}); }
    return { path: path.relative(root, target), bytes: Buffer.byteLength(args.content, 'utf8'), written: true };
  }
  return { workspace: root, execute };
}
