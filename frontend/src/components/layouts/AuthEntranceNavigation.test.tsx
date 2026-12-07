import { fireEvent, render, screen } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const authMocks = vi.hoisted(() => ({
  isClerkEnabled: true,
  isClient: false,
  isLoading: false,
  isSignedIn: true,
  isStaff: true,
  authEntrance: 'legacy' as 'legacy' | 'payroll_staff',
  authErrorCode: null as string | null,
  authErrorMessage: null as string | null,
  refreshAuth: vi.fn(),
}))

vi.mock('@clerk/clerk-react', () => ({
  SignedIn: ({ children }: { children: React.ReactNode }) => <>{children}</>,
  SignedOut: () => null,
  SignInButton: ({ children }: { children: React.ReactNode }) => <>{children}</>,
  UserButton: ({ afterSignOutUrl }: { afterSignOutUrl?: string }) => (
    <div data-testid="user-button" data-after-sign-out={afterSignOutUrl} />
  ),
  SignIn: ({ fallbackRedirectUrl, forceRedirectUrl }: { fallbackRedirectUrl?: string; forceRedirectUrl?: string }) => (
    <div data-testid="clerk-signin" data-fallback={fallbackRedirectUrl} data-force={forceRedirectUrl} />
  ),
}))

vi.mock('../../contexts/AuthContext', () => ({
  useAuthContext: () => authMocks,
}))

vi.mock('../../lib/api', () => ({
  api: {
    getCurrentUser: vi.fn().mockResolvedValue({ data: { user: { is_admin: true } } }),
  },
}))

class MockIntersectionObserver {
  observe() {}
  unobserve() {}
  disconnect() {}
}

vi.stubGlobal('IntersectionObserver', MockIntersectionObserver)

import Header from './Header'
import AdminLayout from './AdminLayout'
import StaffSignIn from '../../pages/staff/StaffSignIn'

describe('Cross-entrance navigation boundaries and StaffSignIn return flow', () => {
  beforeEach(() => {
    authMocks.isClerkEnabled = true
    authMocks.isClient = false
    authMocks.isLoading = false
    authMocks.isSignedIn = true
    authMocks.isStaff = true
    authMocks.authEntrance = 'legacy'
    vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'true')
  })

  afterEach(() => {
    vi.unstubAllEnvs()
  })

  it('uses full-document navigation for Header -> /admin (desktop & mobile) when shared staff login is enabled', () => {
    render(
      <MemoryRouter initialEntries={['/']}>
        <Routes>
          <Route path="/" element={<Header />} />
          <Route path="/admin" element={<div>SPA Admin Route</div>} />
        </Routes>
      </MemoryRouter>,
    )

    // Desktop Dashboard link should be a plain anchor that does NOT trigger SPA navigation
    const desktopLink = screen.getByRole('link', { name: 'Dashboard' })
    expect(desktopLink).toHaveAttribute('href', '/admin')
    fireEvent.click(desktopLink)
    expect(screen.queryByText('SPA Admin Route')).not.toBeInTheDocument()

    // Open mobile menu and verify mobile Dashboard link also avoids SPA routing
    fireEvent.click(screen.getByRole('button', { name: 'Toggle menu' }))
    const dashboardLinks = screen.getAllByRole('link', { name: 'Dashboard' })
    expect(dashboardLinks).toHaveLength(2)
    fireEvent.click(dashboardLinks[1])
    expect(screen.queryByText('SPA Admin Route')).not.toBeInTheDocument()
  })

  it('keeps Header -> /portal as SPA navigation for clients', () => {
    authMocks.isClient = true

    render(
      <MemoryRouter initialEntries={['/']}>
        <Routes>
          <Route path="/" element={<Header />} />
          <Route path="/portal" element={<div>SPA Portal Route</div>} />
        </Routes>
      </MemoryRouter>,
    )

    fireEvent.click(screen.getByRole('link', { name: 'My Portal' }))
    expect(screen.getByText('SPA Portal Route')).toBeInTheDocument()
  })

  it('uses full-document navigation for AdminLayout -> / when on payroll_staff entrance while keeping /admin/* SPA', async () => {
    authMocks.authEntrance = 'payroll_staff'

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <Routes>
          <Route path="/" element={<div>SPA Public Home</div>} />
          <Route path="/admin" element={<AdminLayout />}>
            <Route index element={<div>Admin Index</div>} />
            <Route path="clients" element={<div>SPA Admin Clients</div>} />
          </Route>
        </Routes>
      </MemoryRouter>,
    )

    const backLinks = screen.getAllByRole('link', { name: 'Back to Website' })
    expect(backLinks.length).toBeGreaterThanOrEqual(2)
    for (const link of backLinks) {
      expect(link).toHaveAttribute('href', '/')
      fireEvent.click(link)
      expect(screen.queryByText('SPA Public Home')).not.toBeInTheDocument()
    }

    // UserButton redirects to /staff/sign-in on payroll_staff entrance
    expect(screen.getByTestId('user-button')).toHaveAttribute('data-after-sign-out', '/staff/sign-in')

    // In-entrance navigation within /admin stays smooth SPA
    const clientsLinks = await screen.findAllByRole('link', { name: 'Clients' })
    fireEvent.click(clientsLinks[0])
    expect(screen.getByText('SPA Admin Clients')).toBeInTheDocument()
  })

  describe('AdminLayout exit links on split staff/client origins', () => {
    const clientOrigin = 'https://cornerstone-accounting.tax'

    function renderAdminLayout() {
      authMocks.authEntrance = 'payroll_staff'
      return render(
        <MemoryRouter initialEntries={['/admin']}>
          <Routes>
            <Route path="/admin" element={<AdminLayout />}>
              <Route index element={<div>Admin Index</div>} />
            </Route>
          </Routes>
        </MemoryRouter>,
      )
    }

    it('sends every "Back to Website" and logo exit link straight to the client origin from the staff origin', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', window.location.origin)
      vi.stubEnv('VITE_TAX_CLIENT_ORIGIN', clientOrigin)

      const { container } = renderAdminLayout()

      const backLinks = screen.getAllByRole('link', { name: 'Back to Website' })
      expect(backLinks.length).toBeGreaterThanOrEqual(2)
      for (const link of backLinks) {
        expect(link).toHaveAttribute('href', `${clientOrigin}/`)
      }
      // Logo link plus the mobile "Back to Website" variants: none may still bounce through "/".
      expect(container.querySelectorAll('a[href="/"]')).toHaveLength(0)
      expect(container.querySelectorAll(`a[href="${clientOrigin}/"]`).length).toBeGreaterThanOrEqual(3)
    })

    it('keeps the exit links on "/" when the split origins are unset', () => {
      const { container } = renderAdminLayout()

      for (const link of screen.getAllByRole('link', { name: 'Back to Website' })) {
        expect(link).toHaveAttribute('href', '/')
      }
      expect(container.querySelectorAll(`a[href^="http"]`)).toHaveLength(0)
    })

    it('keeps the exit links on "/" when the split-origin flag setup is partial', () => {
      vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ORIGIN', window.location.origin)

      renderAdminLayout()

      for (const link of screen.getAllByRole('link', { name: 'Back to Website' })) {
        expect(link).toHaveAttribute('href', '/')
      }
    })
  })

  it('sets AdminLayout UserButton afterSignOutUrl to / on legacy entrance', () => {
    authMocks.authEntrance = 'legacy'

    render(
      <MemoryRouter initialEntries={['/admin']}>
        <Routes>
          <Route path="/admin" element={<AdminLayout />}>
            <Route index element={<div>Admin Index</div>} />
          </Route>
        </Routes>
      </MemoryRouter>,
    )

    expect(screen.getByTestId('user-button')).toHaveAttribute('data-after-sign-out', '/')
  })

  it('redirects signed-in staff from /staff/sign-in back to validated deep-link destination', () => {
    authMocks.authEntrance = 'payroll_staff'
    authMocks.isSignedIn = true
    authMocks.isStaff = true

    render(
      <MemoryRouter initialEntries={['/staff/sign-in?return_to=%2Fadmin%2Freturns%2F123%3Ftab%3Ddocuments%23files']}>
        <Routes>
          <Route path="/staff/sign-in" element={<StaffSignIn />} />
          <Route path="/admin/returns/:id" element={<div>Target Return Detail</div>} />
        </Routes>
      </MemoryRouter>,
    )

    expect(screen.getByText('Target Return Detail')).toBeInTheDocument()
  })
})
