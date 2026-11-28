cd /root/rekrutmen

cat << 'EOF' > migrate-v1-to-v2.js
const fs = require('fs');
const path = require('path');

const INPUT_V1_FILE = '/root/backup-v1.json';
const OUTPUT_V2_FILE = path.join(__dirname, 'data', 'db-ip555-v2.json');

function isCompleteEntry(person) {
  if (!person || typeof person !== 'object') return false;
  const nama = String(person.nama || person.name || person.nama_lengkap || '').trim();
  const jabatan = String(person.jabatan || person.position || person.role || '').trim();
  // Tambahkan syarat field wajib lain bila perlu (misalnya nik / foto / no_hp)
  return Boolean(nama && jabatan);
}

function getMissingFields(person) {
  const missing = [];
  if (!String(person?.nama || person?.name || person?.nama_lengkap || '').trim()) missing.push('nama');
  if (!String(person?.jabatan || person?.position || person?.role || '').trim()) missing.push('jabatan');
  return missing;
}

function splitMembersList(list, meta, calonTarget) {
  if (!Array.isArray(list)) return [];
  const valid = [];
  for (const item of list) {
    if (isCompleteEntry(item)) {
      valid.push({ ...item, ...meta });
    } else {
      calonTarget.push({
        ...(typeof item === 'object' && item !== null ? item : { rawValue: item }),
        ...meta,
        statusCalon: 'belum_lengkap',
        missingFields: getMissingFields(item)
      });
    }
  }
  return valid;
}

function processNodeObject(rawNode, meta, calonTarget) {
  if (Array.isArray(rawNode)) {
    return {
      members: splitMembersList(rawNode, meta, calonTarget)
    };
  }
  if (!rawNode || typeof rawNode !== 'object') {
    return { data: rawNode };
  }

  const copy = { ...rawNode };
  // Tangani array anggota/pengurus jika berada di properti umum
  for (const field of ['members', 'pengurus', 'anggota', 'struktur', 'items']) {
    if (Array.isArray(copy[field])) {
      copy[field] = splitMembersList(copy[field], meta, calonTarget);
    }
  }
  return copy;
}

function migrate(raw) {
  const calon = [];

  // 1. Proses DPC
  let dpcData = null;
  if (raw.dpc) {
    const processedDpc = processNodeObject(raw.dpc, { nodeId: 'dpc', level: 'dpc' }, calon);
    dpcData = {
      id: 'dpc',
      level: 'dpc',
      ...processedDpc
    };
  }

  // Jika ada data di top-level `dps` (objek tunggal/pengaturan dps), simpan juga bila ada
  let dpsRootData = null;
  if (raw.dps && typeof raw.dps === 'object') {
    const processedDpsRoot = processNodeObject(raw.dps, { nodeId: 'dps_root', level: 'dps' }, calon);
    dpsRootData = {
      level: 'dps_root',
      ...processedDpsRoot
    };
  }

  // 2. Proses dps_list (dps_1 .. dps_20, dsb.)
  const dpsList = [];
  const rawDpsList = raw.dps_list && typeof raw.dps_list === 'object' ? raw.dps_list : {};
  for (const [key, val] of Object.entries(rawDpsList)) {
    const normKey = String(key).toLowerCase().replace(/-/g, '_');
    const match = normKey.match(/^dps_(\d+)$/);
    const dpsNumber = match ? Number(match[1]) : null;
    const processed = processNodeObject(
      val,
      { nodeId: normKey, level: 'dps', dpsNumber },
      calon
    );
    dpsList.push({
      id: normKey,
      originalKey: key,
      dpsNumber,
      level: 'dps',
      parentId: 'dpc',
      ...processed
    });
  }
  dpsList.sort((a, b) => (a.dpsNumber ?? 9999) - (b.dpsNumber ?? 9999));

  // 3. Proses dpss_list (dps_1_dpss_01 .. dst.)
  const dpssList = [];
  const rawDpssList = raw.dpss_list && typeof raw.dpss_list === 'object' ? raw.dpss_list : {};
  for (const [key, val] of Object.entries(rawDpssList)) {
    const normKey = String(key).toLowerCase().replace(/-/g, '_');
    const match = normKey.match(/^(dps_\d+)_(dpss_?\d+)$/);
    const parentDpsId = match ? match[1] : null;
    const dpssCode = match ? match[2].replace(/^dpss_?/, 'dpss_') : normKey;
    const dpssNumberMatch = dpssCode.match(/(\d+)$/);
    const dpssNumber = dpssNumberMatch ? Number(dpssNumberMatch[1]) : null;

    const processed = processNodeObject(
      val,
      { nodeId: normKey, level: 'dpss', parentId: parentDpsId, parentDpsId },
      calon
    );
    dpssList.push({
      id: normKey,
      originalKey: key,
      parentDpsId,
      parentId: parentDpsId,
      dpssCode,
      dpssNumber,
      level: 'dpss',
      ...processed
    });
  }

  // 4. Masukkan dpss_candidates yang sudah ada ke daftar calon
  if (Array.isArray(raw.dpss_candidates)) {
    for (const c of raw.dpss_candidates) {
      calon.push({
        ...(typeof c === 'object' && c !== null ? c : { rawValue: c }),
        source: 'dpss_candidates',
        statusCalon: c?.statusCalon || 'kandidat'
      });
    }
  } else if (raw.dpss_candidates && typeof raw.dpss_candidates === 'object') {
    for (const [groupKey, list] of Object.entries(raw.dpss_candidates)) {
      if (Array.isArray(list)) {
        for (const c of list) {
          calon.push({
            ...(typeof c === 'object' && c !== null ? c : { rawValue: c }),
            source: 'dpss_candidates',
            candidateGroup: groupKey,
            statusCalon: c?.statusCalon || 'kandidat'
          });
        }
      }
    }
  }

  return {
    version: 'v2',
    migratedAt: new Date().toISOString(),
    dpc: dpcData,
    dpsRoot: dpsRootData,
    dpsList,
    dpssList,
    calon
  };
}

const rawData = JSON.parse(fs.readFileSync(INPUT_V1_FILE, 'utf8'));
const v2Data = migrate(rawData);

fs.mkdirSync(path.dirname(OUTPUT_V2_FILE), { recursive: true });
const tmpFile = `${OUTPUT_V2_FILE}.tmp`;
fs.writeFileSync(tmpFile, JSON.stringify(v2Data, null, 2));
fs.renameSync(tmpFile, OUTPUT_V2_FILE);

console.log('Sukses migrasi ke v2:', {
  hasDpc: Boolean(v2Data.dpc),
  dpsCount: v2Data.dpsList.length,
  dpssCount: v2Data.dpssList.length,
  calonCount: v2Data.calon.length,
  output: OUTPUT_V2_FILE
});
EOF

node migrate-v1-to-v2.js
