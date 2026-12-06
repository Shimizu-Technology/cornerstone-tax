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

describe('PayrollChecklistRetirementModal', () => {
  beforeEach(() => {
    vi.clearAllMocks()

    apiMocks.getPayrollChecklistRetirement.mockResolvedValue({
      data: {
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
      },
    })

    apiMocks.retirePayrollChecklist.mockResolvedValue({
      data: {
        idempotent_replay: false,
        retirement: {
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
        },
      },
    })
  })

  it('requires accounting for open unfinished steps and submits retirement with idempotency key', async () => {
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
      expect(screen.getByText(/3\. Prepare FIT\/GRT checks/)).toBeInTheDocument()
      expect(screen.getByText(/Maps to Prepare FIT\/GRT checks \(prep_tax_checks\)/)).toBeInTheDocument()
    })

    fireEvent.change(screen.getByLabelText(/C-03 verification reference/i), {
      target: { value: 'C03-HF-99' },
    })
    fireEvent.change(screen.getByLabelText(/Payroll company ID/i), {
      target: { value: '42' },
    })
    fireEvent.change(screen.getByLabelText(/Proof \/ C-03 ref/i), {
      target: { value: 'C-03 step #801' },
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
        disposition: 'transferred_to_c03',
        owner: 'Kami Staff',
        proof: 'C-03 step #801',
        note: undefined,
      },
    ])
    expect(onRetired).toHaveBeenCalledTimes(1)
  })
})
