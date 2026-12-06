import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import NewTaxReturnModal from './NewTaxReturnModal'
import PayrollNoticeCue from './PayrollNoticeCue'

const apiMocks = vi.hoisted(() => ({
  getPayrollNoticeDestination: vi.fn(),
  getWorkflowStages: vi.fn(),
  getUsers: vi.fn(),
  getClients: vi.fn(),
  createTaxReturn: vi.fn(),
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
    expect(screen.getByText(/same notice number/i)).toBeInTheDocument()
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
      <MemoryRouter>
        <NewTaxReturnModal isOpen onClose={() => {}} defaultClient={{ id: 7, full_name: 'Acme Co', client_type: 'business' }} />
      </MemoryRouter>,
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
})
