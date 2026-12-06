export function isSafeExternalUrl(
  raw?: string | null,
  allowLocalDevHttp: boolean = Boolean(import.meta.env.DEV),
): raw is string {
  if (!raw) return false
  const trimmed = raw.trim()
  if (!trimmed) return false

  try {
    const parsed = new URL(trimmed)
    if (parsed.protocol === 'https:') {
      return Boolean(parsed.hostname)
    }
    if (
      allowLocalDevHttp &&
      parsed.protocol === 'http:' &&
      (parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1')
    ) {
      return true
    }
    return false
  } catch {
    return false
  }
}

export function getSafeExternalUrl(
  raw?: string | null,
  allowLocalDevHttp: boolean = Boolean(import.meta.env.DEV),
): string | null {
  if (!isSafeExternalUrl(raw, allowLocalDevHttp)) return null
  return raw.trim()
}
