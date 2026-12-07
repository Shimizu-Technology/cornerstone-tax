import type { ReactNode } from 'react'
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import ClockInOutCard from './ClockInOutCard'

const apiMock = vi.hoisted(() => ({
  getClockStatus: vi.fn(),
  clockOut: vi.fn(),
  clockIn: vi.fn(),
  startBreak: vi.fn(),
  endBreak: vi.fn(),
  getServiceTypes: vi.fn(),
  getClientOptions: vi.fn(),
  getWorkLineSuggestions: vi.fn(),
}))
vi.mock('../../lib/api', () => ({ api: apiMock }))
vi.mock('framer-motion', () => ({
  motion: new Proxy({}, { get: () => ({ children, ...props }: { children?: ReactNode }) => <div {...(props as object)}>{children}</div> }),
  AnimatePresence: ({ children }: { children: ReactNode }) => <>{children}</>,
}))

const serviceTypes = [
  { id: 1, name: 'Bookkeeping', description: null, color: null, position: 1, tasks: [{ id: 11, name: 'Bank Reconciliation', description: null, position: 1 }] },
  { id: 2, name: 'Payroll', description: null, color: null, position: 2, tasks: [{ id: 21, name: 'Payroll Processing', description: null, position: 1 }] },
]

const clockedIn = {
  clocked_in: true,
  status: 'clocked_in',
  entry_id: 42,
  work_date: '2026-12-01',
  work_details: {
    client: { id: 5, name: "MoSa's" },
    service_type: { id: 1, name: 'Bookkeeping' },
    service_task: { id: 11, name: 'Bank Reconciliation' },
    time_category: null,
    period_type: null,
    period_start: null,
    description: null,
  },
  clock_in_at: new Date(Date.now() - 2 * 60 * 60 * 1000).toISOString(),
  elapsed_minutes: 120,
  break_minutes: 0,
  active_break: false,
  active_break_started_at: null,
  breaks: [],
  schedule: null,
  can_clock_in: false,
  clock_in_blocked_reason: 'already_clocked_in',
}

async function openClockOut() {
  render(<ClockInOutCard />)
  fireEvent.click((await screen.findAllByRole('button', { name: /Clock Out/ }))[0])
  const sheet = within(await screen.findByRole('dialog', { name: 'Clock out' }))
  await waitFor(() => expect(sheet.getAllByRole('option', { name: 'Payroll' }).length).toBeGreaterThan(0))
  return sheet
}

function submitClockOut() {
  const buttons = screen.getAllByRole('button', { name: /^Clock Out/ })
  fireEvent.click(buttons[buttons.length - 1])
}

describe('ClockInOutCard clock-out', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMock.getClockStatus.mockResolvedValue({ data: clockedIn })
    apiMock.getServiceTypes.mockResolvedValue({ data: { service_types: serviceTypes } })
    apiMock.getClientOptions.mockResolvedValue({ data: { clients: [{ id: 5, name: "MoSa's" }, { id: 6, name: 'Jose Cruz' }] } })
    apiMock.clockOut.mockResolvedValue({ data: { time_entry: {} } })
    apiMock.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: null } })
  })

  it('starts from the saved details and sends the whole session as one line', async () => {
    const sheet = await openClockOut()

    expect((sheet.getByLabelText(/^Client/, { selector: 'select' }) as HTMLSelectElement).value).toBe('5')
    expect((sheet.getByLabelText(/^Category/) as HTMLSelectElement).value).toBe('1')
    expect(sheet.getByText(/the whole session/)).toBeInTheDocument()

    fireEvent.change(sheet.getByLabelText(/^Client/, { selector: 'select' }), { target: { value: '' } })
    fireEvent.change(sheet.getByLabelText(/^Category/), { target: { value: '2' } })
    fireEvent.change(sheet.getByLabelText('Work comments'), { target: { value: 'Payroll run' } })
    submitClockOut()

    await waitFor(() => expect(apiMock.clockOut).toHaveBeenCalled())
    const [, , , entryId, lines] = apiMock.clockOut.mock.calls[0]
    expect(entryId).toBe(42)
    expect(lines).toEqual([
      { client_id: null, description: 'Payroll run', service_type_id: 2, service_task_id: null, period_type: null, period_start: null, minutes: 120 },
    ])
  })

  it('prefills a month period from the Guam work date, not the UTC date', async () => {
    const sheet = await openClockOut()

    // Task and period sit inline under the category, with no toggle.
    expect(sheet.queryByRole('button', { name: /task and period/i })).not.toBeInTheDocument()
    expect((sheet.getByLabelText(/^Task/) as HTMLSelectElement).value).toBe('11')
    // One dropdown, newest first around the Guam work date (Dec 1, 2026).
    const period = sheet.getByLabelText(/^Period/) as HTMLSelectElement
    const months = within(period).getByRole('group', { name: 'Months' })
    expect(within(months).getAllByRole('option').slice(0, 2).map((option) => option.textContent)).toEqual(['January 2027', 'December 2026'])
    fireEvent.change(period, { target: { value: 'month:2026-12-01' } })
    submitClockOut()

    await waitFor(() => expect(apiMock.clockOut).toHaveBeenCalled())
    expect(apiMock.clockOut.mock.calls[0][4][0]).toMatchObject({ period_type: 'month', period_start: '2026-12-01' })
  })

  it('splits the session across clients and blocks clock-out until nothing is left', async () => {
    const sheet = await openClockOut()

    fireEvent.click(sheet.getByRole('button', { name: 'Split across clients' }))
    fireEvent.change(sheet.getByLabelText('Line 2 client'), { target: { value: '6' } })
    fireEvent.change(sheet.getByLabelText('Line 2 time'), { target: { value: '30' } })
    expect(sheet.getByTestId('work-lines-remaining')).toHaveTextContent('30m over')
    expect(screen.getAllByRole('button', { name: /^Clock Out/ }).at(-1)).toBeDisabled()

    fireEvent.click(sheet.getByRole('button', { name: 'Take 30m from line 1' }))
    expect(sheet.getByTestId('work-lines-remaining')).toHaveTextContent('All time is assigned')
    submitClockOut()

    await waitFor(() => expect(apiMock.clockOut).toHaveBeenCalled())
    const lines = apiMock.clockOut.mock.calls[0][4]
    expect(lines.map((line: { client_id: number; minutes: number }) => [line.client_id, line.minutes])).toEqual([[5, 90], [6, 30]])
  })

  it('accepts hours with the unit toggle on a decimal keypad', async () => {
    const sheet = await openClockOut()

    fireEvent.click(sheet.getByRole('button', { name: 'Split across clients' }))
    const time = sheet.getByLabelText('Line 2 time')
    expect(time).toHaveAttribute('inputmode', 'decimal')
    fireEvent.click(within(sheet.getByRole('group', { name: 'Line 2 time unit' })).getByRole('button', { name: 'h' }))
    fireEvent.change(time, { target: { value: '0.5' } })

    expect(sheet.getByText('= 30m (0.50h)')).toBeInTheDocument()
  })

  it('keeps the draft when clock-out fails so the retry sends the same details', async () => {
    apiMock.clockOut.mockResolvedValueOnce({ error: 'Network error' }).mockResolvedValueOnce({ data: { time_entry: {} } })
    const sheet = await openClockOut()

    fireEvent.change(sheet.getByLabelText(/^Category/), { target: { value: '2' } })
    fireEvent.change(sheet.getByLabelText('Work comments'), { target: { value: 'Payroll run' } })
    submitClockOut()
    expect((await screen.findAllByText('Network error')).length).toBeGreaterThan(0)

    fireEvent.click(screen.getAllByRole('button', { name: /Clock Out/ })[0])
    const reopened = within(await screen.findByRole('dialog', { name: 'Clock out' }))
    expect((reopened.getByLabelText('Work comments') as HTMLInputElement).value).toBe('Payroll run')
    submitClockOut()

    await waitFor(() => expect(apiMock.clockOut).toHaveBeenCalledTimes(2))
    expect(apiMock.clockOut.mock.calls[1][4]).toEqual(apiMock.clockOut.mock.calls[0][4])
  })

  it('keeps focus in the field while typing several characters', async () => {
    const sheet = await openClockOut()
    const field = sheet.getByLabelText('Work comments') as HTMLInputElement

    field.focus()
    for (const text of ['B', 'Ba', 'Ban', 'Bank', 'Bank r', 'Bank rec']) {
      fireEvent.change(field, { target: { value: text } })
      expect(field).toHaveFocus()
    }
    expect(field.value).toBe('Bank rec')
  })
})

describe('ClockInOutCard task rule freshness', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMock.getServiceTypes.mockResolvedValue({ data: { service_types: serviceTypes } })
    apiMock.getClientOptions.mockResolvedValue({ data: { clients: [{ id: 5, name: "MoSa's" }] } })
  })

  it('follows the task rule loaded when the sheet opens, not the older clock status', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...clockedIn, work_details_required_from: '2026-11-01', work_task_required: false } })
    apiMock.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: '2026-11-01', work_task_required: true } })

    const sheet = await openClockOut()

    expect(await sheet.findByText(/Pick the client, category and task for each line\. Period and comments are optional\./)).toBeInTheDocument()
  })

  it('drops the task rule when the newer settings turned it off', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...clockedIn, work_details_required_from: '2026-11-01', work_task_required: true } })
    apiMock.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: '2026-11-01', work_task_required: false } })

    const sheet = await openClockOut()

    expect(await sheet.findByText(/Pick the client and category for each line\. Task, period and comments are optional\./)).toBeInTheDocument()
    expect(sheet.queryByText(/Pick the client, category and task/)).not.toBeInTheDocument()
  })

  it('from the cutover, needs a category but not comments to clock out', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...clockedIn, work_details_required_from: '2026-11-01', work_task_required: false } })
    apiMock.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: '2026-11-01', work_task_required: false } })
    apiMock.clockOut.mockResolvedValue({ data: { time_entry: {} } })

    const sheet = await openClockOut()
    await sheet.findByText(/Pick the client and category for each line/)
    fireEvent.change(sheet.getByLabelText(/^Category/), { target: { value: '' } })
    expect(sheet.getByText('Choose a category')).toBeInTheDocument()
    expect(screen.getAllByRole('button', { name: /^Clock Out/ }).at(-1)).toBeDisabled()

    fireEvent.change(sheet.getByLabelText(/^Category/), { target: { value: '1' } })
    expect((sheet.getByLabelText('Work comments') as HTMLTextAreaElement).value).toBe('')
    submitClockOut()

    await waitFor(() => expect(apiMock.clockOut).toHaveBeenCalled())
    expect(apiMock.clockOut.mock.calls[0][4]).toEqual([
      expect.objectContaining({ client_id: 5, service_type_id: 1, description: '', minutes: 120 }),
    ])
  })
})

describe('ClockInOutCard without a shift', () => {
  const notClockedIn = {
    ...clockedIn, clocked_in: false, status: null, entry_id: null, work_date: null, work_details: null,
    clock_in_at: null, elapsed_minutes: null, can_clock_in: true, clock_in_blocked_reason: 'no_schedule',
  }

  beforeEach(() => {
    vi.clearAllMocks()
    apiMock.getServiceTypes.mockResolvedValue({ data: { service_types: serviceTypes } })
    apiMock.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMock.getWorkLineSuggestions.mockResolvedValue({ data: null })
  })

  it('says unscheduled time needs approval', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: notClockedIn })
    render(<ClockInOutCard />)

    expect(await screen.findByText(/your time will be sent for manager approval/)).toBeInTheDocument()
    expect(screen.getByText('No shift scheduled — time will need approval')).toBeInTheDocument()
  })

  it('says it won’t for someone on flexible hours', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...notClockedIn, flexible_hours: true } })
    render(<ClockInOutCard />)

    expect(await screen.findByText('You’re on flexible hours, so this time won’t need approval.')).toBeInTheDocument()
    expect(screen.getByText('No shift scheduled — flexible hours, no approval needed')).toBeInTheDocument()
    expect(screen.queryByText(/manager approval/)).not.toBeInTheDocument()
  })
})

describe('ClockInOutCard after a move to Payroll', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMock.getServiceTypes.mockResolvedValue({ data: { service_types: serviceTypes } })
    apiMock.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMock.getWorkLineSuggestions.mockResolvedValue({ data: { suggestions: [] } })
  })

  it('does not offer a new Tax clock-in', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...clockedIn, clocked_in: false, status: null, entry_id: null, clock_in_at: null, can_clock_in: true, clock_in_blocked_reason: null } })
    render(<ClockInOutCard movedToPayroll />)

    expect(await screen.findByText(/clock in from cornerstone payroll/i)).toBeInTheDocument()
    for (const button of screen.getAllByRole('button', { name: /^Clock In/ })) expect(button).toBeDisabled()
  })

  it('does not pair the Payroll message with the unscheduled-approval copy on desktop', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...clockedIn, clocked_in: false, status: null, entry_id: null, clock_in_at: null, schedule: null, flexible_hours: false, can_clock_in: false, clock_in_blocked_reason: 'no_schedule' } })
    render(<ClockInOutCard movedToPayroll />)

    expect(await screen.findByText(/clock in from cornerstone payroll/i)).toBeInTheDocument()
    expect(screen.queryByText(/time will need approval/i)).not.toBeInTheDocument()
  })

  it('still shows the unscheduled-approval copy before a worker moves', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...clockedIn, clocked_in: false, status: null, entry_id: null, clock_in_at: null, schedule: null, flexible_hours: false, can_clock_in: false, clock_in_blocked_reason: 'no_schedule' } })
    render(<ClockInOutCard />)

    expect((await screen.findAllByText(/time will need approval/i)).length).toBeGreaterThan(0)
  })

  it('still lets an open shift be ended', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: clockedIn })
    render(<ClockInOutCard movedToPayroll />)

    const [clockOut] = await screen.findAllByRole('button', { name: /Clock Out/ })
    expect(clockOut).toBeEnabled()
    expect(screen.queryByText(/clock in from cornerstone payroll/i)).not.toBeInTheDocument()
  })

  it('keeps the normal clock-in for workers who have not moved', async () => {
    apiMock.getClockStatus.mockResolvedValue({ data: { ...clockedIn, clocked_in: false, status: null, entry_id: null, clock_in_at: null, can_clock_in: true, clock_in_blocked_reason: null } })
    render(<ClockInOutCard />)

    const buttons = await screen.findAllByRole('button', { name: /^Clock In/ })
    for (const button of buttons) expect(button).toBeEnabled()
    expect(screen.queryByText(/clock in from cornerstone payroll/i)).not.toBeInTheDocument()
  })
})
