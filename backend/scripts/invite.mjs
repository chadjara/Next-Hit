import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { spawnSync } from "node:child_process";
import { accessHash, randomToken } from "../src/crypto.mjs";
import { djAccessKey, djEmail } from "../src/validation.mjs";

const [, , address, ...options] = process.argv;
const email = address?.trim().toLowerCase();
if (!email || !djEmail.test(email) || options.some(arg => !["--remote", "--rotate"].includes(arg))) {
  console.error("Usage: npm run invite -- dj@example.com [--remote] [--rotate]");
  process.exit(1);
}

let pepper = process.env.AUTH_PEPPER;
if (!pepper && !options.includes("--remote")) {
  const local = readFileSync(".dev.vars", "utf8").match(/^AUTH_PEPPER\s*=\s*(.+)$/m)?.[1]?.trim();
  pepper = local?.replace(/^["']|["']$/g, "");
}
if (!pepper || pepper.length < 32) throw new Error("Set the same AUTH_PEPPER used by the target Worker.");

const providedKey = process.env.NEXT_HIT_DJ_ACCESS_KEY;
const suppliedKey = djAccessKey(providedKey);
// Shorter keys issued earlier still sign in. New ones follow the password rule.
if (providedKey !== undefined && (!suppliedKey || suppliedKey.length < 12)) {
  throw new Error("NEXT_HIT_DJ_ACCESS_KEY must be between 12 and 128 characters.");
}
const key = suppliedKey ?? randomToken();
const hash = await accessHash(pepper, "pilot", key);
const escapeSQL = value => "'" + value.replaceAll("'", "''") + "'";
const login = escapeSQL(email);
const sql = options.includes("--rotate") ? `
  INSERT INTO djs (id, email, access_hash, last_active_at) VALUES ('${randomUUID()}', ${login}, '${hash}', unixepoch()*1000)
  ON CONFLICT(email) DO UPDATE SET access_hash = excluded.access_hash;
` : `INSERT INTO djs (id, email, access_hash, last_active_at) VALUES ('${randomUUID()}', ${login}, '${hash}', unixepoch()*1000);`;

const run = spawnSync(process.execPath, [
  "node_modules/wrangler/bin/wrangler.js", "d1", "execute", "DB",
  options.includes("--remote") ? "--remote" : "--local", "--command", sql
], { encoding: "utf8" });
if (run.status !== 0) {
  console.error("Could not issue this invitation. Check database setup or use --rotate for an existing account.");
  process.exit(1);
}
if (suppliedKey) console.log(options.includes("--rotate") ? "DJ access key replaced." : "DJ access key registered.");
else console.log(`Email: ${email}\nPilot access key: ${key}\nShare the key privately with the DJ.`);
