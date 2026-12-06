import { render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const clerkMocks = vi.hoisted(() => ({
  signOut: vi.fn(),
}))

vi.mock('@clerk/clerk-react', () => ({
  useAuth: () => ({ getToken: async () => 'payroll-jwt-token', isLoaded: true, isSignedIn: true }),
  useUser: () => ({
    user: {
      id: 'user_payroll_staff_1',
      primaryEmailAddress: { emailAddress: 'staff@example.com' },
    },
  }),
  useClerk: () => ({ signOut: clerkMocks.signOut }),
  RedirectToSignIn: () => <div>Legacy Clerk Redirect</div>,
}))

import { AuthProvider } from '../../contexts/AuthContext'
import ClerkProtectedContent from './ClerkProtectedContent'
import { api } from '../../lib/api'

function jsonResponse(status: number, body: unknown): Response {
  return {
    ok: status >= 200 && status < 300,
    status,
    text: async () => JSON.stringify(body),
    json: async () => body,
    headers: new Headers(),
  } as unknown as Response
}

describe('Mid-session shared-auth revocation', () => {
  const fetchMock = vi.fn()

  beforeEach(() => {
    fetchMock.mockReset()
    clerkMocks.signOut.mockReset()
    vi.stubGlobal('fetch', fetchMock)
  })

  afterEach(() => {
    vi.unstubAllGlobals()
  })

  it('transitions immediately to AuthDenialScreen when a protected API call returns 403 tax_grant_revoked', async () => {
    let revoked = false
    let authMeCalls = 0

    fetchMock.mockImplementation(async (url: string) => {
      if (url.endsWith('/api/v1/auth/me')) {
        authMeCalls += 1
        if (revoked) {
          return jsonResponse(403, {
            code: 'tax_grant_revoked',
            error: 'Your Cornerstone Tax staff access grant has been revoked.',
          })
        }
        return jsonResponse(200, {
          user: {
            id: 1,
            email: 'staff@example.com',
            first_name: 'Alex',
            last_name: 'Staff',
            full_name: 'Alex Staff',
            role: 'admin',
            is_admin: true,
            is_staff: true,
            is_client: false,
            employment_status: 'active',
            client_id: null,
            created_at: '2026-01-01T00:00:00Z',
          },
        })
      }

      return jsonResponse(403, {
        code: 'tax_grant_revoked',
        error: 'Your Cornerstone Tax staff access grant has been revoked.',
      })
    })

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <AuthProvider isClerkEnabled authEntrance="payroll_staff">
          <ClerkProtectedContent requiredRole="staff">
            <div>Protected Admin Workspace</div>
          </ClerkProtectedContent>
        </AuthProvider>
      </MemoryRouter>,
    )

    expect(await screen.findByText('Protected Admin Workspace')).toBeInTheDocument()
    expect(authMeCalls).toBe(1)

    // Mid-session revocation hits a protected API endpoint
    revoked = true
    const result = await api.getServiceTypes()
    expect(result.status).toBe(403)
    expect(result.code).toBe('tax_grant_revoked')

    await waitFor(() => {
      expect(screen.getByText('Tax staff access unavailable')).toBeInTheDocument()
    })
    expect(screen.queryByText('Protected Admin Workspace')).not.toBeInTheDocument()
    expect(authMeCalls).toBe(2)
  })

  it('does not trigger refreshAuth for non-shared-auth 403 responses like admin_required', async () => {
    let authMeCalls = 0

    fetchMock.mockImplementation(async (url: string) => {
      if (url.endsWith('/api/v1/auth/me')) {
        authMeCalls += 1
        return jsonResponse(200, {
          user: {
            id: 2,
            email: 'employee@example.com',
            first_name: 'Pat',
            last_name: 'Employee',
            full_name: 'Pat Employee',
            role: 'employee',
            is_admin: false,
            is_staff: true,
            is_client: false,
            employment_status: 'active',
            client_id: null,
            created_at: '2026-01-01T00:00:00Z',
          },
        })
      }

      return jsonResponse(403, {
        code: 'admin_required',
        error: 'Admin access required',
      })
    })

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <AuthProvider isClerkEnabled authEntrance="payroll_staff">
          <ClerkProtectedContent requiredRole="staff">
            <div>Protected Staff Workspace</div>
          </ClerkProtectedContent>
        </AuthProvider>
      </MemoryRouter>,
    )

    expect(await screen.findByText('Protected Staff Workspace')).toBeInTheDocument()
    await api.getAdminUsers()

    expect(screen.getByText('Protected Staff Workspace')).toBeInTheDocument()
    expect(authMeCalls).toBe(1)
  })

  it('transitions immediately to AuthDenialScreen when a protected API call returns 403 shared_staff_login_disabled', async () => {
    let disabled = false
    let authMeCalls = 0

    fetchMock.mockImplementation(async (url: string) => {
      if (url.endsWith('/api/v1/auth/me')) {
        authMeCalls += 1
        if (disabled) {
          return jsonResponse(403, {
            code: 'shared_staff_login_disabled',
            error: 'Shared staff sign-in is currently disabled.',
          })
        }
        return jsonResponse(200, {
          user: {
            id: 3,
            email: 'staff@example.com',
            first_name: 'Alex',
            last_name: 'Staff',
            full_name: 'Alex Staff',
            role: 'admin',
            is_admin: true,
            is_staff: true,
            is_client: false,
            employment_status: 'active',
            client_id: null,
            created_at: '2026-01-01T00:00:00Z',
          },
        })
      }

      return jsonResponse(403, {
        code: 'shared_staff_login_disabled',
        error: 'Shared staff sign-in is currently disabled.',
      })
    })

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <AuthProvider isClerkEnabled authEntrance="payroll_staff">
          <ClerkProtectedContent requiredRole="staff">
            <div>Protected Admin Workspace</div>
          </ClerkProtectedContent>
        </AuthProvider>
      </MemoryRouter>,
    )

    expect(await screen.findByText('Protected Admin Workspace')).toBeInTheDocument()
    expect(authMeCalls).toBe(1)

    disabled = true
    const result = await api.getServiceTypes()
    expect(result.status).toBe(403)
    expect(result.code).toBe('shared_staff_login_disabled')

    await waitFor(() => {
      expect(screen.getByText('Shared staff sign-in is currently disabled.')).toBeInTheDocument()
    })
    expect(screen.queryByText('Protected Admin Workspace')).not.toBeInTheDocument()
    expect(authMeCalls).toBe(2)
  })

  it('transitions immediately to AuthDenialScreen with explicit guidance for staging_tester_required', async () => {
    let blocked = false
    let authMeCalls = 0

    fetchMock.mockImplementation(async (url: string) => {
      if (url.endsWith('/api/v1/auth/me')) {
        authMeCalls += 1
        if (blocked) {
          return jsonResponse(403, {
            code: 'staging_tester_required',
            error: 'Staging staff access is restricted to approved testers.',
          })
        }
        return jsonResponse(200, {
          user: {
            id: 4,
            email: 'staff@example.com',
            first_name: 'Alex',
            last_name: 'Staff',
            full_name: 'Alex Staff',
            role: 'employee',
            is_admin: false,
            is_staff: true,
            is_client: false,
            employment_status: 'active',
            client_id: null,
            created_at: '2026-01-01T00:00:00Z',
          },
        })
      }

      return jsonResponse(403, {
        code: 'staging_tester_required',
        error: 'Staging staff access is restricted to approved testers.',
      })
    })

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <AuthProvider isClerkEnabled authEntrance="payroll_staff">
          <ClerkProtectedContent requiredRole="staff">
            <div>Protected Staging Workspace</div>
          </ClerkProtectedContent>
        </AuthProvider>
      </MemoryRouter>,
    )

    expect(await screen.findByText('Protected Staging Workspace')).toBeInTheDocument()
    expect(authMeCalls).toBe(1)

    blocked = true
    const result = await api.getServiceTypes()
    expect(result.status).toBe(403)
    expect(result.code).toBe('staging_tester_required')

    await waitFor(() => {
      expect(screen.getByText('Staging access restricted')).toBeInTheDocument()
    })
    expect(screen.queryByText('Protected Staging Workspace')).not.toBeInTheDocument()
    expect(authMeCalls).toBe(2)
  })

  it('transitions immediately to AuthDenialScreen when a protected API call returns 403 tax_role_mismatch', async () => {
    let mismatched = false
    let authMeCalls = 0

    fetchMock.mockImplementation(async (url: string) => {
      if (url.endsWith('/api/v1/auth/me')) {
        authMeCalls += 1
        if (mismatched) {
          return jsonResponse(403, {
            code: 'tax_role_mismatch',
            error: 'Your Cornerstone Payroll staff grant role does not match your Cornerstone Tax role. Contact an administrator.',
          })
        }
        return jsonResponse(200, {
          user: {
            id: 5,
            email: 'staff@example.com',
            first_name: 'Alex',
            last_name: 'Staff',
            full_name: 'Alex Staff',
            role: 'employee',
            is_admin: false,
            is_staff: true,
            is_client: false,
            employment_status: 'active',
            client_id: null,
            created_at: '2026-01-01T00:00:00Z',
          },
        })
      }

      return jsonResponse(403, {
        code: 'tax_role_mismatch',
        error: 'Your Cornerstone Payroll staff grant role does not match your Cornerstone Tax role. Contact an administrator.',
      })
    })

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <AuthProvider isClerkEnabled authEntrance="payroll_staff">
          <ClerkProtectedContent requiredRole="staff">
            <div>Protected Role Workspace</div>
          </ClerkProtectedContent>
        </AuthProvider>
      </MemoryRouter>,
    )

    expect(await screen.findByText('Protected Role Workspace')).toBeInTheDocument()
    expect(authMeCalls).toBe(1)

    mismatched = true
    const result = await api.getServiceTypes()
    expect(result.status).toBe(403)
    expect(result.code).toBe('tax_role_mismatch')

    await waitFor(() => {
      expect(screen.getByText('Tax role mismatch')).toBeInTheDocument()
    })
    expect(screen.queryByText('Protected Role Workspace')).not.toBeInTheDocument()
    expect(authMeCalls).toBe(2)
  })

  it('transitions immediately to AuthDenialScreen when a protected API call returns 403 tax_staff_role_required', async () => {
    let demoted = false
    let authMeCalls = 0

    fetchMock.mockImplementation(async (url: string) => {
      if (url.endsWith('/api/v1/auth/me')) {
        authMeCalls += 1
        if (demoted) {
          return jsonResponse(403, {
            code: 'tax_staff_role_required',
            error: 'Shared staff access is only permitted for staff accounts.',
          })
        }
        return jsonResponse(200, {
          user: {
            id: 6,
            email: 'staff@example.com',
            first_name: 'Alex',
            last_name: 'Staff',
            full_name: 'Alex Staff',
            role: 'employee',
            is_admin: false,
            is_staff: true,
            is_client: false,
            employment_status: 'active',
            client_id: null,
            created_at: '2026-01-01T00:00:00Z',
          },
        })
      }

      return jsonResponse(403, {
        code: 'tax_staff_role_required',
        error: 'Shared staff access is only permitted for staff accounts.',
      })
    })

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <AuthProvider isClerkEnabled authEntrance="payroll_staff">
          <ClerkProtectedContent requiredRole="staff">
            <div>Protected Staff Role Workspace</div>
          </ClerkProtectedContent>
        </AuthProvider>
      </MemoryRouter>,
    )

    expect(await screen.findByText('Protected Staff Role Workspace')).toBeInTheDocument()
    expect(authMeCalls).toBe(1)

    demoted = true
    const result = await api.getServiceTypes()
    expect(result.status).toBe(403)
    expect(result.code).toBe('tax_staff_role_required')

    await waitFor(() => {
      expect(screen.getByText('Tax staff access unavailable')).toBeInTheDocument()
    })
    expect(screen.queryByText('Protected Staff Role Workspace')).not.toBeInTheDocument()
    expect(authMeCalls).toBe(2)
  })
})
