import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { mkdtemp, rm, stat, access } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { snapshot } from './backup-sqlite.mjs';

test('online backup includes committed WAL data and leaves source usable', async () => {
  const root = await mkdtemp(fileURLToPath(new URL('../.synthetic-backup-', import.meta.url)));
  const source = join(root, 'source.sqlite');
  const db = new DatabaseSync(source);
  try {
    db.exec('PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE sample(id INTEGER PRIMARY KEY,value TEXT); INSERT INTO sample VALUES(1,\'synthetic\')');
    const target = await snapshot(source, join(root, 'private'));
    const copy = new DatabaseSync(target, { readOnly: true });
    assert.equal(copy.prepare('SELECT value FROM sample WHERE id=1').get().value, 'synthetic');
    copy.close();
    db.exec("INSERT INTO sample VALUES(2,'after-backup')");
    assert.equal(db.prepare('SELECT count(*) AS n FROM sample').get().n, 2);
    assert.equal((await stat(target)).mode & 0o777, 0o600);
    const second = await snapshot(source, join(root, 'private'));
    assert.notEqual(second, target);
    await access(target);
  } finally { db.close(); await rm(root, { recursive: true, force: true }); }
});

test('missing source is rejected without creating an empty database', async () => {
  const root = await mkdtemp(fileURLToPath(new URL('../.synthetic-backup-', import.meta.url)));
  try {
    const missing = join(root, 'missing.sqlite');
    await assert.rejects(snapshot(missing, join(root, 'private')));
    await assert.rejects(access(missing));
  } finally { await rm(root, { recursive: true, force: true }); }
});
