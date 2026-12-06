import { describe, expect, it } from 'vitest'

import {
  crossesAuthEntrance,
  isClerkConfigured,
  isProductionAuthUnavailable,
  isSharedStaffPath,
  resolveClerkRuntimeConfig,
  resolveSafeStaffReturnUrl,
} from './authConfiguration'

describe('authentication deployment configuration', () => {
  it.each([
    undefined,
    '',
    '   ',
    'YOUR_PUBLISHABLE_KEY',
    'pk_live_...',
    'pk_test_xxxxx',
    'pk_test_abc123',
  ])(
    'treats %p as an unconfigured Clerk key',
    (publishableKey) => {
      expect(isClerkConfigured(publishableKey)).toBe(false)
    },
  )

  it('accepts a configured Clerk publishable key', () => {
    expect(isClerkConfigured('pk_live_Y29ybmVyc3RvbmUuZXhhbXBsZSQ')).toBe(true)
  })

  it('fails closed when production is missing Clerk', () => {
    expect(isProductionAuthUnavailable({ isClerkEnabled: false, isProduction: true })).toBe(true)
  })

  it('retains the local development bypass only outside production', () => {
    expect(isProductionAuthUnavailable({ isClerkEnabled: false, isProduction: false })).toBe(false)
  })

  it('does not block a production deployment with Clerk configured', () => {
    expect(isProductionAuthUnavailable({ isClerkEnabled: true, isProduction: true })).toBe(false)
  })

  describe('shared Payroll staff entrance issuer selection', () => {
    const taxKey = 'pk_live_dGF4LmNvcm5lcnN0b25lLmV4YW1wbGUk'
    const payrollKey = 'pk_live_cGF5cm9sbC5jb3JuZXJzdG9uZS5leGFtcGxlJA'

    it('matches only /staff and /admin path boundaries case-insensitively', () => {
      expect(isSharedStaffPath('/staff')).toBe(true)
      expect(isSharedStaffPath('/staff/sign-in')).toBe(true)
      expect(isSharedStaffPath('/admin')).toBe(true)
      expect(isSharedStaffPath('/admin/users')).toBe(true)
      expect(isSharedStaffPath('/ADMIN')).toBe(true)
      expect(isSharedStaffPath('/ADMIN/returns/123')).toBe(true)
      expect(isSharedStaffPath('/STAFF')).toBe(true)
      expect(isSharedStaffPath('/STAFF/sign-in')).toBe(true)

      expect(isSharedStaffPath('/')).toBe(false)
      expect(isSharedStaffPath('/portal')).toBe(false)
      expect(isSharedStaffPath('/portal/returns')).toBe(false)
      expect(isSharedStaffPath('/staffing')).toBe(false)
      expect(isSharedStaffPath('/administrator')).toBe(false)
    })

    it('validates safe staff return URLs and falls back to /admin for invalid or external URLs', () => {
      expect(resolveSafeStaffReturnUrl('/admin/returns/123?tab=documents#files')).toBe(
        '/admin/returns/123?tab=documents#files',
      )
      expect(resolveSafeStaffReturnUrl('/ADMIN/clients?search=doe')).toBe('/ADMIN/clients?search=doe')
      expect(resolveSafeStaffReturnUrl(null)).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('https://evil.example.com/admin')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('//evil.example.com/admin')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/\\evil.com')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/\t/evil.com')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/admin/../portal')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/portal/returns')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('/staff/sign-in')).toBe('/admin')
      expect(resolveSafeStaffReturnUrl('javascript:alert(1)')).toBe('/admin')
    })

    it('detects cross-entrance navigation only when shared staff login is enabled', () => {
      expect(
        crossesAuthEntrance({
          fromPathname: '/',
          toPathname: '/admin',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(true)
      expect(
        crossesAuthEntrance({
          fromPathname: '/admin/clients',
          toPathname: '/',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(true)
      expect(
        crossesAuthEntrance({
          fromPathname: '/',
          toPathname: '/portal',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(false)
      expect(
        crossesAuthEntrance({
          fromPathname: '/admin',
          toPathname: '/admin/users',
          sharedStaffLoginFlag: 'true',
        }),
      ).toBe(false)
      expect(
        crossesAuthEntrance({
          fromPathname: '/',
          toPathname: '/admin',
          sharedStaffLoginFlag: 'false',
        }),
      ).toBe(false)
    })

    it('keeps all routes on the legacy Tax Clerk key when the feature flag is off', () => {
      const config = resolveClerkRuntimeConfig({
        pathname: '/admin',
        taxPublishableKey: taxKey,
        payrollPublishableKey: payrollKey,
        sharedStaffLoginFlag: undefined,
      })

      expect(config.authEntrance).toBe('legacy')
      expect(config.publishableKey).toBe(taxKey)
      expect(config.isClerkEnabled).toBe(true)
      expect(config.afterSignOutUrl).toBe('/')
    })

    it('uses the Payroll Clerk key for /staff and /admin when enabled', () => {
      for (const pathname of ['/staff', '/staff/sign-in', '/admin', '/admin/clients']) {
        const config = resolveClerkRuntimeConfig({
          pathname,
          taxPublishableKey: taxKey,
          payrollPublishableKey: payrollKey,
          sharedStaffLoginFlag: 'true',
        })

        expect(config.authEntrance).toBe('payroll_staff')
        expect(config.publishableKey).toBe(payrollKey)
        expect(config.isClerkEnabled).toBe(true)
        expect(config.afterSignOutUrl).toBe('/staff/sign-in')
        expect(config.signInUrl).toBe('/staff/sign-in')
      }
    })

    it('keeps public and /portal routes strictly on the Tax Clerk key when enabled', () => {
      for (const pathname of ['/', '/contact', '/portal', '/portal/documents']) {
        const config = resolveClerkRuntimeConfig({
          pathname,
          taxPublishableKey: taxKey,
          payrollPublishableKey: payrollKey,
          sharedStaffLoginFlag: 'true',
        })

        expect(config.authEntrance).toBe('legacy')
        expect(config.publishableKey).toBe(taxKey)
        expect(config.isClerkEnabled).toBe(true)
        expect(config.afterSignOutUrl).toBe('/')
      }
    })

    it('fails closed on /staff and /admin if Payroll key is missing when enabled', () => {
      const config = resolveClerkRuntimeConfig({
        pathname: '/staff/sign-in',
        taxPublishableKey: taxKey,
        payrollPublishableKey: undefined,
        sharedStaffLoginFlag: 'true',
      })

      expect(config.authEntrance).toBe('payroll_staff')
      expect(config.publishableKey).toBeUndefined()
      expect(config.isClerkEnabled).toBe(false)
    })
  })
})
