import records from './catalog.json';

export const assets = records.map((record) => ({ ...record, license: 'CC0-1.0' }));
export const sources = [...new Set(assets.map((a) => a.source))].sort();
export const types = [...new Set(assets.map((a) => a.type))].sort();

export function search({ query = '', source, type, offset = 0, limit = 12 }) {
  const words = query.toLowerCase().trim().split(/\s+/);
  const hits = assets.filter((a) => {
    if ((source && source !== a.source) || (type && type !== a.type)) return false;
    const text = [a.title, a.type, a.source, a.tags, a.id].join(' ').toLowerCase();
    return words.every((word) => text.includes(word));
  });
  return { total: hits.length, items: hits.slice(offset, offset + limit) };
}
