// How a suspect new item, a message that looks like phishing, is shown: by the sender's address, not the name they gave,
// and with no web address in anything shown, so the person is never offered a link from it. Every other new item shows
// no web address in its summary or why. The changes hook applies it to what it gives the agent.

// A web address: one with its scheme or www., or any name of two or more labels whose last is two or more letters, with
// any path, written with dots, full-width dots or in a defanged form such as example[.]com or example dot com. An
// ending that is also a top-level domain, such as zip, mov or md, is never taken for a file name. A file name such as
// Draft.docx, and the domain of an email address, are not taken for one.
const FILE_ENDINGS = new Set(["pdf", "doc", "docx", "xls", "xlsx", "xlsm", "csv", "ppt", "pptx", "odt", "ods", "odp", "rtf", "txt", "json",
  "xml", "html", "htm", "eml", "msg", "ics", "rar", "7z", "gz", "tar", "jpg", "jpeg", "png", "gif", "heic", "webp", "tif", "tiff", "bmp",
  "svg", "mp3", "mp4", "wav", "m4a", "parquet", "pages", "numbers", "key"]);
const DOT = String.raw`(?:[.\u3002\uFF0E\uFF61]|\[\.\]|\(\.\)|\{\.\}|\s*\[dot\]\s*|\s*\(dot\)\s*|\s+dot\s+)`;
const LABEL = String.raw`[\p{L}\p{N}](?:[\p{L}\p{N}-]{0,61}[\p{L}\p{N}])?`;
const WEB = new RegExp(String.raw`\b(?:https?|hxxps?|ftp)(?::|\[:\])//\S+|\bwww${DOT}\S+|(?<![@\p{L}\p{N}_.-])(?:${LABEL}${DOT})+\p{L}{2,}(?![\p{L}\p{N}-])(?:[/?#:]\S*)?|(?<=@)(?:${LABEL}${DOT})+\p{L}{2,}[/?#:]\S*|(?<![\p{N}.])\p{N}{1,3}(?:${DOT}\p{N}{1,3}){3}(?![\p{N}.])(?::\p{N}+)?(?:[/?#]\S*)?`, "giu");
/** An email address alone: a name, @ and a domain, with nothing after it that a web address would hold. */
const ADDRESS = /^[A-Za-z0-9._%+-]+@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}$/;

// A web address split by spaces round its dot, such as example . com, with a common ending, and a defanged one whose
// ending holds a digit, such as example[.]c0m. Real Agent's connector takes out the same, in show-card.ts.
const SPACED = new RegExp(String.raw`(?<![@\p{L}\p{N}_.-])(?:${LABEL}(?:\s+\.\s*|\.\s+))+(?:com|net|org|info|biz|io|co|uk|me|app|dev|xyz|top|site|online|shop|click|link|ru|cn)(?![\p{L}\p{N}-])(?:[/?#:]\S*)?`, "gu");
const DEFANGED = new RegExp(String.raw`(?<![@\p{L}\p{N}_.-])(?:${LABEL}(?:\[\.\]|\(\.\)|\{\.\}|\[dot\]|\(dot\)))+(?=[\p{L}\p{N}]*\p{L})[\p{L}\p{N}]{2,}(?:[/?#:]\S*)?`, "giu");

/** A text with each web address in it written as "a web address", or null for no text. Characters that show nothing,
 *  such as a zero-width space, are taken out first, and %2E and %2F read as the dot and slash they stand for. */
export function noWebAddresses(text) {
  if (typeof text !== "string") return text ?? null;
  return text.normalize("NFKC").replace(/\p{Cf}/gu, "").replace(/%2e/gi, ".").replace(/%2f/gi, "/").replace(WEB, (found) => {
    const ending = /\.(\p{L}{2,})$/u.exec(found)?.[1]?.toLowerCase();
    return ending && FILE_ENDINGS.has(ending) && !/[/?#:]/.test(found) && !/^www\./i.test(found) ? found : "a web address";
  }).replace(SPACED, "a web address").replace(DEFANGED, "a web address");
}

/** The address in a sender such as "Ann Lee <ann@example.com>", without the name the sender gave, or the text with its
 *  web addresses taken out when it holds no address. */
export function bareAddress(sender) {
  const text = String(sender ?? "").normalize("NFKC");
  const found = (/<\s*([^<>\s]+)\s*>/.exec(text) ?? /([^\s<>"',;:()]+@[^\s<>"',;:()]+)/.exec(text))?.[1];
  return found && ADDRESS.test(found) ? found : noWebAddresses(text);
}

/** A new item as the card shows it: a suspect one by its sender's address, with no web address in its summary, why,
 *  reasons, the names of the files it updates or its attachments' names. On the card itself, card true, its saved
 *  attachments' paths hold none either; the hook keeps each path, so the agent can offer to delete the file. Every
 *  item comes from outside the firm's own records, so any other item has no web address in its summary or why, which
 *  triage wrote from the item's own text; the rest of it is as it is. */
export function shownItem(item, { card = false } = {}) {
  if (!item || typeof item !== "object") return item;
  if (item.class !== "suspect")
    return { ...item, ...Object.fromEntries(["summary", "why"].filter(k => k in item).map(k => [k, noWebAddresses(item[k])])) };
  return {
    ...item,
    ...Object.fromEntries(["source", "date", "scope", "due"].filter(k => typeof item[k] === "string").map(k => [k, noWebAddresses(item[k])])),
    from_or_title: bareAddress(item.from_or_title),
    summary: noWebAddresses(item.summary),
    why: noWebAddresses(item.why),
    reasons: (Array.isArray(item.reasons) ? item.reasons : []).map(noWebAddresses).filter(r => typeof r === "string" && r.trim()),
    related: (Array.isArray(item.related) ? item.related : []).map(r => r && typeof r === "object" ? { ...r, name: noWebAddresses(r.name) } : r),
    attachments: (Array.isArray(item.attachments) ? item.attachments : []).map(a => !a || typeof a !== "object" ? a : {
      ...a, filename: noWebAddresses(a.filename), ...(card && typeof a.path === "string" ? { path: noWebAddresses(a.path) } : {}),
    }),
  };
}
