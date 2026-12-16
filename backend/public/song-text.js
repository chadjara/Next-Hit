// The form and Worker share this check. It is a courtesy to guests as well
// as a second line of defense. Queue entries always render as plain text.
export function containsLink(value) {
  if (!value) return false;
  const text = value.normalize("NFKC").replace(/\p{Cf}/gu, "")
    .replace(/[\u3002\uff61]|\[\.\]/gu, ".")
    .replace(/%([0-9a-f]{2})/gi, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  // Keep common dotted stage names and initials usable.
  if (/^will\.i\.am$/i.test(text.trim())) return false;
  return /[\\/]{2}\s*[\p{L}\p{N}\[]/u.test(text)
    || /\b(?:https?|ftps?|file|data|javascript|mailto|sms|tel|spotify|itms-apps|intent)\s*:/i.test(text)
    || /\bwww\d*\s*\./i.test(text)
    || /[\p{L}\p{N}]\.(?:\p{L}{2,}|xn--[a-z0-9-]+)(?![\p{L}\p{N}-])/iu.test(text)
    || /\b(?:\d{1,3}\.){3}\d{1,3}\b|\[[a-f0-9:]*:[a-f0-9:]+\]/i.test(text);
}
