import { render, screen, waitFor, fireEvent } from '@testing-library/react'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import PayrollChecklistRetirementModal from './PayrollChecklistRetirementModal'

const apiMocks = vi.hoisted(() => ({
  getPayrollChecklistRetirement: vi.fn(),
  retirePayrollChecklist: vi.fn(),
}))

vi.mock('../../lib/api', () => ({
  api: apiMocks,
}))

function buildPreflight(overrides: Record<string, unknown> = {}) {
  return {
    client_id: 401,
    client_name: 'Harbor Finch LLC',
    status: 'pending',
    payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox',
    payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
    active_payroll_assignments_count: 1,
    historical_payroll_cycles_count: 2,
    outstanding_steps_count: 1,
    ready_without_step_dispositions: false,
    retirement: null,
    open_payroll_cycles: [
      {
        id: 501,
        cycle_label: 'Payroll Period Checklist (Dec 1 - Dec 14, 2026)',
        operation_template_name: 'Payroll Period Checklist',
        period_start: '2026-12-01',
        period_end: '2026-12-14',
        pay_date: null,
        status: 'active',
        done_count: 5,
        total_count: 6,
        outstanding_count: 1,
        tasks: [
          {
            id: 801,
            title: 'Prepare FIT/GRT checks',
            position: 3,
            status: 'not_started',
            done: false,
            assigned_to: { id: 2, name: 'Kami Staff' },
            notes: null,
            proof_url: null,
            evidence_note: null,
            c03_step_key: 'prep_tax_checks',
            c03_label: 'Prepare FIT/GRT checks (prep_tax_checks)',
          },
        ],
      },
    ],
    ...overrides,
  }
}

const sampleRetirement = {
  id: 99,
  client_id: 401,
  retired_at: '2026-12-06T12:00:00Z',
  retired_by: { id: 1, name: 'Dafne Admin' },
  c03_verified_at: '2026-12-06T11:30:00Z',
  c03_verified_by: 'Dafne Admin',
  c03_verification_reference: 'C03-HF-99',
  payroll_company_id: '42',
  payroll_run_board_url: 'https://payroll.cornerstone.example/app/client-inbox?client=42',
  payroll_run_board_label: 'Cornerstone Payroll → Client Inbox → Payroll Run Board',
  notes: null,
  open_cycles_disposition: [],
  open_cycles_accounted_count: 1,
  transferred_steps_count: 1,
  completed_at_handoff_steps_count: 0,
}

describe('PayrollChecklistRetirementModal', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    apiMocks.getPayrollChecklistRetirement.mockResolvedValue({ data: buildPreflight() })
    apiMocks.retirePayrollChecklist.mockResolvedValue({
      data: {
        idempotent_replay: false,
        retirement: sampleRetirement,
      },
    })
  })

  it('requires accounting for open unfinished steps, submits per-step handoff note, and shows irreversible warning summary', async () => {
    const onClose = vi.fn()
    const onRetired = vi.fn()

    render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={onClose}
        onRetired={onRetired}
      />
    )

    await waitFor(() => {
      expect(screen.getByText('Open cycles')).toBeInTheDocument()
      expect(screen.getByText('Payroll Period Checklist (Dec 1 - Dec 14, 2026)')).toBeInTheDocument()
      expect(screen.getByText(/3\. Prepare FIT\/GRT checks/)).toBeInTheDocument()
      expect(screen.getByText(/Maps to Prepare FIT\/GRT checks \(prep_tax_checks\)/)).toBeInTheDocument()
      expect(screen.getByText(/Irreversible retirement — this cannot be undone/i)).toBeInTheDocument()
    })

    fireEvent.change(screen.getByLabelText(/C-03 verification reference/i), {
      target: { value: 'C03-HF-99' },
    })
    fireEvent.change(screen.getByLabelText(/Payroll company ID/i), {
      target: { value: '42' },
    })
    fireEvent.change(screen.getByLabelText(/Disposition/i), {
      target: { value: 'completed_in_tax' },
    })
    expect(screen.getByText(/Finish in Tax now marks this step done at handoff/i)).toBeInTheDocument()

    fireEvent.change(screen.getByLabelText(/Proof \/ C-03 ref/i), {
      target: { value: 'C-03 step #801' },
    })
    fireEvent.change(screen.getByLabelText(/Handoff note \(optional\)/i), {
      target: { value: 'Completed prior to final cutover' },
    })

    fireEvent.click(screen.getByRole('button', { name: 'Confirm Retirement' }))

    await waitFor(() => {
      expect(apiMocks.retirePayrollChecklist).toHaveBeenCalledTimes(1)
    })

    const [calledClientId, payload] = apiMocks.retirePayrollChecklist.mock.calls[0]
    expect(calledClientId).toBe(401)
    expect(payload.c03_verified_by).toBe('Dafne Admin')
    expect(payload.c03_verification_reference).toBe('C03-HF-99')
    expect(payload.payroll_company_id).toBe('42')
    expect(payload.idempotency_key).toMatch(/^retire-/)
    expect(payload.step_dispositions).toEqual([
      {
        operation_task_id: 801,
        disposition: 'completed_in_tax',
        owner: 'Kami Staff',
        proof: 'C-03 step #801',
        note: 'Completed prior to final cutover',
      },
    ])
    expect(onRetired).toHaveBeenCalledTimes(1)
  })

  it('shows validation error when owner or proof is missing on an unfinished step', async () => {
    const onClose = vi.fn()
    const onRetired = vi.fn()

    render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={onClose}
        onRetired={onRetired}
      />
    )

    await waitFor(() => {
      expect(screen.getByLabelText(/C-03 verification reference/i)).toBeInTheDocument()
    })

    fireEvent.change(screen.getByLabelText(/C-03 verification reference/i), {
      target: { value: 'C03-HF-99' },
    })

    // Missing proof -> client-side validation error
    const form = screen.getByRole('button', { name: 'Confirm Retirement' }).closest('form')!
    fireEvent.submit(form)
    expect(screen.getByRole('alert')).toHaveTextContent(
      /Account for every open unfinished step with an owner and proof reference/i
    )
    expect(apiMocks.retirePayrollChecklist).not.toHaveBeenCalled()

    // Clear owner, fill proof -> still blocked
    fireEvent.change(screen.getByLabelText(/Owner \*/i), { target: { value: '   ' } })
    fireEvent.change(screen.getByLabelText(/Proof \/ C-03 ref/i), { target: { value: 'REF-1' } })
    fireEvent.submit(form)
    expect(screen.getByRole('alert')).toHaveTextContent(
      /Account for every open unfinished step with an owner and proof reference/i
    )
    expect(apiMocks.retirePayrollChecklist).not.toHaveBeenCalled()
  })

  it('renders already-retired state and invokes onRetired when Done is clicked', async () => {
    const onClose = vi.fn()
    const onRetired = vi.fn()

    apiMocks.getPayrollChecklistRetirement.mockResolvedValueOnce({
      data: buildPreflight({
        status: 'retired',
        open_payroll_cycles: [],
        outstanding_steps_count: 0,
        ready_without_step_dispositions: true,
        retirement: sampleRetirement,
      }),
    })

    render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={onClose}
        onRetired={onRetired}
      />
    )

    await waitFor(() => {
      expect(screen.getByText(/Already retired on/i)).toBeInTheDocument()
      expect(screen.getByText(/C03-HF-99/)).toBeInTheDocument()
    })

    fireEvent.click(screen.getByRole('button', { name: 'Done' }))
    expect(onRetired).toHaveBeenCalledWith(sampleRetirement)
  })

  it('shows API errors from preflight or retirement submission', async () => {
    const onClose = vi.fn()
    const onRetired = vi.fn()

    apiMocks.getPayrollChecklistRetirement.mockResolvedValueOnce({
      error: 'Unable to reach Tax API',
    })

    const { unmount } = render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={onClose}
        onRetired={onRetired}
      />
    )

    await waitFor(() => {
      expect(screen.getByRole('alert')).toHaveTextContent('Unable to reach Tax API')
    })
    unmount()

    apiMocks.retirePayrollChecklist.mockResolvedValueOnce({
      error: 'Open payroll steps changed concurrently',
    })

    render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={onClose}
        onRetired={onRetired}
      />
    )

    await waitFor(() => {
      expect(screen.getByLabelText(/C-03 verification reference/i)).toBeInTheDocument()
    })

    fireEvent.change(screen.getByLabelText(/C-03 verification reference/i), {
      target: { value: 'C03-ERR-1' },
    })
    fireEvent.change(screen.getByLabelText(/Proof \/ C-03 ref/i), {
      target: { value: 'C-03 ref' },
    })
    fireEvent.click(screen.getByRole('button', { name: 'Confirm Retirement' }))

    await waitFor(() => {
      expect(screen.getByRole('alert')).toHaveTextContent('Open payroll steps changed concurrently')
    })
    expect(onRetired).not.toHaveBeenCalled()
  })

  it('displays open cycles with zero unfinished steps as closing on retirement', async () => {
    apiMocks.getPayrollChecklistRetirement.mockResolvedValueOnce({
      data: buildPreflight({
        outstanding_steps_count: 0,
        ready_without_step_dispositions: true,
        open_payroll_cycles: [
          {
            id: 502,
            cycle_label: 'Payroll Period Checklist (Nov 17 - Nov 30, 2026)',
            operation_template_name: 'Payroll Period Checklist',
            period_start: '2026-11-17',
            period_end: '2026-11-30',
            pay_date: null,
            status: 'active',
            done_count: 6,
            total_count: 6,
            outstanding_count: 0,
            tasks: [
              {
                id: 901,
                title: 'Deliver payroll checks to client',
                position: 6,
                status: 'done',
                done: true,
                assigned_to: null,
                notes: null,
                proof_url: null,
                evidence_note: null,
                c03_step_key: 'deliver_payroll_checks',
                c03_label: 'Deliver payroll checks to client (deliver_payroll_checks)',
              },
            ],
          },
        ],
      }),
    })

    render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={vi.fn()}
        onRetired={vi.fn()}
      />
    )

    await waitFor(() => {
      expect(screen.getByText('Payroll Period Checklist (Nov 17 - Nov 30, 2026)')).toBeInTheDocument()
      expect(screen.getByText(/Closes as completed on retirement/i)).toBeInTheDocument()
      expect(screen.getByText(/All steps in this open cycle are already done/i)).toBeInTheDocument()
      expect(screen.getByText(/1 open payroll cycle will close on retirement/i)).toBeInTheDocument()
    })
  })

  it('closes on Escape key when not submitting', async () => {
    const onClose = vi.fn()

    render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={onClose}
        onRetired={vi.fn()}
      />
    )

    await waitFor(() => {
      expect(screen.getByRole('dialog')).toBeInTheDocument()
    })

    fireEvent.keyDown(window, { key: 'Escape' })
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('reuses the same idempotency key on retry without edits and regenerates it after an edit', async () => {
    apiMocks.retirePayrollChecklist
      .mockResolvedValueOnce({ error: 'Temporary server error' })
      .mockResolvedValueOnce({ error: 'Still retrying' })
      .mockResolvedValueOnce({
        data: { idempotent_replay: false, retirement: sampleRetirement },
      })

    render(
      <PayrollChecklistRetirementModal
        clientId={401}
        clientName="Harbor Finch LLC"
        defaultVerifiedBy="Dafne Admin"
        onClose={vi.fn()}
        onRetired={vi.fn()}
      />
    )

    await waitFor(() => {
      expect(screen.getByLabelText(/C-03 verification reference/i)).toBeInTheDocument()
    })

    fireEvent.change(screen.getByLabelText(/C-03 verification reference/i), {
      target: { value: 'C03-IDEMP-1' },
    })
    fireEvent.change(screen.getByLabelText(/Proof \/ C-03 ref/i), {
      target: { value: 'C-03 ref 1' },
    })

    // First submit
    fireEvent.click(screen.getByRole('button', { name: 'Confirm Retirement' }))
    await waitFor(() => expect(apiMocks.retirePayrollChecklist).toHaveBeenCalledTimes(1))
    const firstKey = apiMocks.retirePayrollChecklist.mock.calls[0][1].idempotency_key

    // Retry without edits -> exact same idempotency key
    fireEvent.click(screen.getByRole('button', { name: 'Confirm Retirement' }))
    await waitFor(() => expect(apiMocks.retirePayrollChecklist).toHaveBeenCalledTimes(2))
    const secondKey = apiMocks.retirePayrollChecklist.mock.calls[1][1].idempotency_key
    expect(secondKey).toBe(firstKey)

    // Edit a field -> regenerated idempotency key
    fireEvent.change(screen.getByLabelText(/Handoff note \(optional\)/i), {
      target: { value: 'Updated note' },
    })
    fireEvent.click(screen.getByRole('button', { name: 'Confirm Retirement' }))
    await waitFor(() => expect(apiMocks.retirePayrollChecklist).toHaveBeenCalledTimes(3))
    const thirdKey = apiMocks.retirePayrollChecklist.mock.calls[2][1].idempotency_key
    expect(thirdKey).not.toBe(firstKey)
  })
})
