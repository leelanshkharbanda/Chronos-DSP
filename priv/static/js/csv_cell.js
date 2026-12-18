export function csvCell(value) {
  if (value == null) return "";
  if (typeof value === "number") return Number.isFinite(value) ? String(value) : "";

  let text = typeof value === "object" ? JSON.stringify(value) : String(value);
  if (/^[\t\r]|^\s*[=+@-]/u.test(text)) text = "'" + text;
  return /[",\r\n]/.test(text) ? '"' + text.replaceAll('"', '""') + '"' : text;
}
