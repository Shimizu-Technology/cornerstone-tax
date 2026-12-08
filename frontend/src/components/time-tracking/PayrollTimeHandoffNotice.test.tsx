import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import PayrollTimeHandoffNotice, { MovedWorkersAdminNotice } from './PayrollTimeHandoffNotice'
import { useTimekeepingHandoff, useTimekeepingHandoffState } from './useTimekeepingHandoff'
import type { TimekeepingHandoffStatus } from '../../lib/api'

const apiMocks = vi.hoisted(() => ({ getTimekeepingHandoffStatus: vi.fn() }))
vi.mock('../../lib/api', () => ({ api: apiMocks }))

const workerRoutes = {
  clock: 'https://payroll.example.com/clock',
  log_my_day: 'https://payroll.example.com/clock/work',
  work_summary: 'https://payroll.example.com/clock/summary',
  my_schedule: 'https://payroll.example.com/schedule',
}
const adminRoutes = {
  ...workerRoutes,
  time_review: 'https://payroll.example.com/timekeeping-review',
  work_details: 'https://payroll.example.com/timekeeping-work-details',
  hours_report: 'https://payroll.example.com/timekeeping-hours-report',
  team_schedule: 'https://payroll.example.com/timekeeping-schedule',
  live_team: 'https://payroll.example.com/timekeeping-team',
}

const movedWorker: TimekeepingHandoffStatus = {
  enabled: true,
  payroll_configured: true,
  current_user_moved: true,
  moved_on: '2026-12-15',
  moved_workers: [],
  routes: workerRoutes,
}

const adminStatus: TimekeepingHandoffStatus = {
  enabled: true,
  payroll_configured: true,
  current_user_moved: false,
  moved_on: null,
  any_moved_workers: true,
  all_active_staff_moved: false,
  moved_workers: [{ user_id: 7, name: 'Maria Cruz', email: 'maria@example.com', moved_on: '2026-12-15' }],
  routes: adminRoutes,
}

describe('PayrollTimeHandoffNotice', () => {
  it('renders nothing when the rollout is off or the status is unknown', () => {
    const { container, rerender } = render(<PayrollTimeHandoffNotice status={null} />)
    expect(container).toBeEmptyDOMElement()
    rerender(<PayrollTimeHandoffNotice status={{ enabled: false, current_user_moved: false, moved_on: null, moved_workers: [], routes: null }} />)
    expect(container).toBeEmptyDOMElement()
  })

  it('points a moved worker at the Payroll clock, day log, summary and schedule', () => {
    render(<PayrollTimeHandoffNotice status={movedWorker} />)

    const note = screen.getByRole('note', { name: 'Time moved to Payroll' })
    expect(note).toHaveTextContent(/moved to cornerstone payroll on/i)
    expect(note).toHaveTextContent(/earlier tax time/i)
    const links = within(note).getAllByRole('link')
    expect(links.map(link => link.getAttribute('href'))).toEqual(Object.values(workerRoutes))
    for (const link of links) expect(link).toHaveAttribute('rel', expect.stringContaining('noopener'))
    expect(screen.queryByRole('note', { name: 'Workers moved to Payroll' })).not.toBeInTheDocument()
  })

  it('does not show the worker card to a worker who has not moved', () => {
    render(<PayrollTimeHandoffNotice status={{ ...movedWorker, current_user_moved: false, moved_on: null }} />)
    expect(screen.queryByRole('note')).not.toBeInTheDocument()
  })

  it('gives a worker with a scheduled future move a heads-up, not the moved notice', () => {
    render(<PayrollTimeHandoffNotice status={{ ...movedWorker, current_user_moved: false, moved_on: '2999-01-05' }} />)

    expect(screen.queryByRole('note', { name: 'Time moved to Payroll' })).not.toBeInTheDocument()
    const note = screen.getByRole('note', { name: 'Time moving to Payroll' })
    expect(note).toHaveTextContent(/moves to cornerstone payroll on/i)
    expect(note).toHaveTextContent(/keep clocking in/i)
  })

  it('words a scheduled future move for admins as "Moves", not "Moved"', () => {
    const scheduled: TimekeepingHandoffStatus = {
      ...adminStatus,
      moved_workers: [{ user_id: 7, name: 'Maria Cruz', email: 'maria@example.com', moved_on: '2999-01-05', in_effect: false }],
    }
    render(<MovedWorkersAdminNotice status={scheduled} />)

    const note = screen.getByRole('note', { name: 'Workers moved to Payroll' })
    expect(note).toHaveTextContent(/scheduled to move their time to Payroll/)
    expect(note).toHaveTextContent(/Maria Cruz: Moves to Payroll on/)
  })

  it('hints to the admin when the Payroll link is not configured', () => {
    const { rerender } = render(<MovedWorkersAdminNotice status={{ ...adminStatus, payroll_configured: false, routes: null }} />)
    expect(screen.getByRole('note')).toHaveTextContent(/payroll link is not set up/i)

    rerender(<MovedWorkersAdminNotice status={adminStatus} />)
    expect(screen.getByRole('note')).not.toHaveTextContent(/payroll link is not set up/i)
  })

  it('shows admins who moved and the Payroll review screens', () => {
    render(<PayrollTimeHandoffNotice status={adminStatus} />)

    const note = screen.getByRole('note', { name: 'Workers moved to Payroll' })
    expect(note).toHaveTextContent(/Maria Cruz: Moved to Payroll on/)
    const hrefs = within(note).getAllByRole('link').map(link => link.getAttribute('href'))
    expect(hrefs).toEqual([
      adminRoutes.time_review,
      adminRoutes.work_details,
      adminRoutes.hours_report,
      adminRoutes.team_schedule,
      adminRoutes.live_team,
    ])
  })

  it('notes a report range that includes a moved worker, and not one that ends before the move', () => {
    const { rerender } = render(<MovedWorkersAdminNotice status={adminStatus} rangeEnd="2026-12-31" />)
    expect(screen.getByRole('note')).toHaveTextContent(/this range includes maria cruz/i)

    rerender(<MovedWorkersAdminNotice status={adminStatus} rangeEnd="2026-11-30" />)
    expect(screen.getByRole('note')).not.toHaveTextContent(/this range includes/i)
  })

  it('drops links that are not safe https addresses', () => {
    render(<PayrollTimeHandoffNotice status={{ ...movedWorker, routes: { ...workerRoutes, clock: 'javascript:alert(1)', log_my_day: 'http://payroll.example.com/clock/work' } }} />)

    const hrefs = screen.getAllByRole('link').map(link => link.getAttribute('href'))
    expect(hrefs).toEqual([workerRoutes.work_summary, workerRoutes.my_schedule])
  })
})

function HookProbe() {
  const status = useTimekeepingHandoff()
  return <p>{status ? `enabled:${status.current_user_moved}` : 'off'}</p>
}

function ReloadProbe() {
  const { status, reload } = useTimekeepingHandoffState()
  return (
    <>
      <p>{status ? `moved:${status.moved_workers.length}` : 'off'}</p>
      <button type="button" onClick={() => void reload()}>reload</button>
    </>
  )
}

describe('useTimekeepingHandoff', () => {
  beforeEach(() => vi.clearAllMocks())

  it('reports enabled status once loaded', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: movedWorker })
    render(<HookProbe />)
    expect(await screen.findByText('enabled:true')).toBeInTheDocument()
  })

  it('stays off when the rollout is off, the request fails or it errors', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: { enabled: false, current_user_moved: false, moved_on: null, moved_workers: [], routes: null } })
    const { unmount } = render(<HookProbe />)
    await waitFor(() => expect(apiMocks.getTimekeepingHandoffStatus).toHaveBeenCalled())
    expect(screen.getByText('off')).toBeInTheDocument()
    unmount()

    apiMocks.getTimekeepingHandoffStatus.mockRejectedValue(new Error('network'))
    render(<HookProbe />)
    await waitFor(() => expect(apiMocks.getTimekeepingHandoffStatus).toHaveBeenCalledTimes(2))
    expect(screen.getByText('off')).toBeInTheDocument()
  })

  it('reloads the status on demand and keeps the last one when a reload fails', async () => {
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValueOnce({ data: { ...adminStatus, moved_workers: [] } })
    render(<ReloadProbe />)
    expect(await screen.findByText('moved:0')).toBeInTheDocument()

    apiMocks.getTimekeepingHandoffStatus.mockResolvedValueOnce({ data: adminStatus })
    fireEvent.click(screen.getByRole('button', { name: 'reload' }))
    expect(await screen.findByText('moved:1')).toBeInTheDocument()

    apiMocks.getTimekeepingHandoffStatus.mockRejectedValueOnce(new Error('network'))
    fireEvent.click(screen.getByRole('button', { name: 'reload' }))
    await waitFor(() => expect(apiMocks.getTimekeepingHandoffStatus).toHaveBeenCalledTimes(3))
    expect(screen.getByText('moved:1')).toBeInTheDocument()
  })
})
