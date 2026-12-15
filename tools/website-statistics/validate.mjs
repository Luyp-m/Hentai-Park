// Offline validation only. No network access or site-specific adapter.
const categories = new Set(['science','education','reference']);
const keys = (value, allowed) => value && typeof value === 'object' && !Array.isArray(value) && Object.keys(value).every(k => allowed.includes(k));
export function validateSnapshot(input) {
  if (!keys(input,['schemaVersion','provider','category','region','period','rows']) ||
      input.schemaVersion !== 1 || !categories.has(input.category) ||
      typeof input.provider !== 'string' || !/^[a-z0-9_-]{1,64}$/.test(input.provider) ||
      typeof input.region !== 'string' || !/^(global|[A-Z]{2})$/.test(input.region) ||
      typeof input.period !== 'string' || !/^\d{4}-(0[1-9]|1[0-2])$/.test(input.period) ||
      !Array.isArray(input.rows) || !input.rows.length || input.rows.length > 10000) throw new Error('invalid snapshot');
  const seen = new Map();
  for (const row of input.rows) {
    if (!keys(row,['rank','domain','change']) || !Number.isSafeInteger(row.rank) || row.rank < 1 ||
        typeof row.domain !== 'string' || (row.change !== undefined && !Number.isSafeInteger(row.change))) throw new Error('invalid row');
    const domain = row.domain.toLowerCase();
    if (domain.length > 253 || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(domain)) throw new Error('invalid domain');
    const normalized = {rank:row.rank,domain,...(row.change === undefined ? {} : {change:row.change})};
    const previous = seen.get(domain);
    if (previous && JSON.stringify(previous) !== JSON.stringify(normalized)) throw new Error('conflicting duplicate');
    seen.set(domain,normalized);
  }
  return {schemaVersion:1,provider:input.provider,category:input.category,region:input.region,period:input.period,rows:[...seen.values()]};
}
