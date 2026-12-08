import { render, screen, waitFor, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Schedule from './Schedule'
import Dashboard from './Dashboard'

const apiMocks = vi.hoisted(() => ({
  getTimekeepingHandoffStatus: vi.fn(),
  getSchedules: vi.fn(),
  getScheduleTimePresets: vi.fn(),
  getClients: vi.fn(),
  getMySchedule: vi.fn(),
  getTimeEntries: vi.fn(),
}))

vi.mock('../../lib/api', () => ({ api: apiMocks }))
vi.mock('../../components/ui/MotionComponents', () => ({
  FadeUp: ({ children }: { children: React.ReactNode }) => <>{children}</>,
  StaggerContainer: ({ children }: { children: React.ReactNode }) => <>{children}</>,
  StaggerItem: ({ children }: { children: React.ReactNode }) => <>{children}</>,
}))
vi.mock('../../components/time-tracking/WhosWorking', () => ({ default: () => <p>whos-working-widget</p> }))
vi.mock('../../components/admin/QuickCreateClientModal', () => ({ default: () => null }))

const routes = {
  clock: 'https://payroll.example.com/clock',
  log_my_day: 'https://payroll.example.com/clock/work',
  work_summary: 'https://payroll.example.com/clock/summary',
  my_schedule: 'https://payroll.example.com/schedule',
  time_review: 'https://payroll.example.com/timekeeping-review',
  work_details: 'https://payroll.example.com/timekeeping-work-details',
  hours_report: 'https://payroll.example.com/timekeeping-hours-report',
  team_schedule: 'https://payroll.example.com/timekeeping-schedule',
  live_team: 'https://payroll.example.com/timekeeping-team',
}

const off = { enabled: false, current_user_moved: false, moved_on: null, moved_workers: [], routes: null }
const movedWorker = {
  enabled: true, payroll_configured: true, current_user_moved: true, moved_on: '2026-12-15', moved_workers: [],
  routes: { clock: routes.clock, log_my_day: routes.log_my_day, work_summary: routes.work_summary, my_schedule: routes.my_schedule },
}
const admin = {
  enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null, any_moved_workers: true, all_active_staff_moved: false,
  moved_workers: [{ user_id: 7, name: 'Maria Cruz', email: 'maria@example.com', moved_on: '2026-12-15' }], routes,
}

describe.each([
  ['Schedule', () => <Schedule />],
  ['Dashboard', () => <Dashboard />],
])('%s Payroll time handoff', (_name, renderScreen) => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getSchedules.mockResolvedValue({ data: { schedules: [], users: [] } })
    apiMocks.getScheduleTimePresets.mockResolvedValue({ data: { presets: [] } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [], meta: { total_count: 0 } } })
    apiMocks.getMySchedule.mockResolvedValue({ data: { schedules: [] } })
    apiMocks.getTimeEntries.mockResolvedValue({ data: { time_entries: [] } })
  })

  const renderIt = () => render(<MemoryRouter>{renderScreen()}</MemoryRouter>)

  it('adds nothing while the rollout is off', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: off })
    renderIt()

    await waitFor(() => expect(apiMocks.getTimekeepingHandoffStatus).toHaveBeenCalled())
    expect(screen.queryByRole('note')).not.toBeInTheDocument()
  })

  it('points a moved worker at My schedule and Payroll Clock', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: movedWorker })
    renderIt()

    const note = await screen.findByRole('note', { name: 'Time moved to Payroll' })
    expect(within(note).getByRole('link', { name: /My schedule/ })).toHaveAttribute('href', routes.my_schedule)
    expect(within(note).getByRole('link', { name: /Payroll Clock/ })).toHaveAttribute('href', routes.clock)
  })

  it('points an admin at the Payroll team schedule and live team', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: admin })
    renderIt()

    const note = await screen.findByRole('note', { name: 'Workers moved to Payroll' })
    expect(note).toHaveTextContent('Maria Cruz: Moved to Payroll on')
    expect(within(note).getByRole('link', { name: /Team schedule/ })).toHaveAttribute('href', routes.team_schedule)
    expect(within(note).getByRole('link', { name: /Who's working/ })).toHaveAttribute('href', routes.live_team)
  })
})
