import { StrictMode } from 'react'
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import NewTaxReturnModal from './NewTaxReturnModal'
import PayrollNoticeCue from './PayrollNoticeCue'
import TaxReturnDetailPage from '../../pages/admin/TaxReturnDetail'

const apiMocks = vi.hoisted(() => ({
  getPayrollNoticeDestination: vi.fn(),
  getWorkflowStages: vi.fn(),
  getUsers: vi.fn(),
  getClients: vi.fn(),
  createTaxReturn: vi.fn(),
  getTaxReturn: vi.fn(),
}))

vi.mock('../../lib/api', () => ({ api: apiMocks }))

const destination = 'https://payroll.example.com/app/agency-notices'

describe('PayrollNoticeCue', () => {
  beforeEach(() => {
    vi.clearAllMocks()
  })

  it('points staff at Payroll Agency Notices when the destination is enabled', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url: destination } })

    render(<PayrollNoticeCue />)

    const link = await screen.findByRole('link', { name: /open agency notices in payroll/i })
    expect(link).toHaveAttribute('href', destination)
    expect(link).toHaveAttribute('target', '_blank')
    expect(link).toHaveAttribute('rel', expect.stringContaining('noopener'))
    expect(screen.getByText(/income-tax and grt notices stay here/i)).toBeInTheDocument()
    expect(screen.getByText(/same number in notice code/i)).toBeInTheDocument()
  })

  it('names the employer payroll notices Payroll handles', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url: destination } })

    render(<PayrollNoticeCue />)

    const note = await screen.findByRole('note', { name: /employer payroll notices/i })
    for (const name of ['941', '940/FTD', 'W-1', 'W-2/W-2GU', 'SSA', 'CAWR', 'Form 500', 'SWICA', 'Guam DOL']) {
      expect(note).toHaveTextContent(name)
    }
    expect(note).toHaveTextContent(/other employer payroll notices/i)
  })

  it('tells staff to keep the form type and add the shared notice number for a combined letter', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url: destination } })

    render(<PayrollNoticeCue />)

    const note = await screen.findByRole('note', { name: /employer payroll notices/i })
    expect(note).toHaveTextContent(/keep the notice or form type here/i)
    expect(note).toHaveTextContent('CP2000 · #12345')
    expect(note).toHaveTextContent(/notice code \(or initial internal note\)/i)
    expect(note).not.toHaveTextContent(/enter the same notice number in the form field/i)
  })

  it('gives the link a 44px tap target and says it opens in a new tab', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url: destination } })

    render(<PayrollNoticeCue />)

    const link = await screen.findByRole('link', { name: /open agency notices in payroll/i })
    expect(link).toHaveClass('min-h-[44px]', 'inline-flex', 'items-center')
    expect(link).toHaveClass('focus-visible:ring-2')
    expect(link).toHaveAccessibleName(/\(opens in new tab\)/i)
  })

  it.each([
    ['a javascript: address', 'javascript:alert(1)'],
    ['a data: address', 'data:text/html,<script>alert(1)</script>'],
    ['plain http to a public host', 'http://payroll.example.com/app/agency-notices'],
    ['a relative path', '/app/agency-notices'],
    ['text that is not an address', 'not a url'],
  ])('refuses to link %s', async (_label, url) => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url } })

    const { container } = render(<PayrollNoticeCue />)

    await waitFor(() => expect(apiMocks.getPayrollNoticeDestination).toHaveBeenCalled())
    expect(screen.queryByRole('link')).not.toBeInTheDocument()
    expect(container).toBeEmptyDOMElement()
  })

  it('allows plain http to localhost while developing', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url: 'http://localhost:5174/app/agency-notices' } })

    render(<PayrollNoticeCue />)

    expect(await screen.findByRole('link', { name: /open agency notices in payroll/i }))
      .toHaveAttribute('href', 'http://localhost:5174/app/agency-notices')
  })

  it.each([
    ['disabled', { data: { enabled: false, url: null } }],
    ['enabled without an address', { data: { enabled: true, url: null } }],
    ['a failed request', { error: 'Internal server error', status: 500 }],
  ])('shows nothing for %s', async (_label, response) => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue(response)

    const { container } = render(<PayrollNoticeCue />)

    await waitFor(() => expect(apiMocks.getPayrollNoticeDestination).toHaveBeenCalled())
    expect(container).toBeEmptyDOMElement()
  })

  it('shows nothing when the request rejects', async () => {
    apiMocks.getPayrollNoticeDestination.mockRejectedValue(new Error('network'))

    const { container } = render(<PayrollNoticeCue />)

    await waitFor(() => expect(apiMocks.getPayrollNoticeDestination).toHaveBeenCalled())
    expect(container).toBeEmptyDOMElement()
  })
})

describe('Notice Response creation modal', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getWorkflowStages.mockResolvedValue({ data: { workflow_stages: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [] } })
  })

  // The modal's labels aren't tied to their selects, so find it by its options.
  const returnTypeSelect = () =>
    screen.getAllByRole('combobox').find(select => within(select).queryByRole('option', { name: 'Notice Response' }))!

  const renderModal = () =>
    render(
      <StrictMode>
        <MemoryRouter>
          <NewTaxReturnModal isOpen onClose={() => {}} defaultClient={{ id: 7, full_name: 'Acme Co', client_type: 'business' }} />
        </MemoryRouter>
      </StrictMode>,
    )

  it('shows the cue only after Notice Response is chosen', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url: destination } })
    renderModal()

    expect(screen.queryByRole('link', { name: /open agency notices in payroll/i })).not.toBeInTheDocument()
    expect(apiMocks.getPayrollNoticeDestination).not.toHaveBeenCalled()

    fireEvent.change(returnTypeSelect(), { target: { value: 'notice' } })
    expect(await screen.findByRole('link', { name: /open agency notices in payroll/i })).toHaveAttribute('href', destination)

    fireEvent.change(returnTypeSelect(), { target: { value: 'individual' } })
    expect(screen.queryByRole('link', { name: /open agency notices in payroll/i })).not.toBeInTheDocument()
  })

  it('keeps Notice Response usable, with no cue, when the destination is off', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: false, url: null } })
    renderModal()

    fireEvent.change(returnTypeSelect(), { target: { value: 'notice' } })

    await waitFor(() => expect(apiMocks.getPayrollNoticeDestination).toHaveBeenCalled())
    expect(screen.queryByRole('note', { name: /employer payroll notices/i })).not.toBeInTheDocument()
    expect(returnTypeSelect()).toHaveValue('notice')
    expect(screen.getByRole('button', { name: /create/i })).toBeInTheDocument()
  })

  it('uses a notice-appropriate Form field once Notice Response is chosen', () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: false, url: null } })
    renderModal()

    expect(screen.getByPlaceholderText(/1040, 1120S/)).toBeInTheDocument()

    fireEvent.change(returnTypeSelect(), { target: { value: 'notice' } })

    const input = screen.getByPlaceholderText('e.g. CP2000 · #12345, GRT Notice')
    expect(input).toHaveValue('')
  })

  it('files a blank notice as "Notice", not 1040, and keeps a typed form type', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: false, url: null } })
    apiMocks.createTaxReturn.mockResolvedValue({ data: { tax_return: { id: 55 } } })
    apiMocks.getClients.mockResolvedValue({ data: { clients: [] } })
    renderModal()

    fireEvent.change(returnTypeSelect(), { target: { value: 'notice' } })
    fireEvent.click(screen.getByRole('button', { name: /create tax return/i }))

    await waitFor(() => expect(apiMocks.createTaxReturn).toHaveBeenCalledTimes(1))
    expect(apiMocks.createTaxReturn.mock.calls[0][0]).toMatchObject({ return_type: 'notice', form_type: 'Notice', client_id: 7 })

    fireEvent.change(returnTypeSelect(), { target: { value: 'notice' } })
    fireEvent.change(screen.getByPlaceholderText('e.g. CP2000 · #12345, GRT Notice'), { target: { value: 'CP2000 · #12345' } })
    fireEvent.click(screen.getByRole('button', { name: /create tax return/i }))

    await waitFor(() => expect(apiMocks.createTaxReturn).toHaveBeenCalledTimes(2))
    expect(apiMocks.createTaxReturn.mock.calls[1][0]).toMatchObject({ form_type: 'CP2000 · #12345' })
  })

  it('still files a blank non-notice return as 1040', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: false, url: null } })
    apiMocks.createTaxReturn.mockResolvedValue({ data: { tax_return: { id: 56 } } })
    renderModal()

    fireEvent.change(screen.getByPlaceholderText(/1040, 1120S/), { target: { value: '' } })
    fireEvent.click(screen.getByRole('button', { name: /create tax return/i }))

    await waitFor(() => expect(apiMocks.createTaxReturn).toHaveBeenCalledTimes(1))
    expect(apiMocks.createTaxReturn.mock.calls[0][0]).toMatchObject({ return_type: 'business', form_type: '1040' })
  })

  it('restores the 1120S business default when switching away from Notice Response without editing', async () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: false, url: null } })
    apiMocks.createTaxReturn.mockResolvedValue({ data: { tax_return: { id: 57 } } })
    renderModal()

    fireEvent.change(returnTypeSelect(), { target: { value: 'notice' } })
    expect(screen.getByPlaceholderText('e.g. CP2000 · #12345, GRT Notice')).toHaveValue('')

    fireEvent.change(returnTypeSelect(), { target: { value: 'business' } })
    expect(screen.getByPlaceholderText(/1040, 1120S/)).toHaveValue('1120S')

    fireEvent.click(screen.getByRole('button', { name: /create tax return/i }))
    await waitFor(() => expect(apiMocks.createTaxReturn).toHaveBeenCalledTimes(1))
    expect(apiMocks.createTaxReturn.mock.calls[0][0]).toMatchObject({ return_type: 'business', form_type: '1120S' })
  })

  it('preserves a typed notice value when switching back from Notice Response', () => {
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: false, url: null } })
    renderModal()

    fireEvent.change(returnTypeSelect(), { target: { value: 'notice' } })
    fireEvent.change(screen.getByPlaceholderText('e.g. CP2000 · #12345, GRT Notice'), { target: { value: 'CP2000' } })
    fireEvent.change(returnTypeSelect(), { target: { value: 'business' } })

    expect(screen.getByPlaceholderText(/1040, 1120S/)).toHaveValue('CP2000')
  })
})

describe('Tax return detail', () => {
  // The page's scroll animations watch visibility; jsdom has no IntersectionObserver.
  beforeAll(() => {
    vi.stubGlobal('IntersectionObserver', class {
      observe() {}
      unobserve() {}
      disconnect() {}
      takeRecords() { return [] }
    })
  })
  afterAll(() => {
    vi.unstubAllGlobals()
  })

  const taxReturn = (returnType: string) => ({
    id: 9,
    tax_year: 2026,
    return_type: returnType,
    form_type: 'CP2000',
    jurisdiction: 'both',
    source: 'staff',
    priority: 'normal',
    notes: null,
    received_at: null,
    due_on: null,
    payment_status: 'unpaid',
    base_fee_cents: 0,
    discount_amount_cents: 0,
    discount_reason: null,
    amount_paid_cents: 0,
    fee_line_items: [],
    fee_line_items_total_cents: 0,
    final_fee_cents: 0,
    balance_due_cents: 0,
    paid_at: null,
    payment_notes: null,
    filing_status: 'not_filed',
    filed_at: null,
    drt_confirmation: null,
    irs_confirmation: null,
    tax_outcome_status: 'unknown',
    tax_outcome_amount_cents: 0,
    tax_outcome_notes: null,
    portal_visible: false,
    documents_enabled: false,
    signature_status: 'not_needed',
    signature_requested_at: null,
    signed_at: null,
    completed_at: null,
    created_at: '2026-01-01T00:00:00Z',
    updated_at: '2026-01-01T00:00:00Z',
    client: { id: 7, full_name: 'Acme Co', email: 'a@example.com', phone: '', filing_status: 'single' },
    workflow_stage: null,
    assigned_to: null,
    reviewed_by: null,
    income_sources: [],
    documents: [],
    workflow_events: [],
  })

  const renderDetail = () =>
    render(
      <MemoryRouter initialEntries={['/admin/returns/9']}>
        <Routes>
          <Route path="/admin/returns/:id" element={<TaxReturnDetailPage />} />
        </Routes>
      </MemoryRouter>,
    )

  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getWorkflowStages.mockResolvedValue({ data: { workflow_stages: [] } })
    apiMocks.getUsers.mockResolvedValue({ data: { users: [] } })
    apiMocks.getPayrollNoticeDestination.mockResolvedValue({ data: { enabled: true, url: destination } })
  })

  it('shows the cue on a Notice Response return', async () => {
    apiMocks.getTaxReturn.mockResolvedValue({ data: { tax_return: taxReturn('notice') } })
    renderDetail()

    expect(await screen.findByRole('link', { name: /open agency notices in payroll/i })).toHaveAttribute('href', destination)
  })

  it('shows no cue on other return types', async () => {
    apiMocks.getTaxReturn.mockResolvedValue({ data: { tax_return: taxReturn('individual') } })
    renderDetail()

    await screen.findByText('Return Setup')
    expect(apiMocks.getPayrollNoticeDestination).not.toHaveBeenCalled()
    expect(screen.queryByRole('link', { name: /open agency notices in payroll/i })).not.toBeInTheDocument()
  })
})
