import { render, screen, waitFor, fireEvent } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import OperationsPage from './Operations'

const apiMocks = vi.hoisted(() => ({
  getCurrentUser: vi.fn(),
  getPayrollChecklistBoard: vi.fn(),
  getPayrollChecklistPeriod: vi.fn(),
  createPayrollChecklistPeriod: vi.fn(),
  togglePayrollChecklistItem: vi.fn(),
  updatePayrollChecklistItem: vi.fn(),
  completePayrollChecklistPeriod: vi.fn(),
  reopenPayrollChecklistPeriod: vi.fn(),
  getPayrollChecklistRetirement: vi.fn(),
  retirePayrollChecklist: vi.fn(),
}))

vi.mock('../../lib/api', () => ({
  api: apiMocks,
}))

vi.mock('../../components/admin/PayrollChecklistRetirementModal', () => ({
  default: ({ clientName }: { clientName: string }) => (
    <div role="dialog" aria-label="Retire modal">{clientName}</div>
  ),
}))

function renderPage() {
  return render(
    <MemoryRouter>
      <OperationsPage />
    </MemoryRouter>
  )
}

describe('OperationsPage', () => {
  beforeEach(() => {
    vi.clearAllMocks()

    apiMocks.getCurrentUser.mockResolvedValue({
      data: {
        user: {
          id: 1,
          full_name: 'Dafne Admin',
          is_admin: true,
          is_staff: true,
        },
      },
    })

    apiMocks.getPayrollChecklistBoard.mockResolvedValue({
      data: {
        periods: [
          {
            start: '2026-02-01',
            end: '2026-02-14',
            label: 'Feb 1–14',
          },
        ],
        payroll_checklist_retirement_enabled: true,
        rows: [
          {
            client_id: 301,
            client_name: 'Acme Co',
            cells: [
              {
                period_start: '2026-02-01',
                period_end: '2026-02-14',
                checklist_period_id: 101,
                done_count: 1,
                total_count: 3,
                status: 'open',
              },
            ],
          },
        ],
        retired_clients: [
          {
            client_id: 401,
            client_name: 'Harbor Finch LLC',
            retirement: {
              id: 77,
              client_id: 401,
              retired_at: '2026-12-06T10:00:00Z',
              retired_by: { id: 1, name: 'Dafne Admin' },
              c03_verified_at: '2026-12-06T09:30:00Z',
              c03_verified_by: 'Dafne Admin',
              c03_verification_reference: 'C03-HF-LIVE-88',
              payroll_company_id: '88',
              payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox?client=88',
              payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
              notes: null,
              open_cycles_disposition: [],
              open_cycles_accounted_count: 1,
              transferred_steps_count: 2,
              completed_at_handoff_steps_count: 0,
            },
            historical_periods_count: 1,
            historical_periods: [
              {
                checklist_period_id: 201,
                cycle_label: 'Payroll Period Checklist (Jan 18 - Jan 31, 2026)',
                period_start: '2026-01-18',
                period_end: '2026-01-31',
                label: 'Jan 18–Jan 31',
                done_count: 4,
                total_count: 6,
                status: 'transferred',
              },
            ],
          },
        ],
        handoff_summary: {
          pending_count: 1,
          retired_count: 1,
          payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox',
          payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
        },
      },
    })

    apiMocks.getPayrollChecklistPeriod.mockResolvedValue({
      data: {
        period: {
          id: 101,
          client_id: 301,
          client_name: 'Acme Co',
          start: '2026-02-01',
          end: '2026-02-14',
          pay_date: null,
          status: 'open',
          done_count: 1,
          total_count: 3,
        },
        items: [
          {
            id: 9001,
            key: 'get_hours',
            label: 'Get hours from client',
            position: 1,
            required: true,
            done: false,
            completed_at: null,
            completed_by: null,
            note: '',
            proof_url: null,
            handoff_disposition: null,
          },
        ],
        read_only: false,
        retirement: null,
        cycle_disposition: null,
      },
    })

    apiMocks.togglePayrollChecklistItem.mockResolvedValue({ data: { item: {} } })
    apiMocks.updatePayrollChecklistItem.mockResolvedValue({ data: { item: {} } })
    apiMocks.createPayrollChecklistPeriod.mockResolvedValue({ data: { period: { id: 102 } } })
    apiMocks.completePayrollChecklistPeriod.mockResolvedValue({ data: { period: { id: 101, status: 'completed' } } })
    apiMocks.reopenPayrollChecklistPeriod.mockResolvedValue({ data: { period: { id: 101, status: 'open' } } })
  })

  it('renders active pending clients alongside moved retired clients and Payroll Run Board pointers', async () => {
    renderPage()

    await waitFor(() => {
      expect(screen.getByText('Acme Co')).toBeInTheDocument()
      expect(screen.getByText('Harbor Finch LLC')).toBeInTheDocument()
    })
    expect(screen.getByText('1/3')).toBeInTheDocument()
    expect(screen.getByText('1 pending in Tax')).toBeInTheDocument()
    expect(screen.getByText('1 moved to Payroll Run Board')).toBeInTheDocument()
    expect(screen.getByText(/C03-HF-LIVE-88/)).toBeInTheDocument()

    const payrollLinks = screen.getAllByRole('link', { name: /Open Payroll Run Board \(opens in new tab\)/i })
    expect(payrollLinks.some(link => link.getAttribute('href') === 'https://payroll.cornerstone.example/app/client-inbox?client=88')).toBe(true)
    for (const link of payrollLinks) {
      expect(link).toHaveAttribute('rel', 'noopener noreferrer')
      expect(link).toHaveAttribute('target', '_blank')
    }

    // Non-payroll / Daily Task Board continuity link stays accessible
    const dailyTaskLink = screen.getByRole('link', { name: /Daily Task Board/i })
    expect(dailyTaskLink).toHaveAttribute('href', '/admin/tasks')
    expect(screen.getByText(/non-payroll operations and Daily Tasks stay active in Tax/i)).toBeInTheDocument()
  })

  it('lets admins open the retirement modal while the feature is enabled', async () => {
    renderPage()

    const retireButtons = await screen.findAllByRole('button', { name: 'Retire to Payroll' })
    expect(retireButtons).toHaveLength(1)
    expect(screen.queryByRole('dialog', { name: 'Retire modal' })).not.toBeInTheDocument()

    fireEvent.click(retireButtons[0])
    expect(screen.getByRole('dialog', { name: 'Retire modal' })).toHaveTextContent('Acme Co')
  })

  describe('while PAYROLL_CHECKLIST_RETIREMENT_ENABLED is OFF', () => {
    function mockBoardWithFlag(flag: boolean | undefined) {
      const board = {
        periods: [{ start: '2026-02-01', end: '2026-02-14', label: 'Feb 1–14' }],
        rows: [
          {
            client_id: 301,
            client_name: 'Acme Co',
            cells: [
              {
                period_start: '2026-02-01',
                period_end: '2026-02-14',
                checklist_period_id: 901,
                status: 'open',
                done_count: 1,
                total_count: 3,
              },
            ],
          },
        ],
        // Even if the board payload carried retirement data, a disabled feature must not render it.
        retired_clients: [
          {
            client_id: 401,
            client_name: 'Harbor Finch LLC',
            retirement: {
              id: 77,
              client_id: 401,
              retired_at: '2026-12-06T10:00:00Z',
              retired_by: { id: 1, name: 'Dafne Admin' },
              c03_verified_at: '2026-12-06T09:30:00Z',
              c03_verified_by: 'Dafne Admin',
              c03_verification_reference: 'C03-HF-LIVE-88',
              payroll_company_id: '88',
              payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox?client=88',
              payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
              notes: null,
              open_cycles_disposition: [],
              open_cycles_accounted_count: 0,
              transferred_steps_count: 0,
              completed_at_handoff_steps_count: 0,
            },
            historical_periods_count: 0,
            historical_periods: [],
          },
        ],
        handoff_summary: {
          pending_count: 1,
          retired_count: 1,
          payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox',
          payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
        },
        ...(flag === undefined ? {} : { payroll_checklist_retirement_enabled: flag }),
      }
      apiMocks.getPayrollChecklistBoard.mockResolvedValue({ data: board })
    }

    it.each([
      ['false', false],
      ['missing (unknown)', undefined],
    ])('renders no retire button, modal, moved-clients section, or handoff chrome when the flag is %s', async (_label, flag) => {
      mockBoardWithFlag(flag)
      renderPage()

      await waitFor(() => {
        expect(screen.getByText('Acme Co')).toBeInTheDocument()
      })

      expect(screen.queryByRole('button', { name: 'Retire to Payroll' })).not.toBeInTheDocument()
      expect(screen.queryByRole('dialog', { name: 'Retire modal' })).not.toBeInTheDocument()
      expect(screen.queryByText('Harbor Finch LLC')).not.toBeInTheDocument()
      expect(screen.queryByText(/Moved to Payroll Run Board/i)).not.toBeInTheDocument()
      expect(screen.queryByText(/pending in Tax/i)).not.toBeInTheDocument()
      expect(screen.queryByRole('link', { name: /Open Payroll Run Board/i })).not.toBeInTheDocument()
      expect(screen.getByText('Rows are clients, columns are payroll periods. Click any cell to check off steps.')).toBeInTheDocument()
      // The board itself stays fully usable
      expect(screen.getByText('1/3')).toBeInTheDocument()
      expect(screen.getByRole('link', { name: /Daily Task Board/i })).toHaveAttribute('href', '/admin/tasks')
    })

    it('fails closed (no retire button) while the board is still loading', async () => {
      apiMocks.getPayrollChecklistBoard.mockReturnValue(new Promise(() => {}))
      renderPage()

      await waitFor(() => {
        expect(apiMocks.getCurrentUser).toHaveBeenCalled()
      })
      expect(screen.queryByRole('button', { name: 'Retire to Payroll' })).not.toBeInTheDocument()
      expect(screen.queryByRole('dialog', { name: 'Retire modal' })).not.toBeInTheDocument()
    })
  })

  it('rejects unsafe javascript: URLs and renders non-link fallback text', async () => {
    apiMocks.getPayrollChecklistBoard.mockResolvedValueOnce({
      data: {
        periods: [{ start: '2026-02-01', end: '2026-02-14', label: 'Feb 1–14' }],
        payroll_checklist_retirement_enabled: true,
        rows: [],
        retired_clients: [
          {
            client_id: 401,
            client_name: 'Harbor Finch LLC',
            retirement: {
              id: 77,
              client_id: 401,
              retired_at: '2026-12-06T10:00:00Z',
              retired_by: { id: 1, name: 'Dafne Admin' },
              c03_verified_at: '2026-12-06T09:30:00Z',
              c03_verified_by: 'Dafne Admin',
              c03_verification_reference: 'C03-UNSAFE-URL',
              payroll_company_id: '88',
              payroll_run_board_url: 'javascript:alert(1)',
              payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
              notes: null,
              open_cycles_disposition: [],
              open_cycles_accounted_count: 0,
              transferred_steps_count: 0,
              completed_at_handoff_steps_count: 0,
            },
            historical_periods_count: 0,
            historical_periods: [],
          },
        ],
        handoff_summary: {
          pending_count: 0,
          retired_count: 1,
          payroll_run_board_url: 'javascript:alert(2)',
          payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
        },
      },
    })

    renderPage()

    await waitFor(() => {
      expect(screen.getByText('Harbor Finch LLC')).toBeInTheDocument()
    })

    expect(screen.queryByRole('link', { name: /Open Payroll Run Board/i })).not.toBeInTheDocument()
    expect(document.querySelector('a[href^="javascript:"]')).toBeNull()
    expect(screen.getAllByText('Cornerstone Payroll → Client Inbox → Payroll Run Board').length).toBeGreaterThanOrEqual(2)
    expect(screen.getByRole('link', { name: /Daily Task Board/i })).toHaveAttribute('href', '/admin/tasks')
  })

  it('reloads board and period and displays Payroll Run Board banner on stale-tab 409 payroll_checklist_retired', async () => {
    apiMocks.togglePayrollChecklistItem.mockResolvedValueOnce({
      status: 409,
      code: 'payroll_checklist_retired',
      error: 'Payroll checklist has been retired for this client; manage payroll runs in Cornerstone Payroll Run Board',
      payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox?client=301',
      payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
    })

    renderPage()

    await waitFor(() => {
      expect(screen.getByText('1/3')).toBeInTheDocument()
    })

    fireEvent.click(screen.getByText('1/3'))
    await waitFor(() => {
      expect(screen.getByRole('checkbox')).toBeInTheDocument()
    })

    fireEvent.click(screen.getByRole('checkbox'))

    await waitFor(() => {
      expect(apiMocks.getPayrollChecklistBoard).toHaveBeenCalledTimes(2)
      expect(apiMocks.getPayrollChecklistPeriod).toHaveBeenCalledTimes(2)
      expect(screen.getAllByRole('alert').length).toBeGreaterThanOrEqual(1)
    })

    const conflictLinks = screen.getAllByRole('link', { name: /Open Payroll Run Board \(opens in new tab\)/i })
    expect(
      conflictLinks.some(
        link =>
          link.getAttribute('href') === 'https://payroll.cornerstone.example/app/client-inbox?client=301' &&
          link.getAttribute('rel') === 'noopener noreferrer'
      )
    ).toBe(true)
  })

  it('opens period drawer and shows writable checklist steps for pending clients', async () => {
    renderPage()

    await waitFor(() => {
      expect(screen.getByText('1/3')).toBeInTheDocument()
    })

    fireEvent.click(screen.getByText('1/3'))
    await waitFor(() => {
      expect(apiMocks.getPayrollChecklistPeriod).toHaveBeenCalledWith(101)
      expect(screen.getByText(/Get hours from client/i)).toBeInTheDocument()
      expect(screen.getByRole('checkbox')).toBeInTheDocument()
      expect(screen.getByRole('button', { name: 'Mark Period Complete' })).toBeInTheDocument()
    })
  })

  it('opens retired client historical periods in strictly read-only mode with handoff disposition and no write controls', async () => {
    apiMocks.getPayrollChecklistPeriod.mockResolvedValueOnce({
      data: {
        period: {
          id: 201,
          client_id: 401,
          client_name: 'Harbor Finch LLC',
          start: '2026-01-18',
          end: '2026-01-31',
          pay_date: null,
          status: 'transferred',
          done_count: 1,
          total_count: 2,
        },
        items: [
          {
            id: 9101,
            key: 'get_hours',
            label: 'Get hours from client',
            position: 1,
            required: true,
            done: true,
            completed_at: '2026-01-20T10:00:00Z',
            completed_by: { id: 1, name: 'Dafne Admin' },
            note: 'Received on time',
            proof_url: null,
            handoff_disposition: null,
          },
          {
            id: 9102,
            key: 'deliver_payroll_checks',
            label: 'Deliver payroll checks to client',
            position: 6,
            required: true,
            done: false,
            completed_at: null,
            completed_by: null,
            note: null,
            proof_url: null,
            handoff_disposition: {
              operation_task_id: 9102,
              title: 'Deliver payroll checks to client',
              position: 6,
              previous_status: 'not_started',
              disposition: 'transferred_to_c03',
              c03_step_key: 'deliver_payroll_checks',
              c03_label: 'Deliver payroll checks to client (deliver_payroll_checks)',
              owner: 'Kami Staff',
              proof: 'C-03 fulfillment step #512',
              note: 'Tracked in Payroll',
            },
          },
        ],
        read_only: true,
        retirement: {
          id: 77,
          client_id: 401,
          retired_at: '2026-12-06T10:00:00Z',
          retired_by: { id: 1, name: 'Dafne Admin' },
          c03_verified_at: '2026-12-06T09:30:00Z',
          c03_verified_by: 'Dafne Admin',
          c03_verification_reference: 'C03-HF-LIVE-88',
          payroll_company_id: '88',
          payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox?client=88',
          payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
          notes: null,
          open_cycles_disposition: [],
          open_cycles_accounted_count: 1,
          transferred_steps_count: 1,
          completed_at_handoff_steps_count: 0,
        },
        cycle_disposition: null,
      },
    })

    renderPage()

    await waitFor(() => {
      expect(screen.getByText(/Jan 18–Jan 31/)).toBeInTheDocument()
    })

    fireEvent.click(screen.getByText(/Jan 18–Jan 31/))

    await waitFor(() => {
      expect(apiMocks.getPayrollChecklistPeriod).toHaveBeenCalledWith(201)
      expect(screen.getByText(/Read-only historical record — moved to Payroll Run Board/i)).toBeInTheDocument()
      expect(screen.getByText(/Owner: Kami Staff · Proof: C-03 fulfillment step #512/)).toBeInTheDocument()
    })

    expect(apiMocks.createPayrollChecklistPeriod).not.toHaveBeenCalled()
    expect(screen.queryByRole('checkbox')).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Mark Period Complete' })).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Reopen Period' })).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Create Next Period' })).not.toBeInTheDocument()
  })

  it('auto-creates a period when clicking an empty cell for a pending client', async () => {
    apiMocks.getPayrollChecklistBoard
      .mockResolvedValueOnce({
        data: {
          periods: [
            {
              start: '2026-02-01',
              end: '2026-02-14',
              label: 'Feb 1–14',
            },
          ],
          rows: [
            {
              client_id: 301,
              client_name: 'Acme Co',
              cells: [
                {
                  period_start: '2026-02-01',
                  period_end: '2026-02-14',
                  checklist_period_id: null,
                  done_count: 0,
                  total_count: 3,
                  status: 'open',
                },
              ],
            },
          ],
        },
      })
      .mockResolvedValue({
        data: {
          periods: [
            {
              start: '2026-02-01',
              end: '2026-02-14',
              label: 'Feb 1–14',
            },
          ],
          rows: [
            {
              client_id: 301,
              client_name: 'Acme Co',
              cells: [
                {
                  period_start: '2026-02-01',
                  period_end: '2026-02-14',
                  checklist_period_id: 102,
                  done_count: 0,
                  total_count: 3,
                  status: 'open',
                },
              ],
            },
          ],
        },
      })

    renderPage()

    await waitFor(() => {
      expect(screen.getByText('0/3')).toBeInTheDocument()
    })

    fireEvent.click(screen.getByText('0/3'))

    await waitFor(() => {
      expect(apiMocks.createPayrollChecklistPeriod).toHaveBeenCalledWith({
        client_id: 301,
        start: '2026-02-01',
        end: '2026-02-14',
      })
      expect(apiMocks.getPayrollChecklistPeriod).toHaveBeenCalledWith(102)
    })
  })

  it('refreshes board when range button clicked', async () => {
    renderPage()

    await waitFor(() => {
      expect(apiMocks.getPayrollChecklistBoard).toHaveBeenCalled()
    })

    fireEvent.click(screen.getByRole('button', { name: 'Refresh Board' }))

    await waitFor(() => {
      expect(apiMocks.getPayrollChecklistBoard).toHaveBeenCalledTimes(2)
    })
  })

  it('creates next period from drawer quick action', async () => {
    renderPage()

    await waitFor(() => {
      expect(screen.getByText('1/3')).toBeInTheDocument()
    })

    fireEvent.click(screen.getByText('1/3'))

    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Create Next Period' })).toBeInTheDocument()
    })

    fireEvent.click(screen.getByRole('button', { name: 'Create Next Period' }))

    await waitFor(() => {
      expect(apiMocks.createPayrollChecklistPeriod).toHaveBeenCalledWith({
        client_id: 301,
        start: '2026-02-15',
        end: '2026-02-28',
      })
    })
  })

  it('toggles compact mode label', async () => {
    renderPage()

    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Compact Mode' })).toBeInTheDocument()
    })

    fireEvent.click(screen.getByRole('button', { name: 'Compact Mode' }))
    expect(screen.getByRole('button', { name: 'Standard Mode' })).toBeInTheDocument()
  })
})
