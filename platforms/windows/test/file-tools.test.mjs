import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { createFileTools } from '../file-tools.mjs';

test('workspace tools write/read Chinese text and reject escape, streams, private paths, and large files', async () => {
  const temporary = await fs.mkdtemp(path.join(os.tmpdir(), 'pocketai-file-tools-'));
  const workspace = path.join(temporary, 'workspace');
  try {
    const tools = await createFileTools(workspace);
    await tools.execute('write_file', { path: 'notes/你好.txt', content: '本地 Agent，离线可用。' });
    assert.equal((await tools.execute('read_file', { path: 'notes/你好.txt' })).content, '本地 Agent，离线可用。');
    assert.equal((await tools.execute('list_files', {})).entries[0].name, 'notes');
    for (const candidate of ['../outside.txt', '.env', '.ssh/id_rsa', 'secret.p12', 'file.txt:hidden', 'NUL', 'trailing.']) {
      await assert.rejects(() => tools.execute('write_file', { path: candidate, content: 'denied' }));
    }
    await fs.writeFile(path.join(workspace, 'large.txt'), Buffer.alloc(65537, 65));
    await assert.rejects(() => tools.execute('read_file', { path: 'large.txt' }));
    await fs.writeFile(path.join(workspace, 'binary.txt'), Buffer.from([0, 1, 2]));
    await assert.rejects(() => tools.execute('read_file', { path: 'binary.txt' }));
    assert.equal(await fs.stat(path.join(temporary, 'outside.txt')).then(() => true, () => false), false);
  } finally { await fs.rm(temporary, { recursive: true, force: true }); }
});

test('junctions cannot expose another directory', async () => {
  const temporary = await fs.mkdtemp(path.join(os.tmpdir(), 'pocketai-junction-'));
  try {
    const workspace = path.join(temporary, 'workspace');
    const outside = path.join(temporary, 'outside');
    await fs.mkdir(outside); await fs.writeFile(path.join(outside, 'secret.txt'), 'outside');
    const tools = await createFileTools(workspace);
    await fs.symlink(outside, path.join(workspace, 'link'), process.platform === 'win32' ? 'junction' : 'dir');
    await assert.rejects(() => tools.execute('read_file', { path: 'link/secret.txt' }));
    await assert.rejects(() => tools.execute('write_file', { path: 'link/overwritten.txt', content: 'denied' }));
  } finally { await fs.rm(temporary, { recursive: true, force: true }); }
});
