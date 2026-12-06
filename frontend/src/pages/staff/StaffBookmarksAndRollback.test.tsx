import { fireEvent, render, screen } from '@testing-library/react'
import { MemoryRouter, Route, Routes, useLocation } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const authMocks = vi.hoisted(() => ({
  isClerkEnabled: true,
  isLoaded: true,
  isSignedIn: false,
  isLoading: false,
  userRole: null as 'admin' | 'employee' | 'client' | null,
  isStaff: false,
  isClient: false,
  authEntrance: 'payroll_staff' as 'legacy' | 'payroll_staff',
  authErrorCode: null as string | null,
  authErrorMessage: null as string | null,
  signOut: vi.fn(),
  refreshAuth: vi.fn(),
}))

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({ isLoaded: authMocks.isLoaded, isSignedIn: authMocks.isSignedIn }),
  useUser: () => ({ user: { primaryEmailAddress: { emailAddress: 'worker@example.com' } } }),
  useClerk: () => ({ signOut: authMocks.signOut }),
  RedirectToSignIn: () => <div data-testid="legacy-clerk-redirect">Legacy Clerk Redirect</div>,
  SignIn: ({
    path,
    fallbackRedirectUrl,
    forceRedirectUrl,
  }: {
    path?: string
    fallbackRedirectUrl?: string
    forceRedirectUrl?: string
  }) => (
    <div
      data-testid="payroll-clerk-signin"
      data-path={path}
      data-fallback={fallbackRedirectUrl}
      data-force={forceRedirectUrl}
    />
  ),
}))

vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({
    isClerkEnabled: authMocks.isClerkEnabled,
    isSignedIn: authMocks.isSignedIn,
    isLoading: authMocks.isLoading,
    userRole: authMocks.userRole,
    isStaff: authMocks.isStaff,
    isClient: authMocks.isClient,
    authEntrance: authMocks.authEntrance,
    authErrorCode: authMocks.authErrorCode,
    authErrorMessage: authMocks.authErrorMessage,
    refreshAuth: authMocks.refreshAuth,
  }),
}))

import ClerkProtectedContent from '../../components/auth/ClerkProtectedContent'
import StaffEntryRedirect from '../../components/auth/StaffEntryRedirect'
import StaffSignIn from './StaffSignIn'
import {
  clearSafeStaffReturnUrl,
  readSafeStaffReturnUrl,
  resolveClerkRuntimeConfig,
  saveSafeStaffReturnUrl,
} from '../../lib/authConfiguration'

function LocationProbe({ label }: { label: string }) {
  const location = useLocation()
  return (
    <div>
      <div>{label}</div>
      <div data-testid="location-full">{`${location.pathname}${location.search}${location.hash}`}</div>
      <div data-testid="location-pathname">{location.pathname}</div>
      <div data-testid="location-search">{location.search}</div>
      <div data-testid="location-hash">{location.hash}</div>
    </div>
  )
}

function renderStaffRoutes(initialEntry: string) {
  return render(
    <MemoryRouter initialEntries={[initialEntry]}>
      <Routes>
        <Route path="/staff" element={<StaffEntryRedirect />} />
        <Route path="/staff/sign-in/*" element={<StaffSignIn />} />
        <Route path="/staff/*" element={<StaffEntryRedirect />} />
        <Route
          path="/admin"
          element={
            <ClerkProtectedContent requiredRole="staff">
              <LocationProbe label="Admin Dashboard" />
            </ClerkProtectedContent>
          }
        />
        <Route
          path="/admin/time"
          element={
            <ClerkProtectedContent requiredRole="staff">
              <LocationProbe label="Admin Time Tracking" />
            </ClerkProtectedContent>
          }
        />
        <Route
          path="/admin/returns/:id"
          element={
            <ClerkProtectedContent requiredRole="staff">
              <LocationProbe label="Admin Return Detail" />
            </ClerkProtectedContent>
          }
        />
        <Route
          path="/portal/returns"
          element={
            <ClerkProtectedContent requiredRole="client">
              <LocationProbe label="Client Portal Returns" />
            </ClerkProtectedContent>
          }
        />
      </Routes>
    </MemoryRouter>,
  )
}

describe('Staff bookmarks, safe return_to, legacy fence, and rollback behavior', () => {
  beforeEach(() => {
    clearSafeStaffReturnUrl()
    authMocks.isClerkEnabled = true
    authMocks.isLoaded = true
    authMocks.isSignedIn = false
    authMocks.isLoading = false
    authMocks.userRole = null
    authMocks.isStaff = false
    authMocks.isClient = false
    authMocks.authEntrance = 'payroll_staff'
    authMocks.authErrorCode = null
    authMocks.authErrorMessage = null
    authMocks.signOut.mockReset()
    authMocks.refreshAuth.mockReset()
    vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'true')
  })

  afterEach(() => {
    clearSafeStaffReturnUrl()
    vi.unstubAllEnvs()
    vi.restoreAllMocks()
  })

  describe('when VITE_STAFF_SHARED_LOGIN_ENABLED=true', () => {
    it('routes bookmarked /admin/time?date=2026-12-06#active while unauthenticated to /staff/sign-in with exact return_to', () => {
      renderStaffRoutes('/admin/time?date=2026-12-06#active')

      const signIn = screen.getByTestId('payroll-clerk-signin')
      expect(signIn).toHaveAttribute('data-path', '/staff/sign-in')
      expect(signIn).toHaveAttribute('data-fallback', '/admin/time?date=2026-12-06#active')
      expect(signIn).toHaveAttribute('data-force', '/admin/time?date=2026-12-06#active')
    })

    it('routes bookmarked /admin/returns/42 while unauthenticated to /staff/sign-in with exact return_to', () => {
      renderStaffRoutes('/admin/returns/42')

      const signIn = screen.getByTestId('payroll-clerk-signin')
      expect(signIn).toHaveAttribute('data-fallback', '/admin/returns/42')
      expect(signIn).toHaveAttribute('data-force', '/admin/returns/42')
    })

    it('preserves bookmarked /admin/* return_to when a legacy Tax session hits 403 legacy_staff_auth_fenced', () => {
      authMocks.authEntrance = 'legacy'
      authMocks.isSignedIn = true
      authMocks.userRole = null
      authMocks.authErrorCode = 'legacy_staff_auth_fenced'

      renderStaffRoutes('/admin/time?date=2026-12-06#active')

      expect(screen.getByText('Staff sign-in has moved')).toBeInTheDocument()
      const staffSignInLink = screen.getByRole('link', { name: 'Go to Staff Sign-In' })
      expect(staffSignInLink).toHaveAttribute(
        'href',
        '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      )

      fireEvent.click(screen.getByRole('button', { name: 'Sign Out' }))
      expect(authMocks.signOut).toHaveBeenCalledWith({
        redirectUrl: '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      })
    })

    it('preserves exact return_to (pathname + search + hash) through Clerk MFA substep /staff/sign-in/factor-two and navigates there after sign-in', () => {
      // Step 1: User lands on /staff/sign-in?return_to=... from their bookmark
      const firstRender = renderStaffRoutes(
        '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      )
      expect(screen.getByTestId('payroll-clerk-signin')).toHaveAttribute(
        'data-force',
        '/admin/time?date=2026-12-06#active',
      )
      firstRender.unmount()

      // Step 2: Clerk advances to /staff/sign-in/factor-two (dropping query params) during MFA
      const mfaRender = renderStaffRoutes('/staff/sign-in/factor-two')
      expect(screen.getByTestId('payroll-clerk-signin')).toHaveAttribute(
        'data-force',
        '/admin/time?date=2026-12-06#active',
      )
      mfaRender.unmount()

      // Step 3: User completes MFA and becomes signed in as staff -> navigates to exact validated destination
      authMocks.isSignedIn = true
      authMocks.isStaff = true
      authMocks.userRole = 'employee'

      renderStaffRoutes('/staff/sign-in/factor-two')
      expect(screen.getByText('Admin Time Tracking')).toBeInTheDocument()
      expect(screen.getByTestId('location-pathname')).toHaveTextContent('/admin/time')
      expect(screen.getByTestId('location-search')).toHaveTextContent('?date=2026-12-06')
      expect(screen.getByTestId('location-hash')).toHaveTextContent('#active')
    })

    it.each([
      '//evil.com/admin',
      'https://evil.com/admin',
      '/portal/returns',
      '/admin/../portal',
      '/admin/%2e%2e/portal',
      '/staff/sign-in',
      'javascript:alert(1)',
    ])('rejects unsafe return_to %s and falls back cleanly to /admin', (unsafeReturnTo) => {
      renderStaffRoutes(`/staff/sign-in?return_to=${encodeURIComponent(unsafeReturnTo)}`)

      const signIn = screen.getByTestId('payroll-clerk-signin')
      expect(signIn).toHaveAttribute('data-fallback', '/admin')
      expect(signIn).toHaveAttribute('data-force', '/admin')
    })

    it('redirects /staff?return_to=... to /staff/sign-in?return_to=... preserving validated deep links', () => {
      renderStaffRoutes('/staff?return_to=%2Fadmin%2Freturns%2F42')

      const signIn = screen.getByTestId('payroll-clerk-signin')
      expect(signIn).toHaveAttribute('data-force', '/admin/returns/42')
    })

    it('clears stale stored return_to on a fresh /staff/sign-in visit without query params', () => {
      const first = renderStaffRoutes(
        '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      )
      expect(screen.getByTestId('payroll-clerk-signin')).toHaveAttribute(
        'data-force',
        '/admin/time?date=2026-12-06#active',
      )
      first.unmount()

      renderStaffRoutes('/staff/sign-in')
      expect(screen.getByTestId('payroll-clerk-signin')).toHaveAttribute('data-force', '/admin')
    })

    it('skips Clerk-internal #__clerk hashes when forwarding location.hash into return_to', () => {
      const signInView = renderStaffRoutes(
        '/staff/sign-in?return_to=%2Fadmin%2Ftime#__clerk_status=verified',
      )
      expect(screen.getByTestId('payroll-clerk-signin')).toHaveAttribute('data-force', '/admin/time')
      signInView.unmount()

      const entryView = renderStaffRoutes('/staff?return_to=%2Fadmin%2Ftime#__clerk_handshake=abc')
      expect(screen.getByTestId('payroll-clerk-signin')).toHaveAttribute('data-force', '/admin/time')
      entryView.unmount()

      renderStaffRoutes('/staff?return_to=%2Fadmin%2Ftime#active')
      expect(screen.getByTestId('payroll-clerk-signin')).toHaveAttribute(
        'data-force',
        '/admin/time#active',
      )
    })

    it('shows non-retryable guidance for shared_staff_login_disabled and clears stored return_to on sign-out', () => {
      saveSafeStaffReturnUrl('/admin/time?date=2026-12-06#active')
      authMocks.authEntrance = 'payroll_staff'
      authMocks.isSignedIn = true
      authMocks.userRole = null
      authMocks.authErrorCode = 'shared_staff_login_disabled'
      authMocks.authErrorMessage = 'Shared staff sign-in is currently disabled.'

      renderStaffRoutes('/admin/time?date=2026-12-06#active')

      expect(screen.getByText('Shared staff sign-in unavailable')).toBeInTheDocument()
      expect(screen.getByText('Shared staff sign-in is currently disabled.')).toBeInTheDocument()
      expect(screen.queryByRole('button', { name: 'Try Again' })).not.toBeInTheDocument()

      fireEvent.click(screen.getByRole('button', { name: 'Sign Out' }))
      expect(readSafeStaffReturnUrl()).toBe('/admin')
      expect(authMocks.signOut).toHaveBeenCalledWith({
        redirectUrl: '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      })
    })

    it('never falls back to legacy Clerk RedirectToSignIn when an unauthenticated legacy entrance hits /admin/* while shared login is enabled', () => {
      authMocks.authEntrance = 'legacy'
      authMocks.isSignedIn = false

      renderStaffRoutes('/admin/time?date=2026-12-06#active')

      expect(screen.queryByTestId('legacy-clerk-redirect')).not.toBeInTheDocument()
      const link = screen.getByRole('link', { name: 'Go to Staff Sign-In' })
      expect(link).toHaveAttribute(
        'href',
        '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      )
    })
  })

  describe('when VITE_STAFF_SHARED_LOGIN_ENABLED=false (staff-only rollback)', () => {
    beforeEach(() => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'false')
      authMocks.authEntrance = 'legacy'
    })

    it('routes /staff and /staff/sign-in?return_to=/admin/time cleanly to legacy /admin routes without redirect loops', () => {
      authMocks.isSignedIn = true
      authMocks.isStaff = true
      authMocks.userRole = 'employee'

      const staffRoot = renderStaffRoutes('/staff')
      expect(screen.getByText('Admin Dashboard')).toBeInTheDocument()
      expect(screen.getByTestId('location-full')).toHaveTextContent('/admin')
      staffRoot.unmount()

      const staffBookmark = renderStaffRoutes(
        '/staff/sign-in?return_to=%2Fadmin%2Ftime%3Fdate%3D2026-12-06%23active',
      )
      expect(screen.getByText('Admin Time Tracking')).toBeInTheDocument()
      expect(screen.getByTestId('location-full')).toHaveTextContent(
        '/admin/time?date=2026-12-06#active',
      )
      staffBookmark.unmount()

      const mfaBookmark = renderStaffRoutes('/staff/sign-in/factor-two')
      expect(screen.getByText('Admin Dashboard')).toBeInTheDocument()
      expect(screen.getByTestId('location-full')).toHaveTextContent('/admin')
      mfaBookmark.unmount()

      // Unsafe return_to during rollback still falls back cleanly to /admin
      renderStaffRoutes('/staff/sign-in?return_to=//evil.com')
      expect(screen.getByText('Admin Dashboard')).toBeInTheDocument()
      expect(screen.getByTestId('location-full')).toHaveTextContent('/admin')
    })

    it('hands unauthenticated /staff/sign-in?return_to=/admin/time to legacy Clerk sign-in without looping', () => {
      authMocks.isSignedIn = false
      authMocks.isStaff = false

      renderStaffRoutes('/staff/sign-in?return_to=%2Fadmin%2Ftime')
      expect(screen.getByTestId('legacy-clerk-redirect')).toBeInTheDocument()
    })

    it('keeps active client portal sessions on the legacy Tax Clerk runtime across rollout and rollback', () => {
      const taxKey = 'pk_live_dGF4LmNvcm5lcnN0b25lLmV4YW1wbGUk'
      const payrollKey = 'pk_live_cGF5cm9sbC5jb3JuZXJzdG9uZS5leGFtcGxlJA'

      for (const flag of ['true', 'false']) {
        const config = resolveClerkRuntimeConfig({
          pathname: '/portal/returns',
          taxPublishableKey: taxKey,
          payrollPublishableKey: payrollKey,
          sharedStaffLoginFlag: flag,
        })
        expect(config.authEntrance).toBe('legacy')
        expect(config.publishableKey).toBe(taxKey)
      }

      authMocks.isSignedIn = true
      authMocks.userRole = 'client'
      authMocks.isClient = true
      authMocks.isStaff = false

      renderStaffRoutes('/portal/returns')
      expect(screen.getByText('Client Portal Returns')).toBeInTheDocument()
    })
  })

  describe('split staff/client origins', () => {
    const staffOrigin = 'https://tax.shimizu-technology.com'
    const clientOrigin = 'https://cornerstone-accounting.tax'

    it('links "Client Portal" and "Return to Home" back to the client origin on the staff origin', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', window.location.origin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', clientOrigin)

      renderStaffRoutes('/staff/sign-in')

      expect(screen.getByRole('link', { name: 'Client Portal' })).toHaveAttribute(
        'href',
        `${clientOrigin}/portal`,
      )
    })

    it('links "Return to Home" back to the client origin when staff sign-in is not configured', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', window.location.origin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', clientOrigin)
      authMocks.isClerkEnabled = false

      renderStaffRoutes('/staff/sign-in')

      expect(screen.getByRole('link', { name: 'Return to Home' })).toHaveAttribute('href', `${clientOrigin}/`)
    })

    it('keeps the "Client Portal" link relative when the split origins are unset', () => {
      renderStaffRoutes('/staff/sign-in')

      expect(screen.getByRole('link', { name: 'Client Portal' })).toHaveAttribute('href', '/portal')
    })

    it('keeps the "Client Portal" link relative when the staff origin equals the client origin', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', window.location.origin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', window.location.origin)

      renderStaffRoutes('/staff/sign-in')

      expect(screen.getByRole('link', { name: 'Client Portal' })).toHaveAttribute('href', '/portal')
    })

    it('does not change the rollback fallback: flag off still sends /staff/sign-in to /admin in-app', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'false')
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', staffOrigin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', clientOrigin)
      authMocks.authEntrance = 'legacy'
      authMocks.isSignedIn = true
      authMocks.isStaff = true
      authMocks.userRole = 'employee'

      renderStaffRoutes('/staff/sign-in?return_to=%2Fadmin%2Ftime')

      expect(screen.getByText('Admin Time Tracking')).toBeInTheDocument()
      expect(screen.getByTestId('location-full')).toHaveTextContent('/admin/time')
    })
  })
})

