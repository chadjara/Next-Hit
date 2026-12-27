const window = 10 * 60_000;

// One IPv6 connection holds a whole /64, and a site can hold a /48, so counting full
// addresses counts nothing. IPv4 addresses are already shared and stay as they are.
export function networks(address) {
  const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/i.exec(address)?.[1];
  if (mapped) return { near: mapped, site: mapped };
  if (!address.includes(":")) return { near: address, site: address };
  const [head, tail] = address.toLowerCase().split("%")[0].split("::");
  const groups = text => text ? text.split(":") : [];
  const left = groups(head);
  const right = groups(tail);
  const missing = tail === undefined ? 0 : Math.max(0, 8 - left.length - right.length);
  const full = [...left, ...Array(missing).fill("0"), ...right].map(group => group.replace(/^0+(?=.)/, ""));
  return { near: full.slice(0, 4).join(":") + "::/64", site: full.slice(0, 3).join(":") + "::/48" };
}

// Counts one attempt in the current ten-minute window. False once `max` have been used.
export async function attempt(store, key, max) {
  return Boolean(await store.query(`INSERT INTO login_limits VALUES (?, ?, 1)
    ON CONFLICT(ip_hash,bucket) DO UPDATE SET attempts=attempts+1 WHERE attempts < ?
    RETURNING attempts`, key, Math.floor(store.now / window), max).first());
}

// The wider site gets three times the allowance, so neighbours on one provider aren't lumped together.
export async function networkAttempt(store, domain, max) {
  const { near, site } = await store.network(domain);
  if (!await attempt(store, near, max)) return false;
  return near === site || await attempt(store, site, max * 3);
}
