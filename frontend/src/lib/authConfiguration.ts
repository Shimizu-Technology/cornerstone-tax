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
