export type AuthEntrance = 'legacy' | 'payroll_staff'

export interface ClerkRuntimeConfig {
  authEntrance: AuthEntrance
  publishableKey: string | undefined
  isClerkEnabled: boolean
  afterSignOutUrl: string
  signInUrl?: string
}

export function isClerkConfigured(publishableKey: string | undefined): boolean {
  const normalized = publishableKey?.trim()
  return Boolean(normalized && /^pk_(test|live)_[A-Za-z0-9_-]{20,}$/.test(normalized))
}

export function isProductionAuthUnavailable({
  isClerkEnabled,
  isProduction,
}: {
  isClerkEnabled: boolean
  isProduction: boolean
}): boolean {
  return isProduction && !isClerkEnabled
}

export function isSharedStaffLoginFlagEnabled(flag: string | undefined): boolean {
  return flag === 'true'
}

export function isSharedStaffPath(pathname: string): boolean {
  const normalized = pathname.trim().toLowerCase()
  return (
    normalized === '/staff' ||
    normalized.startsWith('/staff/') ||
    normalized === '/admin' ||
    normalized.startsWith('/admin/')
  )
}

export function crossesAuthEntrance({
  fromPathname,
  toPathname,
  sharedStaffLoginFlag,
}: {
  fromPathname: string
  toPathname: string
  sharedStaffLoginFlag: string | undefined
}): boolean {
  if (!isSharedStaffLoginFlagEnabled(sharedStaffLoginFlag)) {
    return false
  }
  return isSharedStaffPath(fromPathname) !== isSharedStaffPath(toPathname)
}

const STAFF_RETURN_TO_STORAGE_KEY = 'cst_staff_return_to'

function hasControlCharacters(value: string): boolean {
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i)
    if (code <= 0x1f || code === 0x7f) {
      return true
    }
  }
  return false
}

function hasTraversalSegment(pathname: string): boolean {
  return pathname.split('/').some((segment) => {
    try {
      const decoded = decodeURIComponent(segment)
      return decoded === '..' || decoded.includes('/') || decoded.includes('\\')
    } catch {
      return true
    }
  })
}

export function resolveSafeStaffReturnUrl(
  raw: string | null | undefined,
  fallback = '/admin',
): string {
  const candidate = raw?.trim()
  if (
    !candidate ||
    !candidate.startsWith('/') ||
    candidate.startsWith('//') ||
    candidate.includes('\\') ||
    hasControlCharacters(candidate)
  ) {
    return fallback
  }

  try {
    const parsed = new URL(candidate, 'https://cornerstone.local')
    if (parsed.origin !== 'https://cornerstone.local') {
      return fallback
    }

    if (hasTraversalSegment(parsed.pathname)) {
      return fallback
    }

    const normalizedPath = parsed.pathname.toLowerCase()
    const isAllowedAdminPath =
      normalizedPath === '/admin' || normalizedPath.startsWith('/admin/')
    if (!isAllowedAdminPath) {
      return fallback
    }

    return `${parsed.pathname}${parsed.search}${parsed.hash}`
  } catch {
    return fallback
  }
}

export function appendNonClerkHash(rawReturnParam: string | null, hash: string): string | null {
  if (rawReturnParam === null) return null
  if (!hash || rawReturnParam.includes('#') || hash.toLowerCase().startsWith('#__clerk')) {
    return rawReturnParam
  }
  return `${rawReturnParam}${hash}`
}

export function buildStaffSignInUrl(rawReturnTo?: string | null): string {
  const safeReturnTo = resolveSafeStaffReturnUrl(rawReturnTo)
  return safeReturnTo === '/admin'
    ? '/staff/sign-in'
    : `/staff/sign-in?return_to=${encodeURIComponent(safeReturnTo)}`
}

export function saveSafeStaffReturnUrl(rawReturnTo: string | null | undefined): void {
  if (typeof window === 'undefined') return
  const safeReturnTo = resolveSafeStaffReturnUrl(rawReturnTo)
  try {
    if (safeReturnTo === '/admin') {
      window.sessionStorage.removeItem(STAFF_RETURN_TO_STORAGE_KEY)
    } else {
      window.sessionStorage.setItem(STAFF_RETURN_TO_STORAGE_KEY, safeReturnTo)
    }
  } catch {
    // Storage can be unavailable in private or locked-down browser contexts.
  }
}

export function readSafeStaffReturnUrl(fallback = '/admin'): string {
  if (typeof window === 'undefined') return fallback
  try {
    return resolveSafeStaffReturnUrl(
      window.sessionStorage.getItem(STAFF_RETURN_TO_STORAGE_KEY),
      fallback,
    )
  } catch {
    return fallback
  }
}

export function clearSafeStaffReturnUrl(): void {
  if (typeof window === 'undefined') return
  try {
    window.sessionStorage.removeItem(STAFF_RETURN_TO_STORAGE_KEY)
  } catch {
    // Storage can be unavailable in private or locked-down browser contexts.
  }
}

/**
 * Strict origin normalization for the optional split-origin env vars: http(s) only, origin
 * only (no path/query/hash; a lone trailing slash is tolerated). Returns undefined when invalid.
 */
export function normalizeOrigin(raw: string | null | undefined): string | undefined {
  const candidate = raw?.trim()
  if (!candidate || !/^https?:\/\//i.test(candidate)) return undefined
  try {
    const parsed = new URL(candidate)
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return undefined
    if (parsed.username || parsed.password) return undefined
    if (parsed.pathname !== '/' || parsed.search || parsed.hash || /[?#]/.test(candidate)) {
      return undefined
    }
    return parsed.origin
  } catch {
    return undefined
  }
}

export interface CrossOriginConfig {
  currentOrigin: string
  sharedStaffLoginFlag: string | undefined
  /** Raw VITE_STAFF_SHARED_LOGIN_ORIGIN */
  staffOrigin: string | undefined
  /** Raw VITE_TAX_CLIENT_ORIGIN */
  clientOrigin: string | undefined
}

/** Reads the split-origin settings from the build env and the current window. */
export function readCrossOriginConfig(): CrossOriginConfig {
  return {
    currentOrigin: typeof window === 'undefined' ? '' : window.location.origin,
    sharedStaffLoginFlag: import.meta.env.VITE_STAFF_SHARED_LOGIN_ENABLED,
    staffOrigin: import.meta.env.VITE_STAFF_SHARED_LOGIN_ORIGIN,
    clientOrigin: import.meta.env.VITE_TAX_CLIENT_ORIGIN,
  }
}

function isStaffEntrancePath(pathname: string): boolean {
  const normalized = pathname.trim().toLowerCase()
  return normalized === '/staff' || normalized.startsWith('/staff/')
}

function isStaffSignInSubstepPath(pathname: string): boolean {
  const normalized = pathname.trim().toLowerCase().replace(/\/+$/, '')
  return isStaffEntrancePath(normalized) && normalized !== '/staff' && normalized !== '/staff/sign-in'
}

function resolveStaffEntranceReturnTo({
  pathname,
  search,
  hash,
  useStoredReturnTo = false,
}: {
  pathname: string
  search: string
  hash: string
  /** Queryless sign-in substeps (e.g. /staff/sign-in/factor-two) recover the saved destination. */
  useStoredReturnTo?: boolean
}): string {
  if (isStaffEntrancePath(pathname)) {
    const params = new URLSearchParams(search)
    const rawParam = params.get('return_to') ?? params.get('redirect_url')
    if (rawParam === null && useStoredReturnTo && isStaffSignInSubstepPath(pathname)) {
      return readSafeStaffReturnUrl()
    }
    return resolveSafeStaffReturnUrl(appendNonClerkHash(rawParam, hash))
  }
  return resolveSafeStaffReturnUrl(appendNonClerkHash(`${pathname}${search}`, hash))
}

export interface SplitOrigins {
  staffOrigin: string
  clientOrigin: string
}

/**
 * Split-origin mode needs BOTH origins valid and distinct. Anything partial or equal means
 * "split origins off" so every consumer behaves the same way (and flag-off stays unchanged).
 * When the page itself is served over https, a configured http: origin is rejected: Netlify
 * upgrades http to https, so an http: staff origin would never match window.location.origin
 * and the page would redirect to itself forever.
 */
export function resolveSplitOrigins(
  config: Pick<CrossOriginConfig, 'currentOrigin' | 'staffOrigin' | 'clientOrigin'>,
): SplitOrigins | null {
  const staffOrigin = normalizeOrigin(config.staffOrigin)
  const clientOrigin = normalizeOrigin(config.clientOrigin)
  if (!staffOrigin || !clientOrigin || staffOrigin === clientOrigin) return null
  if (
    config.currentOrigin.startsWith('https:') &&
    (staffOrigin.startsWith('http:') || clientOrigin.startsWith('http:'))
  ) {
    return null
  }
  return { staffOrigin, clientOrigin }
}

/** Origins Clerk may hand off to after sign-out; undefined (prop omitted) unless split origins are active. */
export function resolveAllowedRedirectOrigins(
  config: CrossOriginConfig = readCrossOriginConfig(),
): string[] | undefined {
  const split = resolveSplitOrigins(config)
  return split ? [split.staffOrigin, split.clientOrigin] : undefined
}

/** True for absolute http(s) URLs, which leave the current origin. */
export function isAbsoluteHttpUrl(url: string): boolean {
  return /^https?:\/\//i.test(url)
}

/**
 * Production isolates the two Clerk instances by host: shared staff routes (/staff/*, /admin/*)
 * run on the staff origin (Payroll Clerk) and everything else on the client origin (Tax Clerk).
 * Returns the absolute URL the browser must move to BEFORE any Clerk provider mounts, or null
 * to keep the current page. Always null unless BOTH VITE_STAFF_SHARED_LOGIN_ORIGIN and
 * VITE_TAX_CLIENT_ORIGIN are valid and distinct (same-origin dev/test and today's production).
 */
export function resolveCrossOriginRedirect({
  currentOrigin,
  pathname,
  search,
  hash,
  sharedStaffLoginFlag,
  staffOrigin: rawStaffOrigin,
  clientOrigin: rawClientOrigin,
}: CrossOriginConfig & { pathname: string; search: string; hash: string }): string | null {
  const split = resolveSplitOrigins({
    currentOrigin,
    staffOrigin: rawStaffOrigin,
    clientOrigin: rawClientOrigin,
  })
  if (!split) return null
  const { staffOrigin, clientOrigin } = split

  const onStaffOrigin = currentOrigin === staffOrigin

  if (isSharedStaffLoginFlagEnabled(sharedStaffLoginFlag)) {
    if (!onStaffOrigin && isSharedStaffPath(pathname)) {
      const safeReturnTo = resolveStaffEntranceReturnTo({ pathname, search, hash })
      return `${staffOrigin}${buildStaffSignInUrl(safeReturnTo)}`
    }
    if (onStaffOrigin && !isSharedStaffPath(pathname)) {
      if (pathname === '/') return `${staffOrigin}/staff/sign-in`
      return `${clientOrigin}${pathname}${search}${hash}`
    }
    return null
  }

  // Rollback: the staff host is no longer served; send everything back to the client host.
  if (onStaffOrigin) {
    if (isStaffEntrancePath(pathname)) {
      return `${clientOrigin}${resolveStaffEntranceReturnTo({ pathname, search, hash, useStoredReturnTo: true })}`
    }
    return `${clientOrigin}${pathname}${search}${hash}`
  }
  return null
}

/** Absolute client-host URL when running on the staff host; otherwise the relative path. */
export function resolveClientHomeUrl(
  path = '/',
  config: CrossOriginConfig = readCrossOriginConfig(),
): string {
  const split = resolveSplitOrigins(config)
  if (split && config.currentOrigin === split.staffOrigin) {
    return `${split.clientOrigin}${path}`
  }
  return path
}

export function resolveClientPortalUrl(config: CrossOriginConfig = readCrossOriginConfig()): string {
  return resolveClientHomeUrl('/portal', config)
}

/** Staff sign-in URL: absolute staff-host URL when the shared entrance lives on another host. */
export function resolveStaffSignInTargetUrl(
  rawReturnTo?: string | null,
  config: CrossOriginConfig = readCrossOriginConfig(),
): string {
  const relative = buildStaffSignInUrl(rawReturnTo)
  const split = resolveSplitOrigins(config)
  if (
    split &&
    isSharedStaffLoginFlagEnabled(config.sharedStaffLoginFlag) &&
    config.currentOrigin !== split.staffOrigin
  ) {
    return `${split.staffOrigin}${relative}`
  }
  return relative
}

export function resolveClerkRuntimeConfig({
  pathname,
  taxPublishableKey,
  payrollPublishableKey,
  sharedStaffLoginFlag,
}: {
  pathname: string
  taxPublishableKey: string | undefined
  payrollPublishableKey: string | undefined
  sharedStaffLoginFlag: string | undefined
}): ClerkRuntimeConfig {
  if (isSharedStaffLoginFlagEnabled(sharedStaffLoginFlag) && isSharedStaffPath(pathname)) {
    const trimmedPayrollKey = payrollPublishableKey?.trim()
    return {
      authEntrance: 'payroll_staff',
      publishableKey: trimmedPayrollKey || undefined,
      isClerkEnabled: isClerkConfigured(trimmedPayrollKey),
      afterSignOutUrl: '/staff/sign-in',
      signInUrl: '/staff/sign-in',
    }
  }

  const trimmedTaxKey = taxPublishableKey?.trim()
  return {
    authEntrance: 'legacy',
    publishableKey: trimmedTaxKey || undefined,
    isClerkEnabled: isClerkConfigured(trimmedTaxKey),
    afterSignOutUrl: '/',
  }
}
