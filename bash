cat << 'EOF' > migrate-v1-to-v2.js
const fs = require('fs');
const path = require('path');

// Sesuaikan lokasi file backup v1 yang baru di-upload dan file target data v2
const INPUT_V1_FILE = '/root/backup-v1.json';
const OUTPUT_V2_FILE = path.join(__dirname, 'data', 'db-ip555-v2.json');

function isCompleteEntry(person) {
  if (!person || typeof person !== 'object') return false;
  const nama = String(person.nama || person.name || '').trim();
  const jabatan = String(person.jabatan || person.position || person.role || '').trim();
  // Tambahkan field wajib lain jika diperlukan (misal nik, noHp, foto)
  return Boolean(nama && jabatan);
}

function getMissingFields(person) {
  const missing = [];
  if (!String(person?.nama || person?.name || '').trim()) missing.push('nama');
  if (!String(person?.jabatan || person?.position || person?.role || '').trim()) missing.push('jabatan');
  return missing;
}

function migrate(raw) {
  const v2 = {
    version: 'v2',
    migratedAt: new Date().toISOString(),
    dpc: raw.dpc || null,
    dpsList: [],
    dpssList: [],
    calon: []
  };

  const splitMembers = (list, meta) => {
    if (!Array.isArray(list)) return [];
    const valid = [];
    for (const item of list) {
      if (isCompleteEntry(item)) {
        valid.push({ ...item, ...meta });
      } else {
        v2.calon.push({
          ...item,
          ...meta,
          statusCalon: 'belum_lengkap',
          missingFields: getMissingFields(item)
        });
      }
    }
    return valid;
  };

  for (const [key, val] of Object.entries(raw)) {
    if (key === 'dpc') continue;

    const dpsMatch = key.match(/^dps_(\d+)$/);
    const dpssMatch = key.match(/^(dps_\d+)_(dpss\d+)$/);

    if (dpsMatch) {
      const dpsNumber = Number(dpsMatch[1]);
      const obj = typeof val === 'object' && val !== null ? { ...val } : { data: val };
      if (Array.isArray(obj.members)) {
        obj.members = splitMembers(obj.members, { nodeId: key, level: 'dps', dpsNumber });
      }
      v2.dpsList.push({
        id: key,
        dpsNumber,
        level: 'dps',
        parentId: 'dpc',
        ...obj
      });
    } else if (dpssMatch) {
      const parentDpsId = dpssMatch[1];
      const obj = typeof val === 'object' && val !== null ? { ...val } : { data: val };
      if (Array.isArray(obj.members)) {
        obj.members = splitMembers(obj.members, { nodeId: key, level: 'dpss', parentId: parentDpsId });
      }
      v2.dpssList.push({
        id: key,
        parentDpsId,
        level: 'dpss',
        ...obj
      });
    }
  }

  v2.dpsList.sort((a, b) => a.dpsNumber - b.dpsNumber);
  return v2;
}

const rawData = JSON.parse(fs.readFileSync(INPUT_V1_FILE, 'utf8'));
const v2Data = migrate(rawData);

fs.mkdirSync(path.dirname(OUTPUT_V2_FILE), { recursive: true });
const tmpFile = `${OUTPUT_V2_FILE}.tmp`;
fs.writeFileSync(tmpFile, JSON.stringify(v2Data, null, 2));
fs.renameSync(tmpFile, OUTPUT_V2_FILE);

console.log('Sukses migrasi ke v2:', {
  dpsCount: v2Data.dpsList.length,
  dpssCount: v2Data.dpssList.length,
  calonCount: v2Data.calon.length,
  output: OUTPUT_V2_FILE
});
EOF

node migrate-v1-to-v2.js
