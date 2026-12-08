import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import TimeTracking from './TimeTracking'
import { formatDateISO } from '../../lib/dateUtils'

const apiMocks = vi.hoisted(() => ({
  getTimeEntries: vi.fn(),
  getTimeCategories: vi.fn(),
  getClients: vi.fn(),
  getClientOptions: vi.fn(),
  getServiceTypes: vi.fn(),
  createTimeEntry: vi.fn(),
  updateTimeEntry: vi.fn(),
  getUsers: vi.fn(),
  getCurrentUser: vi.fn(),
  getPendingApprovals: vi.fn(),
  getTimePeriodLockStatus: vi.fn(),
  getHoursReport: vi.fn(),
  downloadHoursReport: vi.fn(),
  getWorkLineSuggestions: vi.fn(),
  getUnassignedTime: vi.fn(),
  getTimeEntry: vi.fn(),
  getTimekeepingHandoffStatus: vi.fn(),
}))

vi.mock('../../lib/api', () => ({ api: apiMocks }))
vi.mock('../../components/ui/MotionComponents', () => ({
  FadeUp: ({ children }: { children: React.ReactNode }) => <>{children}</>,
  StaggerContainer: ({ children }: { children: React.ReactNode }) => <>{children}</>,
  StaggerItem: ({ children }: { children: React.ReactNode }) => <>{children}</>,
}))
vi.mock('../../components/ui/FadeIn', () => ({
  FadeIn: ({ children }: { children: React.ReactNode }) => <>{children}</>,
}))
vi.mock('../../components/time-tracking/ClockInOutCard', () => ({
  default: ({ movedToPayroll }: { movedToPayroll?: boolean }) => <p>{movedToPayroll ? 'clock-card:moved' : 'clock-card:normal'}</p>,
}))
vi.mock('../../components/time-tracking/ApprovalQueue', () => ({ default: () => null }))
vi.mock('../../components/time-tracking/WhosWorking', () => ({ default: () => null }))
vi.mock('../../components/time-tracking/StuckClockEntries', () => ({ default: () => null }))
vi.mock('../../components/time-tracking/ReportExportActions', () => ({ default: () => null }))

const successfulReport = {
  start_date: '2026-09-01',
  end_date: '2026-09-21',
  context_start_date: '2026-08-30',
  context_end_date: '2026-09-26',
  generated_at: '2026-09-21T00:00:00Z',
  filters: {},
  overtime_policy: { daily_threshold_hours: 8, weekly_threshold_hours: 40 },
  ready: true,
  quality: {
    status: 'clear',
    flagged_entries_count: 0,
    uncategorized_count: 0,
    missing_client_count: 0,
    missing_category_count: 0,
    long_shift_count: 0,
    overlapping_entry_count: 0,
    long_shift_threshold_hours: 12,
  },
  finalization: {
    status: 'not_finalized',
    label: 'Not finalized',
    selected_days: 21,
    finalized_days: 0,
    locks: [],
  },
  summary: {
    employee_count: 1,
    total_hours: 130.3,
    regular_hours: 116.6,
    overtime_hours: 13.7,
    break_hours: 0,
    entries_count: 40,
    pending_count: 0,
    denied_count: 0,
    pending_overtime_count: 0,
    denied_overtime_count: 0,
    open_clock_count: 0,
  },
  employees: [],
}

function renderPage(initialEntry = '/') {
  return render(
    <MemoryRouter initialEntries={[initialEntry]}>
      <TimeTracking />
    </MemoryRouter>
  )
}

describe('TimeTracking reports', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getTimeEntries.mockResolvedValue({ data: { time_entries: [], summary: { total_hours: 0, total_break_hours: 0, entry_count: 0 } } })
    apiMocks.getTimeCategories.mockResolvedValue({ data: { time_categories: [] } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: true } } })
    apiMocks.getPendingApprovals.mockResolvedValue({ data: { summary: null } })
    apiMocks.getTimePeriodLockStatus.mockResolvedValue({ data: { locked: false, lock: null } })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: { enabled: false, current_user_moved: false, moved_on: null, moved_workers: [], routes: null } })
  })

  it('requests long ranges and clears stale totals when a report fails', async () => {
    apiMocks.getHoursReport
      .mockResolvedValueOnce({ data: successfulReport })
      .mockResolvedValueOnce({ error: 'Unable to load report' })

    renderPage('/admin/time?tab=reports&start_date=2026-09-01&end_date=2026-09-21')

    expect(await screen.findByText('130.30h')).toBeInTheDocument()

    fireEvent.change(screen.getByLabelText('End Date'), { target: { value: '2026-12-31' } })

    await waitFor(() => {
      expect(apiMocks.getHoursReport).toHaveBeenLastCalledWith(expect.objectContaining({
        start_date: '2026-09-01',
        end_date: '2026-12-31',
      }))
    })
    expect(await screen.findByRole('alert')).toHaveTextContent('Unable to load report')
    expect(screen.queryByText('130.30h')).not.toBeInTheDocument()
  })

  it('does not let an older long-running report replace newer filter results', async () => {
    let resolveFirstReport: (value: { data: typeof successfulReport }) => void = () => undefined
    const firstReport = new Promise<{ data: typeof successfulReport }>((resolve) => {
      resolveFirstReport = resolve
    })
    const newerReport = {
      ...successfulReport,
      end_date: '2026-12-31',
      summary: { ...successfulReport.summary, total_hours: 55.5, entries_count: 12 },
    }
    apiMocks.getHoursReport
      .mockReturnValueOnce(firstReport)
      .mockResolvedValueOnce({ data: newerReport })

    renderPage()
    fireEvent.click(await screen.findByRole('button', { name: 'Reports' }))
    await waitFor(() => expect(apiMocks.getHoursReport).toHaveBeenCalledTimes(1))

    fireEvent.change(screen.getByLabelText('End Date'), { target: { value: '2026-12-31' } })
    expect(await screen.findByText('55.50h')).toBeInTheDocument()

    await act(async () => {
      resolveFirstReport({ data: successfulReport })
      await firstReport
    })

    expect(screen.getByText('55.50h')).toBeInTheDocument()
    expect(screen.queryByText('130.30h')).not.toBeInTheDocument()
  })

  it('opens a shareable reports URL with its period, status, and section restored', async () => {
    apiMocks.getHoursReport.mockResolvedValue({ data: successfulReport })

    renderPage('/admin/time?tab=reports&start_date=2026-01-25&end_date=2026-09-21&status=terminated&report_view=people')

    expect(await screen.findByRole('button', { name: /People/ })).toHaveAttribute('aria-current', 'page')
    await waitFor(() => expect(apiMocks.getHoursReport).toHaveBeenCalledWith(expect.objectContaining({
      start_date: '2026-01-25',
      end_date: '2026-09-21',
      status: 'terminated',
    })))
  })

  it('drops report URL filters the controls cannot show', async () => {
    apiMocks.getHoursReport.mockResolvedValue({ data: successfulReport })

    renderPage('/admin/time?tab=reports&start_date=2026-07-01&end_date=2026-07-31&service_type_id=3&time_category_id=9&period_type=quarter')

    await waitFor(() => expect(apiMocks.getHoursReport).toHaveBeenCalled())
    const params = apiMocks.getHoursReport.mock.calls[0][0]
    expect(params).toMatchObject({ service_type_id: 3 })
    expect(params).not.toHaveProperty('time_category_id')
    expect(params).not.toHaveProperty('period_type')
  })

  it('drops a task filter that has no category', async () => {
    apiMocks.getHoursReport.mockResolvedValue({ data: successfulReport })

    renderPage('/admin/time?tab=reports&start_date=2026-07-01&end_date=2026-07-31&service_task_id=7&time_category_id=9')

    await waitFor(() => expect(apiMocks.getHoursReport).toHaveBeenCalled())
    const params = apiMocks.getHoursReport.mock.calls[0][0]
    expect(params).not.toHaveProperty('service_task_id')
    expect(params).toMatchObject({ time_category_id: 9 })
  })

  it('restores category, task and period report filters from the URL', async () => {
    apiMocks.getHoursReport.mockResolvedValue({ data: successfulReport })

    renderPage('/admin/time?tab=reports&start_date=2026-07-01&end_date=2026-07-31&service_type_id=3&service_task_id=7&period_type=quarter&period_start=2026-07-01')

    await waitFor(() => expect(apiMocks.getHoursReport).toHaveBeenCalledWith(expect.objectContaining({
      service_type_id: 3,
      service_task_id: 7,
      period_type: 'quarter',
      period_start: '2026-07-01',
    })))
  })
})

const serviceTypes = [
  {
    id: 2,
    name: 'Payroll',
    description: null,
    color: null,
    position: 2,
    tasks: [
      { id: 21, name: 'Payroll Processing', description: null, position: 1 },
      { id: 22, name: 'Payroll Return Preparation', description: null, position: 2 },
    ],
  },
  {
    id: 1,
    name: 'Bookkeeping',
    description: null,
    color: null,
    position: 1,
    tasks: [
      { id: 12, name: 'Payroll Data Entry', description: null, position: 2 },
      { id: 11, name: 'Bank Reconciliation', description: null, position: 1 },
    ],
  },
]

const clientOptions = [
  { id: 5, name: "MoSa's", client_type: 'business', business_name: "MoSa's", first_name: 'Maria', last_name: 'Santos' },
  { id: 6, name: 'Jose Cruz', client_type: 'individual', business_name: null, first_name: 'Jose', last_name: 'Cruz' },
]

function emptyEntryResponse(entries: unknown[] = []) {
  return { data: { time_entries: entries, summary: { total_hours: 0, total_break_hours: 0, entry_count: entries.length } } }
}

describe('TimeTracking week view', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getTimeCategories.mockResolvedValue({ data: { time_categories: [] } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: true } } })
    apiMocks.getPendingApprovals.mockResolvedValue({ data: { summary: null } })
    apiMocks.getTimePeriodLockStatus.mockResolvedValue({ data: { locked: false, lock: null } })
    apiMocks.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: null } })
  })

  it('lists each line\'s client and time for a split entry, not "Internal" or the first line only', async () => {
    const line = (id: number, client: string, minutes: number) => ({
      id, position: id - 1, client: { id, name: client }, client_label: client, description: null, service_type: null, service_task: null,
      category_label: null, period_type: null, period_start: null, period_label: null, hours: minutes / 60, minutes,
    })
    apiMocks.getTimeEntries.mockResolvedValue(emptyEntryResponse([{
      id: 90, work_date: formatDateISO(new Date()), start_time: '08:00', end_time: '10:00', formatted_start_time: '8:00 AM', formatted_end_time: '10:00 AM',
      hours: 2, break_minutes: null, description: null, entry_method: 'manual', status: 'completed', approval_status: null, overtime_status: 'none',
      user: { id: 1, email: 'me@example.com', full_name: 'Me' }, client: { id: 1, name: "MoSa's" }, service_type: null, service_task: null,
      time_category: null, tax_return: null, breaks: [], locked_at: null, work_lines: [line(1, "MoSa's", 90), line(2, 'SCR', 30)],
    }]))
    renderPage('/admin/time')

    const card = await screen.findByRole('button', { name: /2h.*2 work lines: MoSa's, 1h 30m; SCR, 30m\./ })
    expect(card.tagName).toBe('BUTTON')
    expect(card).toHaveAttribute('type', 'button')
    expect(within(card).getAllByTestId('week-work-line').map((row) => row.textContent)).toEqual(["MoSa's, 1h 30m", 'SCR, 30m'])

    // Keyboard users reach it and open it like any button.
    card.focus()
    expect(card).toHaveFocus()
    fireEvent.click(card)
    expect(await screen.findByTestId('work-lines-editor')).toBeInTheDocument()
  })
})

describe('TimeTracking reports: split entries', () => {
  const reportLine = (id: number, client: string, category: string, minutes: number) => ({
    id, position: id - 1, client: { id, name: client }, client_label: client, description: `${client} work`,
    service_type: { id: id + 10, name: category, color: null }, service_task: null, category_label: category,
    period_type: null, period_start: null, period_label: null, total_hours: minutes / 60, regular_hours: minutes / 60, overtime_hours: 0, minutes,
  })
  const reportEntry = (lines: ReturnType<typeof reportLine>[], id = 55) => ({
    id, work_date: '2026-09-15', start_time: '08:00', end_time: '10:00', formatted_start_time: '8:00 AM', formatted_end_time: '10:00 AM',
    total_hours: 2, regular_hours: 2, overtime_hours: 0, break_minutes: 0, description: "MoSa's work; SCR work", entry_method: 'manual',
    approval_status: 'approved', approved_by: null, approved_at: null, overtime_status: null, overtime_approved_by: null, overtime_approved_at: null,
    locked_at: null, review_flags: [], time_category: null, client: { id: 1, name: "MoSa's" }, tax_return: null,
    service_type: { id: 11, name: 'Bookkeeping', color: null }, service_task: null, breaks: [], work_lines: lines,
  })
  const reportWith = (lines: ReturnType<typeof reportLine>[], extraEntries: ReturnType<typeof reportEntry>[] = []) => ({
    ...successfulReport,
    employees: [{
      id: 42, email: 'sam@example.com', first_name: 'Sam', last_name: 'Staff', display_name: 'Sam', full_name: 'Sam Staff', role: 'employee', status: 'active',
      total_hours: 2, regular_hours: 2, overtime_hours: 0, break_hours: 0, entries_count: 1, days_worked: 1, first_work_date: '2026-09-15', last_work_date: '2026-09-15',
      ready: true, issues: { pending_count: 0, denied_count: 0, pending_overtime_count: 0, denied_overtime_count: 0, open_clock_count: 0 },
      quality: successfulReport.quality, excluded_entries: [],
      days: [{ work_date: '2026-09-15', total_hours: 2, regular_hours: 2, overtime_hours: 0, break_hours: 0, entries: [reportEntry(lines), ...extraEntries] }],
      categories: [], clients: [], services: [], weeks: [],
    }],
  })

  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getTimeEntries.mockResolvedValue({ data: { time_entries: [], summary: { total_hours: 0, total_break_hours: 0, entry_count: 0 } } })
    apiMocks.getTimeCategories.mockResolvedValue({ data: { time_categories: [] } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: true } } })
    apiMocks.getPendingApprovals.mockResolvedValue({ data: { summary: null } })
    apiMocks.getTimePeriodLockStatus.mockResolvedValue({ data: { locked: false, lock: null } })
    apiMocks.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: null } })
  })

  it('forwards the report\'s work lines to the daily detail', async () => {
    apiMocks.getHoursReport.mockResolvedValue({ data: reportWith([reportLine(1, "MoSa's", 'Bookkeeping', 90), reportLine(2, 'SCR', 'Payroll', 30)]) })
    renderPage('/admin/time?tab=reports&start_date=2026-09-01&end_date=2026-09-21&report_view=daily')

    fireEvent.click(await screen.findByRole('button', { name: /Tue, Sep 15, 2026/ }))
    expect(screen.getByRole('list', { name: 'Work lines' })).toHaveTextContent("MoSa's · Bookkeeping — MoSa's work · 1h 30mSCR · Payroll — SCR work · 30m")
  })

  it('shows a client-filtered slice by its own line, and edits the whole saved entry', async () => {
    // Filtered to SCR: the entry-level client is still MoSa's (line 1).
    apiMocks.getHoursReport.mockResolvedValue({ data: reportWith([reportLine(2, 'SCR', 'Payroll', 30)]) })
    const saved = {
      ...reportEntry([]), hours: 2, status: 'completed', version: 7, user: { id: 42, email: 'sam@example.com', full_name: 'Sam Staff' },
      work_lines: [
        { ...reportLine(1, "MoSa's", 'Bookkeeping', 90), hours: 1.5 },
        { ...reportLine(2, 'SCR', 'Payroll', 30), hours: 0.5 },
      ],
    }
    apiMocks.getTimeEntry.mockResolvedValue({ data: { time_entry: saved } })
    renderPage('/admin/time?tab=reports&start_date=2026-09-01&end_date=2026-09-21&report_view=daily')

    const group = await screen.findByRole('button', { name: /Tue, Sep 15, 2026/ })
    expect(group).toHaveTextContent('Payroll · SCR')
    fireEvent.click(group)
    expect(screen.getByText('SCR · Payroll · manual')).toBeInTheDocument()
    expect(screen.getByText('SCR work')).toBeInTheDocument()

    fireEvent.click(screen.getByRole('button', { name: 'Edit entry' }))
    await waitFor(() => expect(apiMocks.getTimeEntry).toHaveBeenCalledWith(55))
    // The editor holds both saved lines, not the report's one-line slice.
    const editor = within(await screen.findByTestId('work-lines-editor'))
    expect(editor.getByLabelText('Line 1 comments')).toHaveValue("MoSa's work")
    expect(editor.getByLabelText('Line 2 comments')).toHaveValue('SCR work')

    // Saving sends the saved entry's version, so a concurrent change is caught.
    apiMocks.updateTimeEntry.mockResolvedValue({ data: { time_entry: {} } })
    fireEvent.change(editor.getByLabelText('Line 2 comments'), { target: { value: 'SCR work, filed' } })
    fireEvent.click(screen.getByRole('button', { name: 'Update' }))
    await waitFor(() => expect(apiMocks.updateTimeEntry).toHaveBeenCalled())
    const [id, payload, , options] = apiMocks.updateTimeEntry.mock.calls[0]
    expect(id).toBe(55)
    expect(options).toEqual({ expectedVersion: 7 })
    expect(payload.work_lines.map((line: { description: string }) => line.description)).toEqual(["MoSa's work", 'SCR work, filed'])
  })

  const deferred = <T,>() => {
    let resolve!: (value: T) => void
    const promise = new Promise<T>((done) => { resolve = done })
    return { promise, resolve }
  }
  const savedEntry = (id: number, client: string) => ({
    ...reportEntry([], id), hours: 2, status: 'completed', version: 1, user: { id: 42, email: 'sam@example.com', full_name: 'Sam Staff' },
    work_lines: [{ ...reportLine(1, client, 'Payroll', 120), hours: 2 }],
  })
  const openDaily = async (report: unknown) => {
    apiMocks.getHoursReport.mockResolvedValue({ data: report })
    renderPage('/admin/time?tab=reports&start_date=2026-09-01&end_date=2026-09-21&report_view=daily')
    fireEvent.click(await screen.findByRole('button', { name: /Tue, Sep 15, 2026/ }))
  }

  it('shows "Opening…" on that entry while it loads, then opens it', async () => {
    const pending = deferred<{ data: { time_entry: unknown } }>()
    apiMocks.getTimeEntry.mockReturnValue(pending.promise)
    await openDaily(reportWith([reportLine(1, "MoSa's", 'Bookkeeping', 120)]))

    fireEvent.click(screen.getByRole('button', { name: 'Edit entry' }))
    const opening = screen.getByRole('button', { name: 'Opening entry' })
    expect(opening).toBeDisabled()
    expect(opening).toHaveTextContent('Opening…')

    await act(async () => pending.resolve({ data: { time_entry: savedEntry(55, "MoSa's") } }))
    expect(await screen.findByTestId('work-lines-editor')).toBeInTheDocument()
    expect(screen.queryByText('Opening…')).not.toBeInTheDocument()
  })

  it('shows a failure inline on the entry, not above the page', async () => {
    apiMocks.getTimeEntry.mockResolvedValue({ error: 'This entry was deleted.' })
    await openDaily(reportWith([reportLine(1, "MoSa's", 'Bookkeeping', 120)]))

    fireEvent.click(screen.getByRole('button', { name: 'Edit entry' }))
    const alert = await screen.findByRole('alert')
    expect(alert).toHaveTextContent('This entry was deleted.')
    // On the card that was clicked.
    expect(alert.parentElement).toHaveTextContent("MoSa's · Bookkeeping")
    expect(screen.getByRole('button', { name: 'Edit entry' })).toBeEnabled()
    expect(screen.queryByTestId('work-lines-editor')).not.toBeInTheDocument()

    // A thrown request gets a message too.
    apiMocks.getTimeEntry.mockRejectedValue(new Error('offline'))
    fireEvent.click(screen.getByRole('button', { name: 'Edit entry' }))
    expect(await screen.findByText('Couldn’t open this entry. Check your connection and try again.')).toBeInTheDocument()
  })

  it('ignores a late response for an entry the user moved on from', async () => {
    const first = deferred<{ data?: { time_entry: unknown }; error?: string }>()
    const second = deferred<{ data?: { time_entry: unknown }; error?: string }>()
    apiMocks.getTimeEntry.mockImplementation((id: number) => (id === 55 ? first.promise : second.promise))
    const other = { ...reportEntry([reportLine(1, 'SCR', 'Payroll', 120)], 56), formatted_start_time: '1:00 PM', formatted_end_time: '3:00 PM' }
    await openDaily(reportWith([reportLine(1, "MoSa's", 'Bookkeeping', 120)], [other]))

    const [editA, editB] = screen.getAllByRole('button', { name: 'Edit entry' })
    fireEvent.click(editA)
    fireEvent.click(editB)
    await act(async () => second.resolve({ data: { time_entry: savedEntry(56, 'SCR') } }))
    const editor = within(await screen.findByTestId('work-lines-editor'))
    expect(editor.getByLabelText('Work comments')).toHaveValue('SCR work')

    // A's answer arrives late: it doesn't replace B, and a late failure shows no error.
    await act(async () => first.resolve({ data: { time_entry: savedEntry(55, "MoSa's") } }))
    expect(editor.getByLabelText('Work comments')).toHaveValue('SCR work')
    expect(screen.queryByRole('alert')).not.toBeInTheDocument()
  })

  it('drops a pending edit when the user leaves Reports and opens Log Time', async () => {
    const pending = deferred<{ data: { time_entry: unknown } }>()
    apiMocks.getTimeEntry.mockReturnValue(pending.promise)
    await openDaily(reportWith([reportLine(1, "MoSa's", 'Bookkeeping', 120)]))

    fireEvent.click(screen.getByRole('button', { name: 'Edit entry' }))
    fireEvent.click(screen.getByRole('button', { name: 'Time Entries' }))
    fireEvent.click(await screen.findByRole('button', { name: 'Log Time' }))
    const editor = within(await screen.findByTestId('work-lines-editor'))
    fireEvent.change(editor.getByLabelText('Work comments'), { target: { value: 'My new entry' } })

    await act(async () => pending.resolve({ data: { time_entry: savedEntry(55, "MoSa's") } }))
    expect(editor.getByLabelText('Work comments')).toHaveValue('My new entry')
    expect(screen.getByRole('button', { name: 'Save' })).toBeInTheDocument()
  })

  it('shows a split entry line by line in the employee drawer', async () => {
    apiMocks.getHoursReport.mockResolvedValue({ data: reportWith([reportLine(1, "MoSa's", 'Bookkeeping', 90), reportLine(2, 'SCR', 'Payroll', 30)]) })
    renderPage('/admin/time?tab=reports&start_date=2026-09-01&end_date=2026-09-21&report_view=people')

    fireEvent.click(await screen.findByRole('button', { name: /Sam Staff/ }))
    const day = await screen.findByText('Tue, Sep 15')
    fireEvent.click(day)
    const lines = await screen.findByRole('list', { name: 'Work lines' })
    expect(within(lines).getAllByRole('listitem').map((row) => row.textContent)).toEqual([
      "MoSa's · Bookkeeping — MoSa's work · 1h 30m",
      'SCR · Payroll — SCR work · 30m',
    ])
  })
})

describe('TimeTracking log time', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getTimeEntries.mockResolvedValue(emptyEntryResponse())
    apiMocks.getTimeCategories.mockResolvedValue({ data: { time_categories: [{ id: 9, name: 'Tax Prep', description: null }] } })
    apiMocks.getClientOptions.mockResolvedValue({ data: { clients: clientOptions } })
    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: serviceTypes } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })
    apiMocks.getPendingApprovals.mockResolvedValue({ data: { summary: null } })
    apiMocks.getTimePeriodLockStatus.mockResolvedValue({ data: { locked: false, lock: null } })
    apiMocks.createTimeEntry.mockResolvedValue({ data: { time_entry: {} } })
    apiMocks.updateTimeEntry.mockResolvedValue({ data: { time_entry: {} } })
    apiMocks.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: null } })
  })

  it('asks for the client, category, task, period and then comments, in the owner\'s order', async () => {
    renderPage('/admin/time')
    fireEvent.click(await screen.findByRole('button', { name: 'Log Time' }))

    const editor = within(await screen.findByTestId('work-lines-editor'))
    const labels = [
      editor.getByLabelText(/^Client/, { selector: 'select' }),
      editor.getByLabelText(/^Category/),
      editor.getByLabelText(/^Task/),
      editor.getByLabelText(/^Period/),
      editor.getByLabelText('Work comments'),
    ]
    labels.slice(1).forEach((element, index) => {
      expect(labels[index].compareDocumentPosition(element) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    })
    expect(editor.getByRole('option', { name: 'No client (unassigned)' })).toBeInTheDocument()
    // Legacy time categories are not offered for new entries.
    expect(editor.queryByRole('option', { name: /Tax Prep/ })).not.toBeInTheDocument()
    // Inputs are 16px on phones so iOS does not zoom.
    expect(editor.getByLabelText('Work comments').className).toContain('text-base')
  })

  it('lists businesses before individuals in the client picker', async () => {
    renderPage('/admin/time')
    fireEvent.click(await screen.findByRole('button', { name: 'Log Time' }))

    const clientSelect = await within(await screen.findByTestId('work-lines-editor')).findByLabelText(/^Client/, { selector: 'select' })
    await waitFor(() => expect(within(clientSelect).getAllByRole('option').map(option => option.textContent)).toEqual([
      'No client (unassigned)', "MoSa's", 'Jose Cruz',
    ]))
    expect(within(clientSelect).getAllByRole('group').map(group => group.getAttribute('label'))).toEqual(['Businesses', 'Individuals'])
  })

  it('submits the chosen client, category, task and period as one work line', async () => {
    renderPage('/admin/time')
    fireEvent.click(await screen.findByRole('button', { name: 'Log Time' }))
    const editor = within(await screen.findByTestId('work-lines-editor'))

    await waitFor(() => expect(editor.getAllByRole('option', { name: "MoSa's" }).length).toBeGreaterThan(0))
    fireEvent.change(editor.getByLabelText(/^Client/, { selector: 'select' }), { target: { value: '5' } })
    fireEvent.change(editor.getByLabelText(/^Category/), { target: { value: '1' } })
    fireEvent.change(editor.getByLabelText(/^Task/), { target: { value: '11' } })
    // The months listed depend on today's date; pick this month's option.
    const period = editor.getByLabelText(/^Period/) as HTMLSelectElement
    const thisMonth = within(within(period).getByRole('group', { name: 'Months' })).getAllByRole('option')[1] as HTMLOptionElement
    fireEvent.change(period, { target: { value: thisMonth.value } })
    fireEvent.change(editor.getByLabelText('Work comments'), { target: { value: 'July bank rec' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save' }))

    await waitFor(() => expect(apiMocks.createTimeEntry).toHaveBeenCalled())
    const payload = apiMocks.createTimeEntry.mock.calls[0][0]
    expect(payload.work_lines).toEqual([{
      client_id: 5, description: 'July bank rec', service_type_id: 1, service_task_id: 11,
      period_type: 'month', period_start: thisMonth.value.replace('month:', ''), minutes: 540,
    }])
    expect(payload).not.toHaveProperty('time_category_id')
  })

  it('puts a scheduled shift\'s notes into the first line\'s comments', async () => {
    renderPage('/admin/time?prefill=true&date=2026-11-20&start_time=08:00&end_time=12:00&notes=Payroll%20for%20SCR')

    const editor = within(await screen.findByTestId('work-lines-editor'))
    expect((editor.getByLabelText('Work comments') as HTMLTextAreaElement).value).toBe('Payroll for SCR')
  })

  it('shows and keeps the legacy category when editing an old entry', async () => {
    const legacyEntry = {
      id: 77,
      work_date: formatDateISO(new Date()),
      start_time: '09:00',
      end_time: '10:00',
      formatted_start_time: '9:00 AM',
      formatted_end_time: '10:00 AM',
      hours: 1,
      break_minutes: null,
      description: 'Old work',
      entry_method: 'manual',
      status: 'completed',
      approval_status: 'approved',
      overtime_status: 'none',
      approved_by: null,
      approval_note: null,
      locked_at: null,
      user: { id: 1, email: 'alice@example.com', display_name: 'Alice', full_name: 'Alice Smith' },
      time_category: { id: 9, name: 'Tax Prep' },
      client: { id: 6, name: 'Jose Cruz' },
      tax_return: null,
      service_type: null,
      service_task: null,
      period_type: null,
      period_start: null,
      period_label: null,
      breaks: [],
      work_lines: [{ id: 1, position: 0, client: { id: 6, name: 'Jose Cruz' }, client_label: 'Jose Cruz', description: 'Old work', service_type: null, service_task: null, category_label: 'Tax Prep (legacy)', period_type: null, period_start: null, period_label: null, hours: 1, minutes: 60 }],
    }
    apiMocks.getTimeEntries.mockResolvedValue(emptyEntryResponse([legacyEntry]))

    renderPage('/admin/time')
    expect(await screen.findByTitle(/Tax Prep \(legacy\)/)).toBeInTheDocument()
    fireEvent.click(screen.getByText('Jose Cruz'))

    const editor = within(await screen.findByTestId('work-lines-editor'))
    expect(screen.getByText(/Legacy category:/)).toBeInTheDocument()
    expect((editor.getByLabelText(/^Client/, { selector: 'select' }) as HTMLSelectElement).value).toBe('6')
    expect((editor.getByLabelText('Work comments') as HTMLInputElement).value).toBe('Old work')

    // Nothing changed: the modal closes without sending anything, so neither
    // the legacy category nor the clock times can be rewritten.
    fireEvent.click(screen.getByRole('button', { name: 'Update' }))
    await waitFor(() => expect(screen.queryByTestId('work-lines-editor')).not.toBeInTheDocument())
    expect(apiMocks.updateTimeEntry).not.toHaveBeenCalled()

    // A description-only edit sends just the work lines, no attendance fields.
    fireEvent.click(screen.getByText('Jose Cruz'))
    const reopened = within(await screen.findByTestId('work-lines-editor'))
    fireEvent.change(reopened.getByLabelText('Work comments'), { target: { value: 'Old work, filed' } })
    fireEvent.click(screen.getByRole('button', { name: 'Update' }))
    await waitFor(() => expect(apiMocks.updateTimeEntry).toHaveBeenCalled())
    const payload = apiMocks.updateTimeEntry.mock.calls[0][1]
    expect(Object.keys(payload)).toEqual(['work_lines'])
    expect(payload.work_lines).toEqual([expect.objectContaining({ client_id: 6, description: 'Old work, filed', minutes: 60 })])
  })

  it('shows the conflict panel when the entry changed elsewhere (409)', async () => {
    const entry = {
      id: 78, work_date: formatDateISO(new Date()), start_time: '09:00', end_time: '10:00', formatted_start_time: '9:00 AM', formatted_end_time: '10:00 AM',
      hours: 1, version: 3, break_minutes: null, description: 'Old work', entry_method: 'manual', status: 'completed', approval_status: 'approved',
      overtime_status: 'none', approved_by: null, approval_note: null, locked_at: null,
      user: { id: 1, email: 'alice@example.com', display_name: 'Alice', full_name: 'Alice Smith' },
      time_category: null, client: { id: 6, name: 'Jose Cruz' }, tax_return: null, service_type: null, service_task: null,
      period_type: null, period_start: null, period_label: null, breaks: [],
      work_lines: [{ id: 1, position: 0, client: { id: 6, name: 'Jose Cruz' }, client_label: 'Jose Cruz', description: 'Old work', service_type: null, service_task: null, category_label: null, period_type: null, period_start: null, period_label: null, hours: 1, minutes: 60 }],
    }
    apiMocks.getTimeEntries.mockResolvedValue(emptyEntryResponse([entry]))
    apiMocks.updateTimeEntry.mockResolvedValueOnce({ status: 409, code: 'version_conflict', error: 'Changed elsewhere' })
    apiMocks.getTimeEntry.mockResolvedValue({ data: { time_entry: { ...entry, version: 5, work_lines: [{ ...entry.work_lines[0], description: 'Saved in another tab' }] } } })

    renderPage('/admin/time')
    fireEvent.click(await screen.findByText('Jose Cruz'))
    const editor = within(await screen.findByTestId('work-lines-editor'))
    fireEvent.change(editor.getByLabelText('Work comments'), { target: { value: 'New note' } })
    fireEvent.click(screen.getByRole('button', { name: 'Update' }))

    const callsBefore = apiMocks.getTimeEntries.mock.calls.length
    expect(await screen.findByText('This entry was changed elsewhere after you opened it.')).toBeInTheDocument()
    expect(apiMocks.updateTimeEntry.mock.calls[0][3]).toEqual({ expectedVersion: 3 })
    // Refetched straight away: the entry list and the panel's "saved now" lines.
    await waitFor(() => expect(apiMocks.getTimeEntries.mock.calls.length).toBeGreaterThan(callsBefore))
    expect(apiMocks.getTimeEntry).toHaveBeenCalledWith(78)
    expect(await screen.findByLabelText('Lines saved now')).toHaveTextContent('Saved in another tab')
    expect(screen.getByRole('button', { name: 'Discard my lines' })).toBeInTheDocument()
  })

  it('shows the moved-to-Payroll 409 as an error instead of the version-conflict panel', async () => {
    const message = 'This time is on or after the date this person moved to Cornerstone Payroll. Record it in Payroll.'
    const entry = {
      id: 79, work_date: formatDateISO(new Date()), start_time: '09:00', end_time: '10:00', formatted_start_time: '9:00 AM', formatted_end_time: '10:00 AM',
      hours: 1, version: 3, break_minutes: null, description: 'Old work', entry_method: 'manual', status: 'completed', approval_status: 'approved',
      overtime_status: 'none', approved_by: null, approval_note: null, locked_at: null,
      user: { id: 1, email: 'alice@example.com', display_name: 'Alice', full_name: 'Alice Smith' },
      time_category: null, client: { id: 6, name: 'Jose Cruz' }, tax_return: null, service_type: null, service_task: null,
      period_type: null, period_start: null, period_label: null, breaks: [],
      work_lines: [{ id: 1, position: 0, client: { id: 6, name: 'Jose Cruz' }, client_label: 'Jose Cruz', description: 'Old work', service_type: null, service_task: null, category_label: null, period_type: null, period_start: null, period_label: null, hours: 1, minutes: 60 }],
    }
    apiMocks.getTimeEntries.mockResolvedValue(emptyEntryResponse([entry]))
    apiMocks.updateTimeEntry.mockResolvedValueOnce({ status: 409, code: 'timekeeping_moved_to_payroll', error: message })

    renderPage('/admin/time')
    fireEvent.click(await screen.findByText('Jose Cruz'))
    const editor = within(await screen.findByTestId('work-lines-editor'))
    fireEvent.change(editor.getByLabelText('Work comments'), { target: { value: 'New note' } })
    fireEvent.click(screen.getByRole('button', { name: 'Update' }))

    expect(await screen.findByText(message)).toBeInTheDocument()
    expect(screen.queryByText('This entry was changed elsewhere after you opened it.')).not.toBeInTheDocument()
    expect(apiMocks.getTimeEntry).not.toHaveBeenCalled()
  })

  it('names the calendar arrows for the current view', async () => {
    renderPage('/admin/time')

    // Phone and desktop each render their own pair; desktop opens on Week.
    expect(await screen.findAllByRole('button', { name: 'Previous week' })).toHaveLength(2)
    expect(screen.getAllByRole('button', { name: 'Next week' })).toHaveLength(2)
    fireEvent.click(screen.getAllByRole('button', { name: 'Day' })[0])
    expect(screen.getAllByRole('button', { name: 'Previous day' })).toHaveLength(2)
    expect(screen.getAllByRole('button', { name: 'Next day' })).toHaveLength(2)
  })

  it('shows a retry when categories or clients fail to load', async () => {
    apiMocks.getServiceTypes
      .mockResolvedValueOnce({ error: 'Server error' })
      .mockResolvedValueOnce({ data: { service_types: serviceTypes } })

    renderPage('/admin/time')

    const alert = await screen.findByRole('alert')
    expect(alert).toHaveTextContent("Couldn't load categories")
    fireEvent.click(within(alert).getByRole('button', { name: 'Try again' }))

    await waitFor(() => expect(screen.queryByRole('alert')).not.toBeInTheDocument())
    expect(apiMocks.getServiceTypes).toHaveBeenCalledTimes(2)
    // Clients loaded the first time and are not refetched.
    expect(apiMocks.getClientOptions).toHaveBeenCalledTimes(1)
  })
})

describe('TimeTracking unassigned time', () => {
  it('opens the entry editor from the Unassigned tab', async () => {
    vi.clearAllMocks()
    const entry = {
      id: 88, work_date: '2026-11-16', start_time: '09:00', end_time: '17:00', formatted_start_time: '9:00 AM', formatted_end_time: '5:00 PM',
      hours: 8, break_minutes: null, description: null, entry_method: 'clock', status: 'completed', approval_status: null,
      overtime_status: 'none', approved_by: null, approval_note: null, locked_at: null,
      user: { id: 2, email: 'sam@example.com', display_name: 'Sam', full_name: 'Sam Staff' },
      time_category: null, client: null, tax_return: null, service_type: null, service_task: null, breaks: [],
      work_lines: [{ id: 5, position: 0, client: null, client_label: 'Unassigned', description: null, minutes: 480, hours: 8 }],
      line_issues: [{ id: 5, missing: ['client'] }],
    }
    apiMocks.getTimeEntries.mockResolvedValue({ data: { time_entries: [], summary: { total_hours: 0, total_break_hours: 0, entry_count: 0 } } })
    apiMocks.getTimeCategories.mockResolvedValue({ data: { time_categories: [] } })
    apiMocks.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: true } } })
    apiMocks.getPendingApprovals.mockResolvedValue({ data: { summary: null } })
    apiMocks.getTimePeriodLockStatus.mockResolvedValue({ data: { locked: false, lock: null } })
    apiMocks.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: null } })
    apiMocks.getUnassignedTime.mockResolvedValue({ data: {
      time_entries: [entry],
      summary: { entry_count: 1, hours: 8, by_user: [], cutover_date: null },
      pagination: { current_page: 1, per_page: 50, total_count: 1, total_pages: 1 },
    } })

    renderPage('/admin/time?tab=unassigned')
    fireEvent.click(await screen.findByRole('button', { name: /^Fix Sam Staff/ }))

    expect(await screen.findByRole('heading', { name: 'Edit Time Entry' })).toBeInTheDocument()
  })
})

describe('TimeTracking calendar view on phones and wider screens', () => {
  const stubWidth = (phone: boolean) => {
    window.matchMedia = vi.fn().mockImplementation((query: string) => ({
      matches: phone && query === '(max-width: 639px)', media: query, onchange: null,
      addEventListener: vi.fn(), removeEventListener: vi.fn(), addListener: vi.fn(), removeListener: vi.fn(), dispatchEvent: vi.fn(),
    })) as unknown as typeof window.matchMedia
  }

  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getTimeEntries.mockResolvedValue({ data: { time_entries: [], summary: { total_hours: 0, total_break_hours: 0, entry_count: 0 } } })
    apiMocks.getTimeCategories.mockResolvedValue({ data: { time_categories: [] } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })
    apiMocks.getPendingApprovals.mockResolvedValue({ data: { summary: null } })
    apiMocks.getTimePeriodLockStatus.mockResolvedValue({ data: { locked: false, lock: null } })
  })

  afterEach(() => {
    // jsdom has no matchMedia of its own.
    delete (window as { matchMedia?: unknown }).matchMedia
  })

  it('opens on the Day view on a phone, where a week of columns does not fit', async () => {
    stubWidth(true)
    renderPage()

    const [dayToggle] = await screen.findAllByRole('button', { name: 'Day', pressed: true })
    expect(dayToggle).toBeInTheDocument()
    expect(screen.queryAllByRole('button', { name: 'Week', pressed: true })).toHaveLength(0)
    await waitFor(() => expect(apiMocks.getTimeEntries).toHaveBeenCalledWith(expect.objectContaining({ date: expect.any(String) })))
  })

  it('keeps the Week view on wider screens', async () => {
    stubWidth(false)
    renderPage()

    expect((await screen.findAllByRole('button', { name: 'Week', pressed: true })).length).toBeGreaterThan(0)
    expect(screen.queryAllByRole('button', { name: 'Day', pressed: true })).toHaveLength(0)
  })
})


describe('TimeTracking Payroll time handoff', () => {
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
  const oldEntry = {
    id: 5, work_date: '2026-12-01', hours: 4, status: 'completed', entry_method: 'manual', user: { id: 1, full_name: 'Moved Worker' },
    client: { id: 3, name: 'Old Client' }, tax_return: null, work_lines: [], breaks: [], description: 'Historic work',
  }

  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getTimeEntries.mockResolvedValue({ data: { time_entries: [oldEntry], summary: { total_hours: 4, total_break_hours: 0, entry_count: 1 } } })
    apiMocks.getTimeCategories.mockResolvedValue({ data: { time_categories: [] } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getClientOptions.mockResolvedValue({ data: { clients: [] } })
    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getPendingApprovals.mockResolvedValue({ data: { summary: null } })
    apiMocks.getTimePeriodLockStatus.mockResolvedValue({ data: { locked: false, lock: null } })
  })

  it('adds nothing when the rollout is off', async () => {
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({ data: { enabled: false, current_user_moved: false, moved_on: null, moved_workers: [], routes: null } })

    renderPage()

    expect(await screen.findByText('clock-card:normal')).toBeInTheDocument()
    await waitFor(() => expect(apiMocks.getTimekeepingHandoffStatus).toHaveBeenCalled())
    expect(screen.queryByRole('note')).not.toBeInTheDocument()
  })

  it('shows a moved worker the Payroll links, disables the Tax clock-in and keeps old time readable', async () => {
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
      data: {
        enabled: true, payroll_configured: true, current_user_moved: true, moved_on: '2026-12-15', moved_workers: [],
        routes: { clock: routes.clock, log_my_day: routes.log_my_day, work_summary: routes.work_summary, my_schedule: routes.my_schedule },
      },
    })

    renderPage()

    const note = await screen.findByRole('note', { name: 'Time moved to Payroll' })
    expect(within(note).getByRole('link', { name: /Payroll Clock/ })).toHaveAttribute('href', routes.clock)
    expect(within(note).getByRole('link', { name: /Log my day/ })).toHaveAttribute('href', routes.log_my_day)
    expect(await screen.findByText('clock-card:moved')).toBeInTheDocument()
    // Old Tax time keeps loading, and past dates stay open for entries.
    await waitFor(() => expect(apiMocks.getTimeEntries).toHaveBeenCalled())
    expect(screen.getByRole('button', { name: /Log Time/ })).toBeEnabled()
  })

  it('replaces Log my day with the Payroll link for a moved worker', async () => {
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
      data: { enabled: true, payroll_configured: true, current_user_moved: true, moved_on: '2026-12-15', moved_workers: [], routes: { log_my_day: routes.log_my_day, work_summary: routes.work_summary } },
    })

    renderPage('/admin/time?tab=day')

    const card = await screen.findByRole('note', { name: 'Log my day moved to Payroll' })
    expect(within(card).getByRole('link', { name: /Log my day/ })).toHaveAttribute('href', routes.log_my_day)
  })

  it('lets a worker who has not moved keep every Tax time screen', async () => {
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
      data: { enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null, moved_workers: [], routes: { clock: routes.clock } },
    })

    renderPage()

    expect(await screen.findByText('clock-card:normal')).toBeInTheDocument()
    await waitFor(() => expect(apiMocks.getTimekeepingHandoffStatus).toHaveBeenCalled())
    expect(screen.queryByRole('note')).not.toBeInTheDocument()
  })

  it('tells an admin who moved and links the Payroll review screens', async () => {
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: true } } })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
      data: {
        enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null,
        any_moved_workers: true, all_active_staff_moved: false,
        moved_workers: [{ user_id: 7, name: 'Maria Cruz', email: 'maria@example.com', moved_on: '2026-12-15' }],
        routes,
      },
    })

    renderPage()

    const note = await screen.findByRole('note', { name: 'Workers moved to Payroll' })
    expect(note).toHaveTextContent('Maria Cruz: Moved to Payroll on')
    expect(within(note).getByRole('link', { name: /Time review/ })).toHaveAttribute('href', routes.time_review)
    expect(within(note).getByRole('link', { name: /Staff hours report/ })).toHaveAttribute('href', routes.hours_report)
  })

  it('notes moved workers on a report range that includes their moved date', async () => {
    apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: true } } })
    apiMocks.getHoursReport.mockResolvedValue({ data: successfulReport })
    apiMocks.getTimekeepingHandoffStatus.mockResolvedValue({
      data: {
        enabled: true, payroll_configured: true, current_user_moved: false, moved_on: null,
        any_moved_workers: true, all_active_staff_moved: false,
        moved_workers: [{ user_id: 7, name: 'Maria Cruz', email: 'maria@example.com', moved_on: '2026-09-10' }],
        routes,
      },
    })

    renderPage('/admin/time?tab=reports&start_date=2026-09-01&end_date=2026-09-21')

    const note = await screen.findByRole('note', { name: 'Workers moved to Payroll' })
    await waitFor(() => expect(note).toHaveTextContent(/this range includes maria cruz/i))
    expect(screen.getAllByRole('note', { name: 'Workers moved to Payroll' })).toHaveLength(1)
  })

  describe('scheduled future moved_on', () => {
    const scheduled = '2999-01-05'
    const upcomingStatus = (extra = {}) => ({
      data: {
        enabled: true, payroll_configured: true, current_user_moved: false, moved_on: scheduled, moved_workers: [],
        routes: { clock: routes.clock, log_my_day: routes.log_my_day, work_summary: routes.work_summary }, ...extra,
      },
    })

    beforeEach(() => {
      apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })
      apiMocks.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: null } })
    })

    it('keeps the Tax clock-in usable and shows only a heads-up before the date arrives', async () => {
      apiMocks.getTimekeepingHandoffStatus.mockResolvedValue(upcomingStatus())

      renderPage()

      expect(await screen.findByRole('note', { name: 'Time moving to Payroll' })).toHaveTextContent(/moves to cornerstone payroll on/i)
      expect(screen.getByText('clock-card:normal')).toBeInTheDocument()
      expect(screen.queryByRole('note', { name: 'Time moved to Payroll' })).not.toBeInTheDocument()
    })

    it('keeps Log my day usable before the date arrives', async () => {
      apiMocks.getTimekeepingHandoffStatus.mockResolvedValue(upcomingStatus())

      renderPage('/admin/time?tab=day')

      await screen.findByRole('note', { name: 'Time moving to Payroll' })
      expect(screen.queryByRole('note', { name: 'Log my day moved to Payroll' })).not.toBeInTheDocument()
      expect(await screen.findByLabelText('Work client')).toBeInTheDocument()
    })

    it('lets the worker log today but stops the date input before the moved date', async () => {
      apiMocks.getTimekeepingHandoffStatus.mockResolvedValue(upcomingStatus())

      renderPage()
      await screen.findByRole('note', { name: 'Time moving to Payroll' })
      fireEvent.click(screen.getByRole('button', { name: /Log Time/ }))

      const dateInput = (await screen.findAllByDisplayValue(formatDateISO(new Date()))).find(el => (el as HTMLInputElement).type === 'date') as HTMLInputElement
      expect(dateInput).toBeDefined()
      expect(dateInput.max).toBe('2999-01-04')
    })
  })

  describe('a moved admin logging time for someone else', () => {
    const movedAdmin = {
      data: {
        enabled: true, payroll_configured: true, current_user_moved: true, moved_on: '2000-01-01',
        any_moved_workers: true, all_active_staff_moved: false,
        moved_workers: [{ user_id: 1, name: 'Admin Me', email: 'me@example.com', moved_on: '2000-01-01' }], routes,
      },
    }

    beforeEach(() => {
      apiMocks.getUsers.mockResolvedValue({ data: { users: [
        { id: 1, email: 'me@example.com', display_name: 'Admin Me', full_name: 'Admin Me', role: 'admin', is_active: true },
        { id: 2, email: 'kami@example.com', display_name: 'Kami', full_name: 'Kami Employee', role: 'employee', is_active: true },
      ] } })
      apiMocks.getWorkLineSuggestions.mockResolvedValue({ data: { recent_clients: [], descriptions_by_client: {}, work_details_required_from: null } })
      apiMocks.getTimekeepingHandoffStatus.mockResolvedValue(movedAdmin)
    })

    it('opens the Log Time form from a post-cutover day cell with no employee picked and no date cap', async () => {
      apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: true } } })

      renderPage('/admin/time')
      await screen.findByText('clock-card:moved')
      fireEvent.click(screen.getAllByRole('button', { name: '+ Add' })[0])

      const owner = (await screen.findByText('Entry Owner')).parentElement!.querySelector('select') as HTMLSelectElement
      expect(owner.value).toBe('')
      expect(screen.queryByText(/is recorded in Cornerstone Payroll/)).not.toBeInTheDocument()
      const dateInput = document.querySelector('input[type="date"]') as HTMLInputElement
      expect(dateInput.max).toBe('')
    })

    it('still turns a moved non-admin away from a post-cutover day cell', async () => {
      apiMocks.getCurrentUser.mockResolvedValue({ data: { user: { id: 1, is_admin: false } } })

      renderPage('/admin/time')
      await screen.findByText('clock-card:moved')
      fireEvent.click(screen.getAllByRole('button', { name: '+ Add' })[0])

      expect(await screen.findByText(/is recorded in Cornerstone Payroll/)).toBeInTheDocument()
      expect(document.querySelector('input[type="date"]')).toBeNull()
    })
  })
})
