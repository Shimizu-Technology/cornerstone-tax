import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Users from './Users'

const apiMocks = vi.hoisted(() => ({
  getAdminUsers: vi.fn(),
  inviteUser: vi.fn(),
  updateUserRole: vi.fn(),
  setUserFlexibleHours: vi.fn(),
  terminateUser: vi.fn(),
  reactivateUser: vi.fn(),
  resendInvite: vi.fn(),
  getCurrentUser: vi.fn(),
  getTimekeepingHandoffStatus: vi.fn(),
  setTimekeepingHandoff: vi.fn(),
  clearTimekeepingHandoff: vi.fn(),
}))

vi.mock('../../lib/api', () => ({ api: apiMocks }))
vi.mock('../../components/ui/MotionComponents', () => ({
  FadeUp: ({ children }: { children: React.ReactNode }) => <>{children}</>,
}))

const activeUser = {
  id: 1,
  email: 'dafne@example.com',
  first_name: 'Dafne',
  last_name: 'Owner',
  display_name: 'Dafne',
  full_name: 'Dafne Owner',
  role: 'admin' as const,
  client_id: null,
  client_name: null,
  is_active: true,
  is_pending: false,
  employment_status: 'active' as const,
  termination_effective_on: null,
  terminated_at: null,
  termination_reason: null,
  terminated_by: null,
  time_entries_count: 0,
  schedules_count: 0,
  created_at: '2026-01-01T00:00:00Z',
  updated_at: '2026-01-01T00:00:00Z',
}

const terminatedUser = {
  ...activeUser,
  id: 2,
  email: 'daena@example.com',
  first_name: 'Daena',
  last_name: 'Mansapit',
  display_name: 'Daena',
  full_name: 'Daena Mansapit',
  role: 'employee' as const,
  is_active: false,
  employment_status: 'terminated' as const,
  termination_effective_on: null,
  terminated_at: '2026-09-21T00:00:00Z',
  termination_reason: 'Recovered legacy profile',
  terminated_by: null,
  time_entries_count: 152,
  schedules_count: 22,
}

const activeEmployee = {
  ...activeUser,
  id: 3,
  email: 'kami@example.com',
  first_name: 'Kami',
  last_name: 'Employee',
  display_name: 'Kami',
  full_name: 'Kami Employee',
  role: 'employee' as const,
}

describe('Users', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getAdminUsers.mockResolvedValue({ data: { users: [activeUser, activeEmployee, terminatedUser] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: activeUser.id } } })
    apiMocks.terminateUser.mockResolvedValue({ data: { user: terminatedUser } })
    apiMocks.reactivateUser.mockResolvedValue({ data: { user: activeUser } })
    apiMocks.resendInvite.mockResolvedValue({ data: { message: 'sent' } })
    apiMocks.updateUserRole.mockResolvedValue({ data: { user: activeUser } })
    apiMocks.inviteUser.mockResolvedValue({ data: { user: activeUser } })
  })

  it('keeps terminated employees visible with retained history', async () => {
    render(<Users />)

    await screen.findAllByText('Dafne Owner')
    fireEvent.click(screen.getByRole('button', { name: /terminated \(1\)/i }))

    expect((await screen.findAllByText('Daena Mansapit')).length).toBeGreaterThan(0)
    expect(screen.getAllByText('152 time entries · 22 shifts').length).toBeGreaterThan(0)
    expect(screen.getAllByText('Terminated').length).toBeGreaterThan(0)
  })

  it('explains history preservation before terminating an active employee', async () => {
    render(<Users />)

    await screen.findAllByText('Dafne Owner')
    fireEvent.click(screen.getAllByRole('button', { name: 'Terminate' })[0])

    expect(screen.getByText(/Access ends immediately/)).toBeInTheDocument()
    expect(screen.getByRole('button', { name: /End access, keep history/i })).toBeInTheDocument()

    fireEvent.change(screen.getByLabelText(/Reason/), { target: { value: 'Employment ended' } })
    fireEvent.click(screen.getByRole('button', { name: /End access, keep history/i }))

    await waitFor(() => expect(apiMocks.terminateUser).toHaveBeenCalledWith(3, expect.objectContaining({ termination_reason: 'Employment ended' })))
  })

  it('shows termination failures inside the active dialog', async () => {
    apiMocks.terminateUser.mockResolvedValueOnce({ error: 'Lifecycle update failed' })
    render(<Users />)

    await screen.findAllByText('Dafne Owner')
    fireEvent.click(screen.getAllByRole('button', { name: 'Terminate' })[0])
    fireEvent.click(screen.getByRole('button', { name: /End access, keep history/i }))

    const dialog = screen.getByRole('dialog', { name: /Terminate Kami Employee/i })
    expect(await within(dialog).findByRole('alert')).toHaveTextContent('Lifecycle update failed')
  })

  it('keeps role and lifecycle controls unavailable until the signed-in user is known', async () => {
    apiMocks.getCurrentUser.mockReturnValueOnce(new Promise(() => {}))
    render(<Users />)

    await screen.findAllByText('Dafne Owner')
    expect(screen.getAllByText('Checking access…')).toHaveLength(4)
    expect(screen.getByRole('combobox', { name: 'Role for Kami Employee' })).toBeDisabled()
    expect(screen.queryByRole('button', { name: 'Terminate' })).not.toBeInTheDocument()
  })

  it('lets an admin switch flexible hours for a team member', async () => {
    apiMocks.setUserFlexibleHours.mockResolvedValue({ data: { user: { ...activeEmployee, flexible_hours: true } } })
    render(<Users />)

    const [toggle] = await screen.findAllByRole('switch', { name: 'Flexible hours for Kami Employee' })
    await waitFor(() => expect(toggle).toBeEnabled())
    expect(toggle).not.toBeChecked()
    fireEvent.click(toggle)

    await waitFor(() => expect(apiMocks.setUserFlexibleHours).toHaveBeenCalledWith(3, true))
    await waitFor(() => expect(screen.getAllByRole('switch', { name: 'Flexible hours for Kami Employee' })[0]).toBeChecked())
    expect(screen.getAllByText('Clock-ins without a shift skip approval').length).toBeGreaterThan(0)
    // Terminated people have no switch.
    expect(screen.queryByRole('switch', { name: 'Flexible hours for Daena Mansapit' })).not.toBeInTheDocument()
  })

  it('holds the role control while a flexible-hours change is saving, and keeps the newer row data', async () => {
    let resolve: (value: unknown) => void = () => {}
    apiMocks.setUserFlexibleHours.mockReturnValue(new Promise((r) => { resolve = r }))
    render(<Users />)

    const [toggle] = await screen.findAllByRole('switch', { name: 'Flexible hours for Kami Employee' })
    await waitFor(() => expect(toggle).toBeEnabled())
    fireEvent.click(toggle)

    await waitFor(() => expect(screen.getByRole('combobox', { name: 'Role for Kami Employee' })).toBeDisabled())
    // The response carries an older snapshot of the row (role admin).
    resolve({ data: { user: { ...activeEmployee, role: 'admin', flexible_hours: true } } })

    await waitFor(() => expect(screen.getByRole('combobox', { name: 'Role for Kami Employee' })).toBeEnabled())
    expect((screen.getByRole('combobox', { name: 'Role for Kami Employee' }) as HTMLSelectElement).value).toBe('employee')
    expect(screen.getAllByRole('switch', { name: 'Flexible hours for Kami Employee' })[0]).toBeChecked()
  })

  it('holds the flexible-hours switch while a role change is saving', async () => {
    let resolve: (value: unknown) => void = () => {}
    apiMocks.updateUserRole.mockReturnValue(new Promise((r) => { resolve = r }))
    render(<Users />)

    const role = await screen.findByRole('combobox', { name: 'Role for Kami Employee' })
    await waitFor(() => expect(role).toBeEnabled())
    fireEvent.change(role, { target: { value: 'admin' } })

    // Disabled in both layouts (table and phone card); a browser sends no
    // events from a disabled control.
    await waitFor(() => screen.getAllByRole('switch', { name: 'Flexible hours for Kami Employee' }).forEach((toggle) => expect(toggle).toBeDisabled()))

    resolve({ data: { user: { ...activeEmployee, role: 'admin' } } })
    await waitFor(() => screen.getAllByRole('switch', { name: 'Flexible hours for Kami Employee' }).forEach((toggle) => expect(toggle).toBeEnabled()))
  })

  it('holds the role control while a flexible-hours change is saving, and frees it after', async () => {
    let resolve: (value: unknown) => void = () => {}
    apiMocks.setUserFlexibleHours.mockReturnValue(new Promise((r) => { resolve = r }))
    render(<Users />)

    const [toggle] = await screen.findAllByRole('switch', { name: 'Flexible hours for Kami Employee' })
    await waitFor(() => expect(toggle).toBeEnabled())
    fireEvent.click(toggle)

    await waitFor(() => expect(screen.getByRole('combobox', { name: 'Role for Kami Employee' })).toBeDisabled())

    resolve({ data: { user: { ...activeEmployee, flexible_hours: true } } })
    await waitFor(() => expect(screen.getByRole('combobox', { name: 'Role for Kami Employee' })).toBeEnabled())
  })

  it('keeps legacy invite wording when shared staff login flag is off and preserves client invite view', async () => {
    vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'false')
    const pendingClient = {
      ...activeUser,
      id: 9,
      email: 'fresh.client@example.com',
      first_name: 'Fresh',
      last_name: 'Client',
      display_name: 'Fresh',
      full_name: 'Fresh Client',
      role: 'client' as const,
      client_id: 44,
      client_name: 'Fresh Client',
      is_active: false,
      is_pending: true,
      identity_mode: 'legacy' as const,
      awaiting_payroll_link: false,
    }
    apiMocks.getAdminUsers.mockResolvedValue({ data: { users: [activeUser, activeEmployee, pendingClient] } })

    try {
      render(<Users />)

      await screen.findAllByText('Dafne Owner')
      fireEvent.click(screen.getByRole('button', { name: /Invite team member/i }))
      expect(screen.getByText('Their account becomes active after they accept the invite.')).toBeInTheDocument()
      fireEvent.click(screen.getByRole('button', { name: 'Cancel' }))

      fireEvent.click(screen.getByRole('tab', { name: /Clients \(1\)/i }))
      expect((await screen.findAllByText('Fresh Client')).length).toBeGreaterThan(0)
      expect(screen.getAllByText('Invite pending').length).toBeGreaterThan(0)
      expect(screen.queryByText(/Tax User ID #9/i)).not.toBeInTheDocument()
      expect(screen.getAllByRole('button', { name: 'Resend invite' }).length).toBeGreaterThan(0)
    } finally {
      vi.unstubAllEnvs()
    }
  })

  it('guides shared Payroll MFA onboarding on invite and Payroll grant alignment on role changes when flag is on', async () => {
    vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'true')
    const linkedEmployee = {
      ...activeEmployee,
      identity_mode: 'payroll_migrated' as const,
      payroll_identity_linked: true,
      shared_staff_migrated: true,
    }
    const invitedPayrollOnly = {
      ...activeUser,
      id: 42,
      email: 'nadia.tax@example.com',
      first_name: 'Nadia',
      last_name: 'Preparer',
      display_name: 'Nadia',
      full_name: 'Nadia Preparer',
      role: 'employee' as const,
      is_active: false,
      is_pending: true,
      identity_mode: 'payroll_only' as const,
      payroll_identity_linked: false,
      awaiting_payroll_link: true,
    }
    apiMocks.getAdminUsers
      .mockResolvedValueOnce({ data: { users: [activeUser, linkedEmployee] } })
      .mockResolvedValueOnce({ data: { users: [activeUser, linkedEmployee, invitedPayrollOnly] } })
      .mockResolvedValueOnce({ data: { users: [activeUser, { ...linkedEmployee, role: 'admin' as const }, invitedPayrollOnly] } })
    apiMocks.inviteUser.mockResolvedValueOnce({ data: { user: invitedPayrollOnly, invitation_email_sent: true } })
    apiMocks.updateUserRole.mockResolvedValueOnce({ data: { user: { ...linkedEmployee, role: 'admin' as const } } })

    try {
      render(<Users />)

      await screen.findAllByText('Dafne Owner')
      expect(screen.getAllByText('Tax User ID #1').length).toBeGreaterThan(0)
      expect(screen.getAllByText('Tax User ID #3').length).toBeGreaterThan(0)
      expect(screen.getAllByText('Payroll MFA linked').length).toBeGreaterThan(0)

      fireEvent.click(screen.getByRole('button', { name: /Invite team member/i }))
      expect(screen.getByText(/shared Cornerstone Payroll sign-in/i)).toBeInTheDocument()

      fireEvent.change(screen.getByLabelText('First name'), { target: { value: 'Nadia' } })
      fireEvent.change(screen.getByLabelText('Last name'), { target: { value: 'Preparer' } })
      fireEvent.change(screen.getByLabelText('Email'), { target: { value: 'nadia.tax@example.com' } })
      fireEvent.click(screen.getByRole('button', { name: 'Send invite' }))

      await waitFor(() => expect(apiMocks.inviteUser).toHaveBeenCalledWith({
        email: 'nadia.tax@example.com',
        first_name: 'Nadia',
        last_name: 'Preparer',
        role: 'employee',
      }))

      expect(await screen.findByRole('status')).toHaveTextContent(/Tax User ID #42/i)
      expect(screen.getAllByText('Awaiting Payroll link').length).toBeGreaterThan(0)
      expect(screen.getAllByText('Tax User ID #42 · Link in Payroll').length).toBeGreaterThan(0)

      const roleSelect = screen.getByRole('combobox', { name: 'Role for Kami Employee' })
      fireEvent.change(roleSelect, { target: { value: 'admin' } })

      await waitFor(() => expect(apiMocks.updateUserRole).toHaveBeenCalledWith(3, 'admin'))
      expect(await screen.findByRole('status')).toHaveTextContent(/Cornerstone Tax staff grant role to admin in Cornerstone Payroll/i)

      const dismissButton = screen.getByRole('button', { name: 'Dismiss notice' })
      expect(dismissButton).toHaveClass('min-h-11', 'min-w-11')
      fireEvent.click(dismissButton)
      expect(screen.queryByRole('status')).not.toBeInTheDocument()
    } finally {
      vi.unstubAllEnvs()
    }
  })

  it('surfaces backend role transition errors cleanly on the page', async () => {
    apiMocks.updateUserRole.mockResolvedValueOnce({ error: 'Cannot change a Payroll-linked staff account to client' })
    render(<Users />)

    const roleSelect = await screen.findByRole('combobox', { name: 'Role for Kami Employee' })
    await waitFor(() => expect(roleSelect).toBeEnabled())
    fireEvent.change(roleSelect, { target: { value: 'admin' } })

    expect(await screen.findByRole('alert')).toHaveTextContent('Cannot change a Payroll-linked staff account to client')
  })

  it('shows the Payroll grant-alignment notice when the update response reports newly linked Payroll identity', async () => {
    vi.stubEnv('VITE_STAFF_SHARED_LOGIN_ENABLED', 'true')
    const unlinkedEmployee = {
      ...activeEmployee,
      identity_mode: 'legacy' as const,
      payroll_identity_linked: false,
      shared_staff_migrated: false,
    }
    const nowLinkedEmployee = {
      ...unlinkedEmployee,
      role: 'admin' as const,
      identity_mode: 'payroll_migrated' as const,
      payroll_identity_linked: true,
      shared_staff_migrated: true,
    }
    apiMocks.getAdminUsers
      .mockResolvedValueOnce({ data: { users: [activeUser, unlinkedEmployee] } })
      .mockResolvedValueOnce({ data: { users: [activeUser, nowLinkedEmployee] } })
    apiMocks.updateUserRole.mockResolvedValueOnce({ data: { user: nowLinkedEmployee } })

    try {
      render(<Users />)

      const roleSelect = await screen.findByRole('combobox', { name: 'Role for Kami Employee' })
      await waitFor(() => expect(roleSelect).toBeEnabled())
      fireEvent.change(roleSelect, { target: { value: 'admin' } })

      expect(await screen.findByRole('status')).toHaveTextContent(/Cornerstone Tax staff grant role to admin in Cornerstone Payroll/i)
    } finally {
      vi.unstubAllEnvs()
    }
  })
})

describe('Users Payroll time handoff', () => {
  const routes = {
    clock: 'https://payroll.example.com/clock',
    time_review: 'https://payroll.example.com/timekeeping-review',
    hours_report: 'https://payroll.example.com/timekeeping-hours-report',
  }

  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getAdminUsers.mockResolvedValue({ data: { users: [activeUser, activeEmployee, terminatedUser] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: activeUser.id } } })
  })

  it('shows no handoff controls while the rollout is off', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: { enabled: false, current_user_moved: false, moved_on: null, moved_workers: [], routes: null } })
    render(<Users />)

    await screen.findAllByText('Kami Employee')
    await waitFor(() => expect(apiMocks.getTimekeepingHandoffStatus).toHaveBeenCalled())
    expect(screen.queryByText(/move to payroll/i)).not.toBeInTheDocument()
    expect(screen.queryByRole('note')).not.toBeInTheDocument()
  })

  it('shows who moved and lets an admin set, change and clear the date', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
      data: {
        enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null, any_moved_workers: false, all_active_staff_moved: false,
        moved_workers: [], routes,
      },
    })
    apiMocks.setTimekeepingHandoff.mockResolvedValue({ data: { timekeeping_handoff: { user_id: 3, name: 'Kami Employee', email: 'kami@example.com', moved_on: '2026-12-15', note: null, updated_at: '2026-12-08T00:00:00Z' } } })
    apiMocks.clearTimekeepingHandoff.mockResolvedValue({ data: undefined })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    render(<Users />)

    const [setButton] = await screen.findAllByRole('button', { name: 'Set Payroll time date for Kami Employee' })
    await waitFor(() => expect(setButton).toBeEnabled())
    fireEvent.click(setButton)
    fireEvent.change(screen.getAllByLabelText('Moves to Payroll on')[0], { target: { value: '2026-12-15' } })
    fireEvent.click(screen.getAllByRole('button', { name: 'Save date' })[0])

    await waitFor(() => expect(apiMocks.setTimekeepingHandoff).toHaveBeenCalledWith(3, '2026-12-15'))
    expect((await screen.findAllByText(/(Moved|Moves) to Payroll on .*Dec 15, 2026/)).length).toBeGreaterThan(0)

    fireEvent.click(screen.getAllByRole('button', { name: 'Clear Payroll time date for Kami Employee' })[0])
    await waitFor(() => expect(apiMocks.clearTimekeepingHandoff).toHaveBeenCalledWith(3))
    expect((await screen.findAllByText('Payroll time: not moved')).length).toBeGreaterThan(0)
  })

  it('lists already-moved workers with the Payroll review links', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
      data: {
        enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null, any_moved_workers: true, all_active_staff_moved: false,
        moved_workers: [{ user_id: 3, name: 'Kami Employee', email: 'kami@example.com', moved_on: '2026-12-15' }], routes,
      },
    })
    render(<Users />)

    const note = await screen.findByRole('note', { name: 'Workers moved to Payroll' })
    expect(within(note).getByRole('link', { name: /Time review/ })).toHaveAttribute('href', routes.time_review)
    expect((await screen.findAllByText(/(Moved|Moves) to Payroll on .*Dec 15, 2026/)).length).toBeGreaterThan(0)
  })

  it('refreshes the top banner right after a date is saved and after it is cleared', async () => {
    const moved = { user_id: 3, name: 'Kami Employee', email: 'kami@example.com', moved_on: '2999-01-05', in_effect: false }
    const statusWith = (workers: typeof moved[]) => ({
      data: {
        enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null, any_moved_workers: workers.length > 0,
        all_active_staff_moved: false, moved_workers: workers, routes,
      },
    })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValueOnce(statusWith([]))
    apiMocks.setTimekeepingHandoff.mockResolvedValue({ data: { timekeeping_handoff: { ...moved, note: null, updated_at: '2026-12-08T00:00:00Z' } } })
    apiMocks.clearTimekeepingHandoff.mockResolvedValue({ data: undefined })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    render(<Users />)

    const [setButton] = await screen.findAllByRole('button', { name: 'Set Payroll time date for Kami Employee' })
    await waitFor(() => expect(setButton).toBeEnabled())
    expect(screen.queryByRole('note', { name: 'Workers moved to Payroll' })).not.toBeInTheDocument()

    apiMocks.getTimekeepingHandoffStatus.mockResolvedValueOnce(statusWith([moved]))
    fireEvent.click(setButton)
    fireEvent.change(screen.getAllByLabelText('Moves to Payroll on')[0], { target: { value: '2999-01-05' } })
    fireEvent.click(screen.getAllByRole('button', { name: 'Save date' })[0])

    const banner = await screen.findByRole('note', { name: 'Workers moved to Payroll' })
    expect(banner).toHaveTextContent('Kami Employee: Moves to Payroll on')
    expect(banner).toHaveTextContent(/scheduled to move/)

    apiMocks.getTimekeepingHandoffStatus.mockResolvedValueOnce(statusWith([]))
    fireEvent.click(screen.getAllByRole('button', { name: 'Clear Payroll time date for Kami Employee' })[0])
    await waitFor(() => expect(screen.queryByRole('note', { name: 'Workers moved to Payroll' })).not.toBeInTheDocument())
  })

  it('starts the date picker on today in Guam, not the browser-local date', async () => {
    vi.useFakeTimers({ toFake: ['Date'], now: new Date('2026-12-07T20:00:00Z') }) // 06:00 on Dec 8 in Guam
    try {
      apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
        data: { enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null, any_moved_workers: false, all_active_staff_moved: false, moved_workers: [], routes },
      })
      render(<Users />)

      const [setButton] = await screen.findAllByRole('button', { name: 'Set Payroll time date for Kami Employee' })
      await waitFor(() => expect(setButton).toBeEnabled())
      fireEvent.click(setButton)

      expect((screen.getAllByLabelText('Moves to Payroll on')[0] as HTMLInputElement).value).toBe('2026-12-08')
    } finally {
      vi.useRealTimers()
    }
  })
})
