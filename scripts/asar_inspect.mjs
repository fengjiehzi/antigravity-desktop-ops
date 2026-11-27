#!/usr/bin/env node
// Inspect an Electron ASAR archive with Node stdlib only.
//
// Usage:
//   node asar_inspect.mjs <file.asar> --list [regex]
//   node asar_inspect.mjs <file.asar> --extract /dist/main.js [--out out.js]
//   node asar_inspect.mjs <file.asar> --verify
//
// --verify reports integrity mismatches. Note: third-party repackers often
// rewrite files without updating integrity; mismatches alone do NOT prove
// corruption when the app still starts.

import fs from 'node:fs';
import crypto from 'node:crypto';

const args = process.argv.slice(2);
const file = args[0];
const mode = args[1];
if (!file || !['--list', '--extract', '--verify'].includes(mode)) {
  console.error('Usage: node asar_inspect.mjs <file.asar> --list [regex] | --extract <path> [--out f] | --verify');
  process.exit(2);
}

function parseAsar(path) {
  const buf = fs.readFileSync(path);
  if (buf.length < 16 || buf.readUInt32LE(0) !== 4) throw new Error('not an ASAR archive');
  const headerSize = buf.readUInt32LE(4);
  const jsonLen = buf.readUInt32LE(12);
  const header = JSON.parse(buf.toString('utf8', 16, 16 + jsonLen));
  return { buf, header, dataStart: 8 + headerSize };
}

function walk(node, prefix, cb) {
  for (const [name, value] of Object.entries(node.files || {})) {
    const p = `${prefix}/${name}`;
    if (value.files) walk(value, p, cb);
    else cb(p, value);
  }
}

function bytesOf(archive, entry) {
  const from = archive.dataStart + Number(entry.offset);
  return archive.buf.subarray(from, from + Number(entry.size));
}

const archive = parseAsar(file);
const entries = [];
walk(archive.header, '', (p, e) => entries.push({ path: p, entry: e }));

if (mode === '--list') {
  const re = args[2] ? new RegExp(args[2], 'i') : null;
  const shown = entries.filter(x => !re || re.test(x.path));
  for (const x of shown) console.log(`${x.path} | ${x.entry.size ?? ''}${x.entry.unpacked ? ' | unpacked' : ''}`);
  console.error(`total=${entries.length} shown=${shown.length}`);
} else if (mode === '--extract') {
  const target = args[2];
  const found = entries.find(x => x.path === target);
  if (!found) { console.error(`not found: ${target}`); process.exit(1); }
  if (found.entry.unpacked) { console.error('entry is unpacked; read it from app.asar.unpacked instead'); process.exit(1); }
  const outIdx = args.indexOf('--out');
  const data = bytesOf(archive, found.entry);
  if (outIdx > -1 && args[outIdx + 1]) fs.writeFileSync(args[outIdx + 1], data);
  else process.stdout.write(data);
} else if (mode === '--verify') {
  let checked = 0, mismatch = 0;
  const samples = [];
  for (const x of entries) {
    const ig = x.entry.integrity;
    if (!ig || !ig.hash || x.entry.unpacked) continue;
    const data = bytesOf(archive, x.entry);
    const sha = crypto.createHash('sha256').update(data).digest('hex');
    checked++;
    if (sha !== ig.hash) {
      mismatch++;
      if (samples.length < 8) samples.push(x.path);
    }
  }
  console.log(JSON.stringify({
    file,
    bytes: archive.buf.length,
    dataStart: archive.dataStart,
    totalEntries: entries.length,
    integrityChecked: checked,
    mismatches: mismatch,
    samples,
    note: 'mismatches may be intentional after third-party repacking; correlate with app startup'
  }, null, 2));
}
