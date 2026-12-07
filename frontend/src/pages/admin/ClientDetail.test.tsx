import { render, screen, waitFor, fireEvent } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import ClientDetailPage from './ClientDetail'

const apiMocks = vi.hoisted(() => ({
  getServiceTypes: vi.fn(),
  getClient: vi.fn(),
  getAuditLogs: vi.fn(),
  getCurrentUser: vi.fn(),
  getOperationTemplates: vi.fn(),
  getClientOperationAssignments: vi.fn(),
  getClientOperationCycles: vi.fn(),
  getOperationCycle: vi.fn(),
  createClientOperationAssignment: vi.fn(),
  updateClientOperationAssignment: vi.fn(),
  generateOperationCycle: vi.fn(),
  getOperationTemplateTasks: vi.fn(),
}))

vi.mock('../../lib/api', () => ({
  api: apiMocks,
}))

vi.mock('../../components/ui/MotionComponents', () => ({
  FadeUp: ({ children }: { children: React.ReactNode }) => <>{children}</>,
}))

vi.mock('../../components/admin/PrintableIntakeForm', () => ({
  default: () => <div data-testid="printable-intake" />,
}))

vi.mock('../../components/admin/NewTaxReturnModal', () => ({
  default: () => null,
}))

vi.mock('../../components/admin/IntakeReviewPanel', () => ({
  default: () => null,
}))

vi.mock('../../components/admin/PayrollChecklistRetirementModal', () => ({
  default: ({ clientName }: { clientName: string }) => (
    <div role="dialog" aria-label="Retire modal">{clientName}</div>
  ),
}))

function buildClient(overrides: Record<string, unknown> = {}) {
  return {
    id: 401,
    first_name: 'Harbor',
    last_name: 'Finch',
    full_name: 'Harbor Finch',
    date_of_birth: '1980-01-01',
    email: 'harbor@example.com',
    phone: '671-555-0100',
    mailing_address: '123 Marine Corps Dr',
    filing_status: 'single',
    is_new_client: false,
    has_prior_year_return: true,
    changes_from_prior_year: '',
    spouse_name: '',
    spouse_dob: '',
    denied_eic_actc: false,
    denied_eic_actc_year: null,
    has_crypto_transactions: false,
    wants_direct_deposit: false,
    client_type: 'business',
    business_name: 'Harbor Finch LLC',
    is_service_only: false,
    archived_at: null,
    has_portal_access: false,
    portal_invite_pending: false,
    payroll_checklist_retirement: null,
    payroll_checklist_retirement_enabled: true,
    intake_reviews: [],
    service_types: [],
    contacts: [],
    created_at: '2026-01-01T00:00:00Z',
    updated_at: '2026-01-01T00:00:00Z',
    dependents: [],
    tax_returns: [],
    ...overrides,
  }
}

const retiredSummary = {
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
}

function renderClientDetail() {
  return render(
    <MemoryRouter initialEntries={['/admin/clients/401']}>
      <Routes>
        <Route path="/admin/clients/:id" element={<ClientDetailPage />} />
      </Routes>
    </MemoryRouter>
  )
}

describe('ClientDetailPage payroll checklist retirement', () => {
  beforeEach(() => {
    vi.clearAllMocks()

    apiMocks.getServiceTypes.mockResolvedValue({ data: { service_types: [] } })
    apiMocks.getAuditLogs.mockResolvedValue({ data: { audit_logs: [] } })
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
    apiMocks.getOperationTemplates.mockResolvedValue({
      data: {
        operation_templates: [
          { id: 10, name: 'Payroll Period Checklist', category: 'payroll', is_active: true },
          { id: 11, name: 'Monthly Bookkeeping', category: 'bookkeeping', is_active: true },
        ],
      },
    })
    apiMocks.getClientOperationAssignments.mockResolvedValue({
      data: {
        assignments: [
          {
            id: 50,
            client_id: 401,
            operation_template_id: 10,
            operation_template_name: 'Payroll Period Checklist',
            operation_template_category: 'payroll',
            payroll_retired: false,
            auto_generate: true,
            assignment_status: 'active',
            starts_on: '2026-01-01',
            ends_on: null,
            excluded_template_task_ids: [],
            created_by_id: 1,
            created_at: '2026-01-01T00:00:00Z',
            updated_at: '2026-01-01T00:00:00Z',
          },
        ],
      },
    })
    apiMocks.getClientOperationCycles.mockResolvedValue({
      data: {
        operation_cycles: [
          {
            id: 300,
            client_id: 401,
            operation_template_id: 10,
            operation_template_name: 'Payroll Period Checklist',
            operation_template_category: 'payroll',
            cycle_label: 'Payroll Period Checklist (Dec 1 - Dec 14, 2026)',
            period_start: '2026-12-01',
            period_end: '2026-12-14',
            status: 'active',
            read_only: false,
          },
        ],
      },
    })
    apiMocks.getOperationCycle.mockResolvedValue({
      data: {
        operation_cycle: {
          id: 300,
          client_id: 401,
          operation_template_id: 10,
          operation_template_name: 'Payroll Period Checklist',
          operation_template_category: 'payroll',
          cycle_label: 'Payroll Period Checklist (Dec 1 - Dec 14, 2026)',
          period_start: '2026-12-01',
          period_end: '2026-12-14',
          status: 'active',
          read_only: false,
          tasks: [
            { id: 1, title: 'Get hours', status: 'done' },
            { id: 2, title: 'Calculate payroll', status: 'not_started' },
          ],
        },
      },
    })
    apiMocks.getClient.mockResolvedValue({ data: { client: buildClient() } })
  })

  it('renders retired banner and read-only cycle link with safe external URL attributes', async () => {
    apiMocks.getClient.mockResolvedValue({
      data: { client: buildClient({ payroll_checklist_retirement: retiredSummary }) },
    })
    apiMocks.getClientOperationAssignments.mockResolvedValue({
      data: {
        assignments: [
          {
            id: 50,
            client_id: 401,
            operation_template_id: 10,
            operation_template_name: 'Payroll Period Checklist',
            operation_template_category: 'payroll',
            payroll_retired: true,
            auto_generate: false,
            assignment_status: 'paused',
            starts_on: '2026-01-01',
            ends_on: '2026-12-06',
            excluded_template_task_ids: [],
            created_by_id: 1,
            created_at: '2026-01-01T00:00:00Z',
            updated_at: '2026-12-06T00:00:00Z',
          },
        ],
      },
    })
    apiMocks.getOperationCycle.mockResolvedValue({
      data: {
        operation_cycle: {
          id: 300,
          client_id: 401,
          operation_template_id: 10,
          operation_template_name: 'Payroll Period Checklist',
          operation_template_category: 'payroll',
          cycle_label: 'Payroll Period Checklist (Dec 1 - Dec 14, 2026)',
          period_start: '2026-12-01',
          period_end: '2026-12-14',
          status: 'cancelled',
          read_only: true,
          tasks: [{ id: 1, title: 'Get hours', status: 'done' }],
        },
      },
    })

    renderClientDetail()

    await waitFor(() => {
      expect(screen.getByText('Payroll Checklist Retired')).toBeInTheDocument()
      expect(screen.getByText(/Moved to Cornerstone Payroll Run Board on/i)).toBeInTheDocument()
      expect(screen.getByText(/C03-HF-LIVE-88/)).toBeInTheDocument()
      expect(screen.getAllByRole('link', { name: /Open Payroll Run Board \(opens in new tab\)/i })).toHaveLength(2)
    })

    const externalLinks = screen.getAllByRole('link', { name: /Open Payroll Run Board \(opens in new tab\)/i })
    for (const link of externalLinks) {
      expect(link).toHaveAttribute('href', 'https://payroll.cornerstone.example/app/client-inbox?client=88')
      expect(link).toHaveAttribute('rel', 'noopener noreferrer')
      expect(link).toHaveAttribute('target', '_blank')
    }
    expect(screen.queryByRole('button', { name: 'Retire Payroll Checklist' })).not.toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'Open Payroll Checklist Board' })).not.toBeInTheDocument()
  })

  it('rejects unsafe javascript: payroll_run_board_url and renders non-link fallback text', async () => {
    apiMocks.getClient.mockResolvedValue({
      data: {
        client: buildClient({
          payroll_checklist_retirement: {
            ...retiredSummary,
            payroll_run_board_url: 'javascript:alert(1)',
          },
        }),
      },
    })
    apiMocks.getOperationCycle.mockResolvedValue({
      data: {
        operation_cycle: {
          id: 300,
          client_id: 401,
          operation_template_id: 10,
          operation_template_name: 'Payroll Period Checklist',
          operation_template_category: 'payroll',
          cycle_label: 'Payroll Period Checklist (Dec 1 - Dec 14, 2026)',
          period_start: '2026-12-01',
          period_end: '2026-12-14',
          status: 'cancelled',
          read_only: true,
          tasks: [{ id: 1, title: 'Get hours', status: 'done' }],
        },
      },
    })

    renderClientDetail()

    await waitFor(() => {
      expect(screen.getByText('Payroll Checklist Retired')).toBeInTheDocument()
      expect(screen.getByText(/Checklist Steps for/i)).toBeInTheDocument()
      expect(screen.getAllByText('Cornerstone Payroll → Client Inbox → Payroll Run Board').length).toBeGreaterThanOrEqual(2)
    })

    expect(screen.queryByRole('link', { name: /Open Payroll Run Board/i })).not.toBeInTheDocument()
    expect(document.querySelector('a[href^="javascript:"]')).toBeNull()
  })

  it('hides Retire Payroll Checklist button for non-admin staff', async () => {
    apiMocks.getCurrentUser.mockResolvedValue({
      data: {
        user: {
          id: 2,
          full_name: 'Kami Staff',
          is_admin: false,
          is_staff: true,
        },
      },
    })

    renderClientDetail()

    await waitFor(() => {
      expect(screen.getByText('Payroll Checklist & Operations')).toBeInTheDocument()
      expect(screen.getByRole('link', { name: 'Open Payroll Checklist Board' })).toBeInTheDocument()
    })

    expect(screen.queryByRole('button', { name: 'Retire Payroll Checklist' })).not.toBeInTheDocument()
  })

  it('keeps pending client controls unchanged for admins', async () => {
    renderClientDetail()

    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Retire Payroll Checklist' })).toBeInTheDocument()
      expect(screen.getByRole('link', { name: 'Open Payroll Checklist Board' })).toBeInTheDocument()
      expect(screen.getByRole('button', { name: 'Edit Applicable Steps' })).toBeInTheDocument()
    })

    expect(screen.queryByText('Payroll Checklist Retired')).not.toBeInTheDocument()
  })

  it.each([
    ['false', { payroll_checklist_retirement_enabled: false }],
    ['missing (unknown)', { payroll_checklist_retirement_enabled: undefined }],
  ])('renders neither the Retire button nor the modal when the feature flag is %s', async (_label, overrides) => {
    apiMocks.getClient.mockResolvedValue({ data: { client: buildClient(overrides) } })

    renderClientDetail()

    await waitFor(() => {
      expect(screen.getByRole('link', { name: 'Open Payroll Checklist Board' })).toBeInTheDocument()
      expect(screen.getByRole('button', { name: 'Edit Applicable Steps' })).toBeInTheDocument()
    })

    expect(screen.queryByRole('button', { name: 'Retire Payroll Checklist' })).not.toBeInTheDocument()
    expect(screen.queryByRole('dialog', { name: 'Retire modal' })).not.toBeInTheDocument()
  })

  it('opens the retirement modal for admins when the feature flag is enabled', async () => {
    renderClientDetail()

    const retireButton = await screen.findByRole('button', { name: 'Retire Payroll Checklist' })
    expect(screen.queryByRole('dialog', { name: 'Retire modal' })).not.toBeInTheDocument()
    fireEvent.click(retireButton)
    expect(screen.getByRole('dialog', { name: 'Retire modal' })).toBeInTheDocument()
  })

  it('reloads client state and shows Payroll Run Board pointer banner on stale-tab 409 payroll_checklist_retired', async () => {
    apiMocks.generateOperationCycle.mockResolvedValueOnce({
      status: 409,
      code: 'payroll_checklist_retired',
      error: 'Payroll checklist has been retired for this client; manage payroll runs in Cornerstone Payroll Run Board',
      payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox?client=88',
      payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
    })

    apiMocks.getClient
      .mockResolvedValueOnce({ data: { client: buildClient() } })
      .mockResolvedValue({ data: { client: buildClient({ payroll_checklist_retirement: retiredSummary }) } })

    renderClientDetail()

    await waitFor(() => {
      expect(screen.getByRole('button', { name: 'Generate' })).toBeInTheDocument()
    })

    const selects = document.querySelectorAll('select')
    const generateSelect = selects[1]
    const dateInputs = document.querySelectorAll('input[type="date"]')
    fireEvent.change(generateSelect, { target: { value: '10' } })
    fireEvent.change(dateInputs[0], { target: { value: '2026-12-15' } })
    fireEvent.change(dateInputs[1], { target: { value: '2026-12-28' } })

    fireEvent.click(screen.getByRole('button', { name: 'Generate' }))

    await waitFor(() => {
      expect(apiMocks.generateOperationCycle).toHaveBeenCalledTimes(1)
      expect(apiMocks.getClient).toHaveBeenCalledTimes(2)
      expect(screen.getByRole('alert')).toHaveTextContent(/Payroll checklist retired — client status refreshed/i)
    })

    const alertLinks = screen.getAllByRole('link', { name: /Open Payroll Run Board \(opens in new tab\)/i })
    expect(alertLinks.some(link => link.getAttribute('href') === 'https://payroll.cornerstone.example/app/client-inbox?client=88')).toBe(true)
  })
})
