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

export function isSharedStaffLoginEnabled(
  flag: string | undefined,
  payrollPublishableKey: string | undefined,
): boolean {
  return isSharedStaffLoginFlagEnabled(flag) && isClerkConfigured(payrollPublishableKey)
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

export function resolveSafeStaffReturnUrl(
  raw: string | null | undefined,
  fallback = '/admin',
): string {
  const candidate = raw?.trim()
  if (!candidate || !candidate.startsWith('/') || candidate.startsWith('//') || candidate.includes('\\')) {
    return fallback
  }

  try {
    const parsed = new URL(candidate, 'https://cornerstone.local')
    if (parsed.origin !== 'https://cornerstone.local') {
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
