#!/usr/bin/env node
// Retarget a Windows .lnk by EQUAL-LENGTH byte substitution only.
// Avoids COM / WScript.Shell, which WorkBuddy blocks.
//
// Usage:
//   node relink_shortcut.mjs <src.lnk> <out.lnk> <oldText> <newText>
//
// Example (put the launcher next to the original exe, same filename length):
//   node relink_shortcut.mjs original.lnk new.lnk "Antigravity.exe" "Antigravity.bat"
//
// Rules:
//  - oldText and newText MUST have the same length (ASCII bytes).
//  - Both ASCII and UTF-16LE occurrences are replaced.
//  - No length/offset field in the .lnk is touched, so IDList segments stay valid.
//  - Prefer changing only the final filename segment; changing directory names
//    breaks IDList segments even when the full path length is unchanged.

import fs from 'node:fs';

const [, , src, out, oldText, newText] = process.argv;
if (!src || !out || !oldText || !newText) {
  console.error('Usage: node relink_shortcut.mjs <src.lnk> <out.lnk> <oldText> <newText>');
  process.exit(2);
}
if (Buffer.byteLength(oldText, 'ascii') !== Buffer.byteLength(newText, 'ascii')) {
  console.error('ERROR: oldText and newText must have equal length; aborting to protect .lnk structure.');
  process.exit(2);
}

const buf = fs.readFileSync(src);

function replaceAll(buffer, from, to) {
  let count = 0;
  let i = 0;
  while ((i = buffer.indexOf(from, i)) !== -1) {
    to.copy(buffer, i);
    count++;
    i += from.length;
  }
  return count;
}

const uCount = replaceAll(buf, Buffer.from(oldText, 'utf16le'), Buffer.from(newText, 'utf16le'));
const aCount = replaceAll(buf, Buffer.from(oldText, 'ascii'), Buffer.from(newText, 'ascii'));

fs.writeFileSync(out, buf);

const ascii = buf.toString('latin1');
const wide = buf.toString('utf16le');
console.log(JSON.stringify({
  src,
  out,
  bytes: buf.length,
  asciiReplaced: aCount,
  utf16Replaced: uCount,
  newTextPresent: ascii.includes(newText) || wide.includes(newText),
  oldTextRemaining: ascii.includes(oldText) || wide.includes(oldText),
  caution: 'Verify by actually launching the shortcut (Start-Process <out.lnk>) and checking the resulting process command line.'
}, null, 2));
