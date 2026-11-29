// The native host sends the Mac's regional locale independently of its
// interface language. Standalone renderer callers can use the WebKit default.
let dateLocale

export function setDateLocale(locale) {
  dateLocale = locale || undefined
}

export function formatDate(raw) {
  if (!raw) return ''
  const date = new Date(raw)
  if (Number.isNaN(date.getTime())) return raw
  const options = { day: 'numeric', month: 'short', year: 'numeric' }
  // A date without a time is a calendar day, not a UTC instant.
  if (/^\d{4}-\d{2}-\d{2}$/.test(raw)) options.timeZone = 'UTC'
  return date.toLocaleDateString(dateLocale, options)
}
