// Offline validation only. No network access or site-specific adapter.
const categories = new Set(['science','education','reference']);
const keys = (value, allowed) => value && typeof value === 'object' && !Array.isArray(value) && Object.keys(value).every(k => allowed.includes(k));
const adultCategories = new Set(['adult','adult_video','adult_comics','adult_audio','adult_fiction']);
export function validateSnapshot(input, {adult = false} = {}) {
  if (!keys(input,['schemaVersion','provider','category','region','period','rows']) ||
      input.schemaVersion !== (adult ? 2 : 1) || !(adult ? adultCategories : categories).has(input.category) ||
      typeof input.provider !== 'string' || !/^[a-z0-9_-]{1,64}$/.test(input.provider) ||
      typeof input.region !== 'string' || !/^(global|[A-Z]{2})$/.test(input.region) ||
      typeof input.period !== 'string' || input.period.startsWith('0000') || !/^\d{4}-(0[1-9]|1[0-2])$/.test(input.period) ||
      !Array.isArray(input.rows) || !input.rows.length || input.rows.length > 10000) throw new Error('invalid snapshot');
  const seen = new Map();
  for (const row of input.rows) {
    if (!keys(row,['rank','domain','change']) || !Number.isSafeInteger(row.rank) || row.rank < 1 ||
        typeof row.domain !== 'string' || (row.change !== undefined && !Number.isSafeInteger(row.change))) throw new Error('invalid row');
    if (/[^\x00-\x7f]/.test(row.domain)) throw new Error('invalid domain');
    const domain = row.domain.toLowerCase().replace(/\.$/, '');
    if (/\.(local|localhost|internal|onion)$/.test(domain)) throw new Error('invalid domain');
    if (domain.length > 253 || !/^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(domain)) throw new Error('invalid domain');
    const normalized = {rank:row.rank,domain,...(row.change === undefined ? {} : {change:row.change})};
    const previous = seen.get(domain);
    if (previous && JSON.stringify(previous) !== JSON.stringify(normalized)) throw new Error('conflicting duplicate');
    seen.set(domain,normalized);
  }
  return {schemaVersion:input.schemaVersion,provider:input.provider,category:input.category,region:input.region,period:input.period,rows:[...seen.values()]};
}

// Strict table fragments only. Never load scripts, styles, links or nested markup.
export function parseDirectory(text, options) {
  if (typeof text !== 'string' || Buffer.byteLength(text) > 4 * 1024 * 1024) throw new Error('invalid size');
  const s = text.trim();
  if (!s.startsWith('<')) return validateSnapshot(JSON.parse(s), options);
  const header = /^<table\s+data-version="([12])"\s+data-provider="([a-z0-9_-]+)"\s+data-category="([a-z_]+)"\s+data-region="([A-Za-z]+)"\s+data-period="([0-9-]+)">/.exec(s);
  if (!header || !s.endsWith('</table>')) throw new Error('invalid table');
  const [,version,provider,category,region,period] = header;
  const body = s.slice(header[0].length, -8).trim();
  const row = /<tr>\s*<td>(\d+)<\/td>\s*<td>([A-Za-z0-9.-]+)<\/td>(?:\s*<td>([+-]?\d+)<\/td>)?\s*<\/tr>\s*/y;
  const rows = [];
  while (row.lastIndex < body.length) {
    const match = row.exec(body);
    if (!match || rows.length >= 10000) throw new Error('invalid row');
    const [,rank,domain,change] = match;
    rows.push({rank:Number(rank), domain, ...(change === undefined ? {} : {change:Number(change)})});
  }
  return validateSnapshot({schemaVersion:Number(version),provider,category,region,period,rows}, options);
}
