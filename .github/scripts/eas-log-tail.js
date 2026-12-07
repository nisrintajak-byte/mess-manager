// Prints the last lines of an EAS build log (JSON lines) as GitHub warnings.
const fs = require('fs');
const lines = fs.readFileSync(process.argv[2], 'utf8').split('\n').filter(Boolean);
const msgs = lines.map((l) => { try { const j = JSON.parse(l); return (j.phase ? '[' + j.phase + '] ' : '') + (j.msg || ''); } catch { return l; } });
const failIdx = msgs.findIndex((m) => /What went wrong|FAILURE: Build failed|error:/i.test(m));
const pick = failIdx >= 0 ? msgs.slice(Math.max(0, failIdx - 30), failIdx + 30) : msgs.slice(-60);
for (const m of pick) console.log('::warning title=eas log::' + String(m).replace(/\s+/g, ' ').slice(0, 350));
