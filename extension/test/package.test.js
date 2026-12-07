const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');

const EXT_DIR = path.resolve(__dirname, '..');
const EXPECTED_ENTRIES = [
  'manifest.json',
  'background.js',
  'content.js',
  'popup.html',
  'popup.css',
  'popup.js',
  'icons/icon-16.png',
  'icons/icon-48.png',
  'icons/icon-128.png',
];

function readZipEntries(zipPath) {
  const buf = fs.readFileSync(zipPath);
  // Locate End of Central Directory (0x06054b50)
  let eocdOffset = -1;
  for (let i = buf.length - 22; i >= Math.max(0, buf.length - 65558); i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) {
      eocdOffset = i;
      break;
    }
  }
  assert.notEqual(eocdOffset, -1, `Valid ZIP EOCD not found in ${zipPath}`);

  const totalEntries = buf.readUInt16LE(eocdOffset + 10);
  let cdOffset = buf.readUInt32LE(eocdOffset + 16);
  const entries = new Map();

  for (let i = 0; i < totalEntries; i++) {
    assert.equal(buf.readUInt32LE(cdOffset), 0x02014b50, 'Central directory signature');
    const method = buf.readUInt16LE(cdOffset + 10);
    const compSize = buf.readUInt32LE(cdOffset + 20);
    const uncompSize = buf.readUInt32LE(cdOffset + 24);
    const nameLen = buf.readUInt16LE(cdOffset + 28);
    const extraLen = buf.readUInt16LE(cdOffset + 30);
    const commentLen = buf.readUInt16LE(cdOffset + 32);
    const localHeaderOffset = buf.readUInt32LE(cdOffset + 42);
    const name = buf.subarray(cdOffset + 46, cdOffset + 46 + nameLen).toString('utf8');

    assert.equal(buf.readUInt32LE(localHeaderOffset), 0x04034b50, 'Local file header signature');
    const lNameLen = buf.readUInt16LE(localHeaderOffset + 26);
    const lExtraLen = buf.readUInt16LE(localHeaderOffset + 28);
    const dataStart = localHeaderOffset + 30 + lNameLen + lExtraLen;
    const compData = buf.subarray(dataStart, dataStart + compSize);

    let data;
    if (method === 0) {
      data = compData;
    } else if (method === 8) {
      data = zlib.inflateRawSync(compData);
    } else {
      throw new Error(`Unsupported zip compression method ${method} for ${name}`);
    }
    assert.equal(data.length, uncompSize, `Size mismatch for ${name}`);
    entries.set(name, data);

    cdOffset += 46 + nameLen + extraLen + commentLen;
  }

  return entries;
}

test('manifest.json conforms to MV3 and Firefox Gecko contracts', () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(EXT_DIR, 'manifest.json'), 'utf8'));
  assert.equal(manifest.manifest_version, 3);
  assert.equal(manifest.browser_specific_settings.gecko.id, 'multipad@multipad.com');
  assert.ok(manifest.host_permissions.includes('http://127.0.0.1:48292/*'));
  assert.ok(manifest.permissions.includes('tabs'));

  for (const rel of Object.values(manifest.icons || {})) {
    assert.ok(fs.existsSync(path.join(EXT_DIR, rel)), `Missing icon: ${rel}`);
  }
});

for (const archiveName of ['multipad-firefox.xpi', 'multipad-extension.zip']) {
  test(`${archiveName} matches exact runtime allowlist, excludes test/, and matches disk bytes`, () => {
    const archivePath = path.join(EXT_DIR, archiveName);
    assert.ok(fs.existsSync(archivePath), `${archiveName} must exist`);

    const entries = readZipEntries(archivePath);
    const names = Array.from(entries.keys()).sort();

    assert.deepEqual(names, [...EXPECTED_ENTRIES].sort());
    assert.equal(
      names.some((n) => n.startsWith('test/') || n.includes('/test/') || n.endsWith('.DS_Store')),
      false,
      `${archiveName} must not contain test/ or .DS_Store files`
    );

    for (const rel of EXPECTED_ENTRIES) {
      const diskBytes = fs.readFileSync(path.join(EXT_DIR, rel));
      const zipBytes = entries.get(rel);
      assert.equal(
        Buffer.compare(zipBytes, diskBytes),
        0,
        `${archiveName}:${rel} must match disk source bytes (run tool/package_extension.py if stale)`
      );
    }
  });
}
