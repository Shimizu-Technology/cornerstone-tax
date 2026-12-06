import { render, screen } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const authMocks = vi.hoisted(() => ({
  isLoaded: true,
  isSignedIn: true,
  userRole: null as 'admin' | 'employee' | 'client' | null,
  isLoading: false,
  isStaff: false,
  authErrorCode: null as string | null,
  authErrorMessage: null as string | null,
  authEntrance: 'payroll_staff' as 'legacy' | 'payroll_staff',
  signOut: vi.fn(),
  refreshAuth: vi.fn(),
}))

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({ isLoaded: authMocks.isLoaded, isSignedIn: authMocks.isSignedIn }),
  useUser: () => ({ user: { primaryEmailAddress: { emailAddress: 'alex@example.com' } } }),
  useClerk: () => ({ signOut: authMocks.signOut }),
  RedirectToSignIn: () => <div>Legacy Clerk Redirect</div>,
}))

vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => ({
    userRole: authMocks.userRole,
    isLoading: authMocks.isLoading,
    isStaff: authMocks.isStaff,
    authErrorCode: authMocks.authErrorCode,
    authErrorMessage: authMocks.authErrorMessage,
    authEntrance: authMocks.authEntrance,
    refreshAuth: authMocks.refreshAuth,
  }),
}))

import ClerkProtectedContent from './ClerkProtectedContent'

describe('ClerkProtectedContent', () => {
  beforeEach(() => {
    authMocks.isLoaded = true
    authMocks.isSignedIn = true
    authMocks.userRole = null
    authMocks.isLoading = false
    authMocks.isStaff = false
    authMocks.authErrorCode = null
    authMocks.authErrorMessage = null
    authMocks.authEntrance = 'payroll_staff'
  })

  it.each([
    ['mfa_enrollment_required', 'Two-factor authentication setup required'],
    ['mfa_required', 'Multi-factor verification required'],
    ['legacy_staff_auth_fenced', 'Staff sign-in has moved'],
    ['tax_grant_revoked', 'Tax staff access unavailable'],
  ])('surfaces actionable UI for denial code %s', (code, expectedHeading) => {
    authMocks.authErrorCode = code

    render(
      <MemoryRouter>
        <ClerkProtectedContent requiredRole="staff">
          <div>Protected Admin</div>
        </ClerkProtectedContent>
      </MemoryRouter>,
    )

    expect(screen.getByText(expectedHeading)).toBeInTheDocument()
    expect(screen.queryByText('Protected Admin')).not.toBeInTheDocument()
  })

  it('redirects unauthenticated payroll_staff sessions to /staff/sign-in', () => {
    authMocks.isSignedIn = false
    authMocks.authEntrance = 'payroll_staff'

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <Routes>
          <Route
            path="/admin"
            element={
              <ClerkProtectedContent requiredRole="staff">
                <div>Protected Admin</div>
              </ClerkProtectedContent>
            }
          />
          <Route path="/staff/sign-in" element={<div>Staff Sign-In Page</div>} />
        </Routes>
      </MemoryRouter>,
    )

    expect(screen.getByText('Staff Sign-In Page')).toBeInTheDocument()
  })
})
