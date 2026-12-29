import { catalogRoot } from '../public/catalog-search.js';
import { APIError, invalid, uuid } from './validation.mjs';

// Only a single bounded lookup shard is read, and only for an explicitly selected
// catalog recording. Titles always come from the immutable first-party catalog.
export async function resolveCatalogSelection(env, request, body) {
  if (!Object.hasOwn(body, 'catalogId')) return body;
  if (typeof body.submissionId !== "string" || !uuid.test(body.submissionId)) throw invalid("Try sending the request again.");
  const id = body.catalogId;
  if (typeof id !== 'string' || !uuid.test(id) || id !== id.toLowerCase()) throw invalid('Select a song from the catalog again.');
  if (Object.keys(body).some(k => !['submissionId','catalogId'].includes(k))) throw invalid('Select a song or enter it manually, not both.');
  const url = new URL(request.url);
  url.pathname = `${catalogRoot}/lookup/${id.slice(0,3)}.json`;
  url.search = '';
  let rows;
  try {
    const response = await env.ASSETS.fetch(new Request(url, {method:'GET'}));
    if (response.status === 404) throw invalid('That song is no longer in the catalog. Enter it manually.');
    if (!response.ok) throw new Error();
    const raw = await response.text();
    if (raw.length > 256_000) throw new Error();
    rows = JSON.parse(raw);
    if (!Array.isArray(rows)) throw new Error();
  } catch (error) {
    if (error instanceof APIError) throw error;
    throw new APIError(503, 'catalog_unavailable', 'The catalog is temporarily unavailable. Enter the song manually or try again.');
  }
  const row = rows.find(entry => Array.isArray(entry) && entry.length === 3 && entry[0] === id);
  if (!row) throw invalid('That song is no longer in the catalog. Enter it manually.');
  return { submissionId: body.submissionId, title: row[1], artist: row[2] };
}
