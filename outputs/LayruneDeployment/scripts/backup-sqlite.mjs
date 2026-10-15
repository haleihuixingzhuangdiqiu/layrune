#!/usr/bin/env node
// Online consistent SQLite backup. No source mutation or row logging.
import { DatabaseSync, backup } from 'node:sqlite';
import { mkdir, lstat, chmod, rename, unlink } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';
import { pathToFileURL } from 'node:url';

export async function snapshot(sourcePath, destinationDirectory) {
  const source = resolve(sourcePath), destination = resolve(destinationDirectory);
  const info = await lstat(source);
  if (!info.isFile() || info.isSymbolicLink()) throw new Error('source_not_regular_file');
  await mkdir(destination, { recursive: true, mode: 0o700 });
  const dir = await lstat(destination);
  if (!dir.isDirectory() || dir.isSymbolicLink()) throw new Error('destination_not_directory');
  await chmod(destination, 0o700);
  const name = `layrune-${new Date().toISOString().replace(/[:.]/g, '-')}-${randomUUID()}.sqlite`;
  const partial = join(destination, `${name}.partial`), target = join(destination, name);
  const db = new DatabaseSync(source, { readOnly: true });
  const previousMask = process.umask(0o077);
  try {
    await backup(db, partial);
    await chmod(partial, 0o600);
    const check = new DatabaseSync(partial, { readOnly: true });
    try {
      const result = check.prepare('PRAGMA integrity_check').all();
      if (result.length !== 1 || Object.values(result[0])[0] !== 'ok') throw new Error('integrity_failed');
    } finally { check.close(); }
    await rename(partial, target);
    return target;
  } catch (error) {
    await unlink(partial).catch(() => {});
    throw error;
  } finally { db.close(); process.umask(previousMask); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const args = process.argv.slice(2);
  if (args.length !== 2) {
    console.error('Usage: node backup-sqlite.mjs SOURCE_DB PRIVATE_BACKUP_DIRECTORY');
    process.exitCode = 2;
  } else {
    snapshot(...args).then(() => console.log('SQLite backup completed; integrity verified.')).catch(() => {
      console.error('SQLite backup failed. Check source availability, private directory permissions and disk space.');
      process.exitCode = 1;
    });
  }
}
