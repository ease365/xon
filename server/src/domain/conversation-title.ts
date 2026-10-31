export function cleanGeneratedTitle(value: unknown): string {
  if (typeof value !== 'string') throw new Error('title_invalid');
  const title = value.trim().replace(/^[「“"](.*)[」”"]$/u, '$1').trim();
  if (!title || [...title].length > 32 || /[\p{Cc}\p{Cf}]/u.test(title) || /[`#]/u.test(title)) throw new Error('title_invalid');
  return title;
}
