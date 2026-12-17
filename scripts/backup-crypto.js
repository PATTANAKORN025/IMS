#!/usr/bin/env node
'use strict';

/**
 * Encrypt/decrypt IMS backup dumps without putting the passphrase on the
 * command line. Output is OpenSSL-compatible "Salted__" AES-256-CBC with
 * PBKDF2-HMAC-SHA256 (200000 iterations), matching:
 *   openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000
 *
 * Usage:
 *   node scripts/backup-crypto.js encrypt <in> <out>
 *   node scripts/backup-crypto.js decrypt <in> <out>
 *   node scripts/backup-crypto.js sha256 <file>
 *
 * Key resolution:
 *   BACKUP_ENCRYPTION_KEY       passphrase in the process environment
 *   BACKUP_ENCRYPTION_KEY_FILE  path to a file containing the passphrase
 *   secrets/backup-encryption.key (default when neither is set)
 */

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const ITERATIONS = 200000;
const DIGEST = 'sha256';
const MAGIC = Buffer.from('Salted__', 'ascii');
const SALT_BYTES = 8;
const HEADER_BYTES = MAGIC.length + SALT_BYTES;

function usage(exitCode = 1) {
  const stream = exitCode === 0 ? process.stdout : process.stderr;
  stream.write('Usage: node scripts/backup-crypto.js <encrypt|decrypt|sha256> <input> [output]\n');
  process.exit(exitCode);
}

function keyFromSource() {
  const envKey = process.env.BACKUP_ENCRYPTION_KEY;
  if (envKey && envKey.trim()) return envKey.trim();

  const root = path.resolve(__dirname, '..');
  const keyFile = process.env.BACKUP_ENCRYPTION_KEY_FILE
    ? path.resolve(process.env.BACKUP_ENCRYPTION_KEY_FILE)
    : path.join(root, 'secrets', 'backup-encryption.key');

  if (!fs.existsSync(keyFile)) {
    throw new Error(`backup encryption key not configured (missing ${keyFile}); set BACKUP_ENCRYPTION_KEY or BACKUP_ENCRYPTION_KEY_FILE`);
  }
  const key = fs.readFileSync(keyFile, 'utf8').trim();
  if (!key) throw new Error(`backup encryption key file ${keyFile} is empty`);
  return key;
}

function deriveKeyIv(passphrase, salt) {
  const material = crypto.pbkdf2Sync(passphrase, salt, ITERATIONS, 48, DIGEST);
  return { key: material.subarray(0, 32), iv: material.subarray(32, 48) };
}

function encryptFile(inputPath, outputPath) {
  const passphrase = keyFromSource();
  const salt = crypto.randomBytes(SALT_BYTES);
  const { key, iv } = deriveKeyIv(passphrase, salt);
  const tmpPath = `${outputPath}.tmp-${process.pid}`;
  try {
    fs.writeFileSync(tmpPath, Buffer.concat([MAGIC, salt]), { mode: 0o600 });
    const out = fs.createWriteStream(tmpPath, { flags: 'a', mode: 0o600 });
    const cipher = crypto.createCipheriv('aes-256-cbc', key, iv);
    const input = fs.createReadStream(inputPath);
    input.on('error', (err) => out.destroy(err));
    cipher.on('error', (err) => out.destroy(err));
    out.on('error', (err) => { throw err; });
    out.on('finish', () => {
      fs.renameSync(tmpPath, outputPath);
      process.exit(0);
    });
    input.pipe(cipher).pipe(out);
  } catch (err) {
    try { fs.unlinkSync(tmpPath); } catch (_) {}
    throw err;
  }
}

function decryptFile(inputPath, outputPath) {
  const passphrase = keyFromSource();
  const tmpPath = `${outputPath}.tmp-${process.pid}`;
  try {
    const fd = fs.openSync(inputPath, 'r');
    const header = Buffer.alloc(HEADER_BYTES);
    let bytesRead;
    try {
      bytesRead = fs.readSync(fd, header, 0, HEADER_BYTES, 0);
    } finally {
      fs.closeSync(fd);
    }
    if (bytesRead !== HEADER_BYTES || !header.subarray(0, MAGIC.length).equals(MAGIC)) {
      throw new Error('not an encrypted backup (missing OpenSSL Salted__ header)');
    }
    const salt = header.subarray(MAGIC.length, HEADER_BYTES);
    const { key, iv } = deriveKeyIv(passphrase, salt);
    const out = fs.createWriteStream(tmpPath, { flags: 'w', mode: 0o600 });
    const decipher = crypto.createDecipheriv('aes-256-cbc', key, iv);
    const input = fs.createReadStream(inputPath, { start: HEADER_BYTES });
    input.on('error', (err) => out.destroy(err));
    decipher.on('error', (err) => out.destroy(err));
    out.on('error', (err) => { throw err; });
    out.on('finish', () => {
      fs.renameSync(tmpPath, outputPath);
      process.exit(0);
    });
    input.pipe(decipher).pipe(out);
  } catch (err) {
    try { fs.unlinkSync(tmpPath); } catch (_) {}
    throw err;
  }
}

function sha256File(inputPath) {
  const hash = crypto.createHash('sha256');
  const fd = fs.openSync(inputPath, 'r');
  try {
    const buf = Buffer.alloc(1024 * 1024);
    let n;
    while ((n = fs.readSync(fd, buf, 0, buf.length, null)) > 0) {
      hash.update(buf.subarray(0, n));
    }
  } finally {
    fs.closeSync(fd);
  }
  return hash.digest('hex');
}

function main() {
  const [command, inputPath, outputPath] = process.argv.slice(2);
  if (!command || !inputPath) usage();
  if (command === 'sha256') {
    process.stdout.write(`${sha256File(inputPath)}\n`);
    return;
  }
  if ((command !== 'encrypt' && command !== 'decrypt') || !outputPath) usage();
  if (!fs.existsSync(inputPath)) throw new Error(`input file not found: ${inputPath}`);
  if (command === 'encrypt') encryptFile(inputPath, outputPath);
  else decryptFile(inputPath, outputPath);
}

try {
  main();
} catch (err) {
  process.stderr.write(`backup-crypto: ${err.message}\n`);
  process.exit(1);
}
