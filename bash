cat << 'EOF' > /root/rekrutmen/migrate_v1.js
#!/usr/bin/env node
'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const Database = require('better-sqlite3');
const sharp = require('sharp');
const { db, STRUKTUR_TEMPLATE, KECAMATAN_TEMANGGUNG, createEmptyStruktur, hashPassword } = require('./db');

const V1_DIR = path.resolve(process.argv[2] || '/root/ip555-org-vps');
const V2_DATADIRI_DIR = path.join(__dirname, 'public', 'datadiri');
fs.mkdirSync(V2_DATADIRI_DIR, { recursive: true });

if (!fs.existsSync(V1_DIR)) {
  console.error(`[ERROR] Direktori v1 tidak ditemukan: ${V1_DIR}`);
  process.exit(1);
}

const v2DbFile = path.join(__dirname, 'data', 'ip555_v2.db');
if (fs.existsSync(v2DbFile)) {
  const bak = `${v2DbFile}.pre_migrate_${Date.now()}`;
  fs.copyFileSync(v2DbFile, bak);
  console.log(`[BACKUP] Database v2 dibackup ke ${bak}`);
}

const SLOT_ALIASES = {
  dewan_pengawas: 'pengawas',
  pengawas: 'pengawas',
  ketua: 'ketua',
  ketua_dpc: 'ketua',
  ketua_dps: 'ketua',
  ketua_dpss: 'ketua',
  wakil_ketua: 'wakil_ketua',
  wakil_ketua_1: 'wakil_ketua_1',
  wakil_ketua_i: 'wakil_ketua_1',
  wakilketua1: 'wakil_ketua_1',
  wakil_ketua_2: 'wakil_ketua_2',
  wakil_ketua_ii: 'wakil_ketua_2',
  wakilketua2: 'wakil_ketua_2',
  sekretaris: 'sekretaris',
  wakil_sekretaris: 'wakil_sekretaris',
  wakilsekretaris: 'wakil_sekretaris',
  bendahara: 'bendahara',
  wakil_bendahara: 'wakil_bendahara',
  wakilbendahara: 'wakil_bendahara',
  anggota_1: 'anggota_1',
  anggota1: 'anggota_1',
  anggota_2: 'anggota_2',
  anggota2: 'anggota_2'
};

function normalizeSlotKey(level, rawKey) {
  if (!rawKey) return '';
  const validKeys = new Set(STRUKTUR_TEMPLATE[level].map((s) => s.key));
  const cleaned = String(rawKey)
    .replace(/([a-z0-9])([A-Z])/g, '$1_$2')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_|_$/g, '');

  if (validKeys.has(cleaned)) return cleaned;
  if (SLOT_ALIASES[cleaned] && validKeys.has(SLOT_ALIASES[cleaned])) return SLOT_ALIASES[cleaned];

  if (level === 'DPC' && cleaned.startsWith('seksi_')) {
    const asBidang = cleaned.replace(/^seksi_/, 'bidang_');
    if (validKeys.has(asBidang)) return asBidang;
  }
  if (level === 'DPS' && cleaned.startsWith('bidang_')) {
    const asSeksi = cleaned.replace(/^bidang_/, 'seksi_');
    if (validKeys.has(asSeksi)) return asSeksi;
  }
  if (level === 'DPSS' && (cleaned === 'wakil_ketua_1' || cleaned === 'wakil_ketua_2')) {
    return 'wakil_ketua';
  }

  const byLabel = STRUKTUR_TEMPLATE[level].find(
    (s) => s.label.toLowerCase().replace(/[^a-z0-9]+/g, '_') === cleaned
  );
  return byLabel ? byLabel.key : '';
}

function resolveDpsId(rawIdOrName) {
  const val = String(rawIdOrName || '').trim();
  if (!val) return '';
  const byId = KECAMATAN_TEMANGGUNG.find((k) => k.id.toLowerCase() === val.toLowerCase());
  if (byId) return byId.id;
  const cleanName = val.toUpperCase().replace(/^DPS\s+|^KEC\.?\s+|^KECAMATAN\s+/i, '').trim();
  const byName = KECAMATAN_TEMANGGUNG.find((k) => k.name === cleanName);
  if (byName) return byName.id;
  const partial = KECAMATAN_TEMANGGUNG.find((k) => cleanName.includes(k.name));
  return partial ? partial.id : '';
}

function normalizeNik(rawNik, fallbackSeed) {
  const digits = String(rawNik || '').replace(/\D/g, '');
  if (digits.length === 16) return digits;
  const hash = crypto.createHash('md5').update(String(fallbackSeed)).digest('hex');
  const numPart = String(parseInt(hash.slice(0, 12), 16)).padStart(12, '0').slice(0, 12);
  return `9900${numPart}`;
}

function normalizePhone(rawPhone) {
  let d = String(rawPhone || '').replace(/\D/g, '');
  if (!d) return '';
  if (d.startsWith('62')) d = '0' + d.slice(2);
  else if (d.startsWith('8')) d = '0' + d;
  return d;
}

function resolveImageBuffer(rawVal) {
  if (!rawVal || typeof rawVal !== 'string') return null;
  const trimmed = rawVal.trim();
  if (!trimmed) return null;

  const b64Match = trimmed.match(/^data:image\/[a-zA-Z0-9+.-]+;base64,(.+)$/);
  if (b64Match) {
    try { return Buffer.from(b64Match[1], 'base64'); } catch { return null; }
  }

  const cleanRel = trimmed.split('?')[0].replace(/^\/+/, '');
  const candidates = [
    path.join(V1_DIR, 'public', cleanRel),
    path.join(V1_DIR, cleanRel),
    path.join(V1_DIR, 'public', 'datadiri', path.basename(cleanRel)),
    path.join(V1_DIR, 'public', 'uploads', path.basename(cleanRel)),
    path.join(V1_DIR, 'datadiri', path.basename(cleanRel)),
    path.join(V1_DIR, 'uploads', path.basename(cleanRel))
  ];
  for (const p of candidates) {
    if (fs.existsSync(p) && fs.statSync(p).isFile()) {
      return fs.readFileSync(p);
    }
  }
  return null;
}

async function convertAndSaveMedia(buf, nik, kind) {
  if (!buf) return '';
  try {
    if (kind === 'pasfoto') {
      const fname = `${nik}-pasfoto.jpg`;
      await sharp(buf).rotate().resize({ width: 900, height: 1200, fit: 'inside', withoutEnlargement: true }).jpeg({ quality: 88 }).toFile(path.join(V2_DATADIRI_DIR, fname));
      return `/datadiri/${fname}`;
    }
    if (kind === 'ktp') {
      const fname = `${nik}-ktp.jpg`;
      await sharp(buf).rotate().resize({ width: 1600, height: 1600, fit: 'inside', withoutEnlargement: true }).normalize().jpeg({ quality: 90 }).toFile(path.join(V2_DATADIRI_DIR, fname));
      return `/datadiri/${fname}`;
    }
    const fname = `${nik}-ttd.png`;
    const { data, info } = await sharp(buf).rotate().resize({ width: 900, height: 450, fit: 'inside', withoutEnlargement: true }).grayscale().normalize().raw().toBuffer({ resolveWithObject: true });
    const rgba = Buffer.alloc(info.width * info.height * 4);
    for (let i = 0; i < data.length; i++) {
      const v = data[i];
      const p = i * 4;
      if (v > 185) {
        rgba[p] = 255; rgba[p + 1] = 255; rgba[p + 2] = 255; rgba[p + 3] = 0;
      } else {
        const ink = Math.max(0, Math.min(255, Math.round(v * 0.6)));
        rgba[p] = ink; rgba[p + 1] = ink; rgba[p + 2] = Math.min(255, ink + 25); rgba[p + 3] = 255;
      }
    }
    await sharp(rgba, { raw: { width: info.width, height: info.height, channels: 4 } }).png().toFile(path.join(V2_DATADIRI_DIR, fname));
    return `/datadiri/${fname}`;
  } catch (err) {
    console.warn(`[WARN] Gagal memproses gambar ${kind} untuk NIK ${nik}: ${err.message}`);
    return '';
  }
}

async function runMigration() {
  const v1DbPath = path.join(V1_DIR, 'data', 'ip555.db');
  if (!fs.existsSync(v1DbPath)) {
    console.error(`[ERROR] Database v1 tidak ditemukan di ${v1DbPath}`);
    process.exit(1);
  }

  console.log(`[MIGRASI] Membaca SQLite v1 dari ${v1DbPath} ...`);
  const oldDb = new Database(v1DbPath, { readonly: true });
  const tables = oldDb.prepare("SELECT name FROM sqlite_master WHERE type='table'").all().map((r) => r.name);

  const readTable = (name) => (tables.includes(name) ? oldDb.prepare(`SELECT * FROM ${name}`).all() : []);
  const candidatesRows = readTable('candidates');
  const dpcRows = readTable('dpc_units');
  const dpsRows = readTable('dps_units');
  const dpssRows = readTable('dpss_units');
  const userRows = readTable('users');
  oldDb.close();

  const personMap = new Map();
  let tempNikCounter = 0;
  let mediaCopied = 0;

  async function upsertPersonRecord(rawObj, fallbackHint = '') {
    if (!rawObj || typeof rawObj !== 'object') return '';
    const nama = String(rawObj.nama || rawObj.name || '').trim().toUpperCase();
    if (!nama) return '';

    const nik = normalizeNik(rawObj.nik, `${nama}_${fallbackHint}_${++tempNikCounter}`);
    const existing = personMap.get(nik) || {
      nik,
      nama,
      alamat: '',
      usaha: '',
      nomor: '',
      ktp: '',
      pasfoto: '',
      ttd: '',
      tanggal: rawObj.tanggal || rawObj.updated_at || rawObj.created_at || new Date().toISOString()
    };

    existing.nama = nama || existing.nama;
    existing.alamat = String(rawObj.alamat || existing.alamat || '').trim().toUpperCase();
    existing.usaha = String(rawObj.usaha || rawObj.pekerjaan || existing.usaha || '').trim().toUpperCase();
    existing.nomor = normalizePhone(rawObj.no_hp || rawObj.nomor || rawObj.hp) || existing.nomor;

    const ktpRaw = rawObj.foto_ktp || rawObj.ktp || '';
    const fotoRaw = rawObj.pas_foto || rawObj.pasfoto || rawObj.foto || '';
    const ttdRaw = rawObj.ttd || '';

    if (ktpRaw && !existing.ktp) {
      const buf = resolveImageBuffer(ktpRaw);
      if (buf) {
        existing.ktp = await convertAndSaveMedia(buf, nik, 'ktp');
        if (existing.ktp) mediaCopied++;
      }
    }
    if (fotoRaw && !existing.pasfoto) {
      const buf = resolveImageBuffer(fotoRaw);
      if (buf) {
        existing.pasfoto = await convertAndSaveMedia(buf, nik, 'pasfoto');
        if (existing.pasfoto) mediaCopied++;
      }
    }
    if (ttdRaw && !existing.ttd) {
      const buf = resolveImageBuffer(ttdRaw);
      if (buf) {
        existing.ttd = await convertAndSaveMedia(buf, nik, 'ttd');
        if (existing.ttd) mediaCopied++;
      }
    }

    personMap.set(nik, existing);
    return nik;
  }

  for (const c of candidatesRows) {
    await upsertPersonRecord(c, 'candidate');
  }

  async function parseMembersJson(level, unitRow, unitLabel) {
    const result = createEmptyStruktur(level);
    let rawMembers = unitRow.members_json || unitRow.struktur_json || '{}';
    if (typeof rawMembers === 'string') {
      try { rawMembers = JSON.parse(rawMembers); } catch { rawMembers = {}; }
    }
    if (!rawMembers || typeof rawMembers !== 'object') return result;

    for (const [key, memberObj] of Object.entries(rawMembers)) {
      if (!memberObj || typeof memberObj !== 'object') continue;
      const slotKey = normalizeSlotKey(level, key) || normalizeSlotKey(level, memberObj.id) || normalizeSlotKey(level, memberObj.jabatan);
      if (!slotKey) continue;
      if (!String(memberObj.nama || '').trim()) continue;

      const nik = await upsertPersonRecord(memberObj, `${unitLabel}_${slotKey}`);
      if (nik) result[slotKey] = nik;
    }
    return result;
  }

  let dpcStruktur = null;
  if (dpcRows.length) {
    dpcStruktur = await parseMembersJson('DPC', dpcRows[0], 'DPC');
  }

  const dpsUpdates = [];
  for (const row of dpsRows) {
    const dpsId = resolveDpsId(row.id || row.kecamatan);
    if (!dpsId) continue;
    const st = await parseMembersJson('DPS', row, dpsId);
    dpsUpdates.push({ dpsId, struktur: st });
  }

  const dpssUpserts = [];
  for (const row of dpssRows) {
    const dpsId = resolveDpsId(row.dps_id);
    const desaName = String(row.desa || row.name || '').trim().toUpperCase();
    if (!dpsId || !desaName) continue;
    const st = await parseMembersJson('DPSS', row, `${dpsId}_${desaName}`);
    const id = String(row.id || `dpss_${dpsId}_${desaName.toLowerCase().replace(/[^a-z0-9]+/g, '_')}`);
    dpssUpserts.push({ id, dpsId, desaName, struktur: st });
  }

  const now = new Date().toISOString();
  const tx = db.transaction(() => {
    const insPerson = db.prepare(`
      INSERT INTO persons (nik, nama, alamat, usaha, nomor, ktp, pasfoto, ttd, tanggal)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(nik) DO UPDATE SET
        nama = excluded.nama,
        alamat = CASE WHEN excluded.alamat != '' THEN excluded.alamat ELSE persons.alamat END,
        usaha = CASE WHEN excluded.usaha != '' THEN excluded.usaha ELSE persons.usaha END,
        nomor = CASE WHEN excluded.nomor != '' THEN excluded.nomor ELSE persons.nomor END,
        ktp = CASE WHEN excluded.ktp != '' THEN excluded.ktp ELSE persons.ktp END,
        pasfoto = CASE WHEN excluded.pasfoto != '' THEN excluded.pasfoto ELSE persons.pasfoto END,
        ttd = CASE WHEN excluded.ttd != '' THEN excluded.ttd ELSE persons.ttd END
    `);
    for (const p of personMap.values()) {
      insPerson.run(p.nik, p.nama, p.alamat, p.usaha, p.nomor, p.ktp, p.pasfoto, p.ttd, p.tanggal);
    }

    if (dpcStruktur) {
      db.prepare('UPDATE dpc_units SET struktur_json = ?, updated_at = ? WHERE id = ?')
        .run(JSON.stringify(dpcStruktur), now, 'dpc_temanggung');
    }

    const updDps = db.prepare('UPDATE dps_units SET struktur_json = ?, updated_at = ? WHERE id = ?');
    for (const d of dpsUpdates) {
      updDps.run(JSON.stringify(d.struktur), now, d.dpsId);
    }

    const insDpss = db.prepare(`
      INSERT INTO dpss_units (id, dps_id, name, struktur_json, updated_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        name = excluded.name,
        struktur_json = excluded.struktur_json,
        updated_at = excluded.updated_at
    `);
    for (const ds of dpssUpserts) {
      insDpss.run(ds.id, ds.dpsId, ds.desaName, JSON.stringify(ds.struktur), now);
    }

    const insUser = db.prepare(`
      INSERT OR IGNORE INTO users (username, password_hash, role, dps_id, dpss_id, display_name)
      VALUES (?, ?, ?, ?, ?, ?)
    `);
    for (const u of userRows) {
      const uname = String(u.username || '').trim().toLowerCase();
      if (!uname) continue;
      const role = ['DPC', 'DPS', 'DPSS'].includes(String(u.role || '').toUpperCase())
        ? String(u.role).toUpperCase()
        : 'DPS';
      const pHash = u.password_hash || (u.password ? hashPassword(u.password) : hashPassword('ip555temanggung'));
      insUser.run(uname, pHash, role, resolveDpsId(u.dps_id) || '', u.dpss_id || '', u.display_name || uname);
    }
  });
  tx();

  const dpcFilled = dpcStruktur ? Object.values(dpcStruktur).filter(Boolean).length : 0;
  const dpsFilled = dpsUpdates.reduce((acc, d) => acc + Object.values(d.struktur).filter(Boolean).length, 0);
  const dpssFilled = dpssUpserts.reduce((acc, d) => acc + Object.values(d.struktur).filter(Boolean).length, 0);

  console.log('\n================ HASIL MIGRASI V1 -> V2 ================');
  console.log(`• Total Person / Pengurus Terdata : ${personMap.size} orang`);
  console.log(`• Total Berkas Media Tersalin     : ${mediaCopied} file (Pas Foto / KTP / TTD)`);
  console.log(`• Kursi DPC Terisi                : ${dpcFilled}`);
  console.log(`• Kursi DPS Terisi (${dpsUpdates.length} Kec.)     : ${dpsFilled}`);
  console.log(`• Unit DPSS Desa & Kursi Terisi   : ${dpssUpserts.length} desa (${dpssFilled} kursi)`);
  console.log('========================================================\n');
}

runMigration().catch((err) => {
  console.error('[MIGRASI GAGAL]', err);
  process.exit(1);
});
EOF
node migrate_v1.js /root/ip555-org-vps
./update.sh
