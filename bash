node -e '
const Database = require("better-sqlite3");
const db = new Database("/root/ip555-org-vps/data/ip555.db", { readonly: true });
for (const t of ["candidates", "whatsapp_registrations", "dpc_units", "dps_units", "dpss_units"]) {
  const cnt = db.prepare(`SELECT COUNT(*) AS c FROM ${t}`).get().c;
  const cols = db.prepare(`PRAGMA table_info(${t})`).all().map(r => r.name);
  const sample = db.prepare(`SELECT * FROM ${t} LIMIT 1`).get();
  console.log(`\n=== ${t} (${cnt} rows) | cols: ${cols.join(", ")} ===`);
  console.log(JSON.stringify(sample, null, 2)?.slice(0, 700));
}
'
