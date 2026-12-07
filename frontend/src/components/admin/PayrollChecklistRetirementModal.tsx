import { useEffect, useMemo, useState } from 'react'
import { api } from '../../lib/api'
import type {
  PayrollChecklistRetirementPreflightResponse,
  PayrollChecklistRetirementSummary,
} from '../../lib/api'
import { formatDate } from '../../lib/dateUtils'

interface StepDispositionDraft {
  disposition: 'transferred_to_c03' | 'completed_in_tax'
  owner: string
  proof: string
  note: string
}

interface PayrollChecklistRetirementModalProps {
  clientId: number
  clientName: string
  defaultVerifiedBy?: string
  onClose: () => void
  onRetired: (retirement: PayrollChecklistRetirementSummary) => void
}

function generateIdempotencyKey(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return `retire-${crypto.randomUUID()}`
  }
  return `retire-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`
}

function toLocalDateTimeInputValue(date: Date): string {
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`
}

export default function PayrollChecklistRetirementModal({
  clientId,
  clientName,
  defaultVerifiedBy = '',
  onClose,
  onRetired,
}: PayrollChecklistRetirementModalProps) {
  const [loading, setLoading] = useState(true)
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [preflight, setPreflight] = useState<PayrollChecklistRetirementPreflightResponse | null>(null)

  const [verifiedBy, setVerifiedBy] = useState(defaultVerifiedBy)
  const [verificationRef, setVerificationRef] = useState('')
  const [verifiedAt, setVerifiedAt] = useState(() => toLocalDateTimeInputValue(new Date()))
  const [payrollCompanyId, setPayrollCompanyId] = useState('')
  const [payrollRunBoardUrl, setPayrollRunBoardUrl] = useState('')
  const [notes, setNotes] = useState('')
  const [stepDrafts, setStepDrafts] = useState<Record<number, StepDispositionDraft>>({})
  const [idempotencyKey, setIdempotencyKey] = useState<string>(() => generateIdempotencyKey())

  useEffect(() => {
    let active = true
    const loadPreflight = async () => {
      setLoading(true)
      setError(null)
      try {
        const result = await api.getPayrollChecklistRetirement(clientId)
        if (!active) return
        if (result.data) {
          setPreflight(result.data)
          const initialDrafts: Record<number, StepDispositionDraft> = {}
          for (const cycle of result.data.open_payroll_cycles) {
            for (const task of cycle.tasks) {
              if (!task.done) {
                initialDrafts[task.id] = {
                  disposition: 'transferred_to_c03',
                  owner: task.assigned_to?.name || defaultVerifiedBy || '',
                  proof: '',
                  note: '',
                }
              }
            }
          }
          setStepDrafts(initialDrafts)
        } else if (result.error) {
          setError(result.error)
        }
      } catch (err) {
        console.error('Failed to load retirement preflight:', err)
        if (active) setError('Failed to load payroll checklist retirement preflight')
      } finally {
        if (active) setLoading(false)
      }
    }
    void loadPreflight()
    return () => {
      active = false
    }
  }, [clientId, defaultVerifiedBy])

  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !submitting) {
        onClose()
      }
    }
    window.addEventListener('keydown', handleKeyDown)
    return () => window.removeEventListener('keydown', handleKeyDown)
  }, [onClose, submitting])

  const openCycles = useMemo(() => preflight?.open_payroll_cycles || [], [preflight])

  const unfinishedTasks = useMemo(() => {
    return openCycles.flatMap(cycle =>
      cycle.tasks
        .filter(task => !task.done)
        .map(task => ({
          ...task,
          cycleId: cycle.id,
          cycleLabel: cycle.cycle_label,
          periodStart: cycle.period_start,
          periodEnd: cycle.period_end,
        }))
    )
  }, [openCycles])

  const dispositionCounts = useMemo(() => {
    let completedInTax = 0
    let transferredToC03 = 0
    for (const task of unfinishedTasks) {
      const disp = stepDrafts[task.id]?.disposition || 'transferred_to_c03'
      if (disp === 'completed_in_tax') {
        completedInTax += 1
      } else {
        transferredToC03 += 1
      }
    }
    return { completedInTax, transferredToC03 }
  }, [unfinishedTasks, stepDrafts])

  const updateField = <T,>(setter: (val: T) => void, val: T) => {
    setter(val)
    setIdempotencyKey(generateIdempotencyKey())
  }

  const updateStepDraft = (taskId: number, patch: Partial<StepDispositionDraft>) => {
    setStepDrafts(prev => ({
      ...prev,
      [taskId]: {
        ...(prev[taskId] || { disposition: 'transferred_to_c03', owner: '', proof: '', note: '' }),
        ...patch,
      },
    }))
    setIdempotencyKey(generateIdempotencyKey())
  }

  const handleSubmit = async (event: React.FormEvent) => {
    event.preventDefault()
    setError(null)

    if (!verifiedBy.trim()) {
      setError('Enter who verified C-03 live readiness.')
      return
    }
    if (!verificationRef.trim()) {
      setError('Enter the C-03 verification reference before retiring.')
      return
    }
    if (!verifiedAt) {
      setError('Select the C-03 verification date and time.')
      return
    }

    const stepDispositions = unfinishedTasks.map(task => {
      const draft = stepDrafts[task.id] || { disposition: 'transferred_to_c03', owner: '', proof: '', note: '' }
      return {
        operation_task_id: task.id,
        disposition: draft.disposition,
        owner: draft.owner.trim(),
        proof: draft.proof.trim(),
        note: draft.note.trim() || undefined,
      }
    })

    const missingStep = stepDispositions.find(step => !step.owner || !step.proof)
    if (missingStep) {
      setError('Account for every open unfinished step with an owner and proof reference before retiring.')
      return
    }

    setSubmitting(true)
    try {
      const parsedDate = new Date(verifiedAt)
      const isoVerifiedAt = Number.isNaN(parsedDate.getTime()) ? verifiedAt : parsedDate.toISOString()

      const result = await api.retirePayrollChecklist(clientId, {
        c03_verified_at: isoVerifiedAt,
        c03_verified_by: verifiedBy.trim(),
        c03_verification_reference: verificationRef.trim(),
        payroll_company_id: payrollCompanyId.trim() || undefined,
        payroll_run_board_url: payrollRunBoardUrl.trim() || undefined,
        notes: notes.trim() || undefined,
        idempotency_key: idempotencyKey,
        step_dispositions: stepDispositions,
      })

      if (result.data) {
        onRetired(result.data.retirement)
      } else if (result.error) {
        setError(result.error)
      }
    } catch (err) {
      console.error('Failed to retire payroll checklist:', err)
      setError('Failed to retire payroll checklist')
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <div
      className="fixed inset-0 bg-black/50 z-50 flex items-center justify-center p-4"
      role="dialog"
      aria-modal="true"
      aria-labelledby="retire-payroll-checklist-title"
      onClick={() => { if (!submitting) onClose() }}
    >
      <div
        className="bg-white rounded-2xl shadow-xl w-full max-w-2xl max-h-[90vh] overflow-y-auto"
        onClick={e => e.stopPropagation()}
      >
        <div className="p-5 sm:p-6 border-b border-neutral-warm flex items-start justify-between gap-4">
          <div>
            <h2 id="retire-payroll-checklist-title" className="text-lg sm:text-xl font-bold text-primary-dark">
              Retire Payroll Checklist to Payroll Run Board
            </h2>
            <p className="text-sm text-text-muted mt-1">
              {clientName} — pause Tax payroll generation, freeze checklist writes, and keep preserved read-only history.
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            disabled={submitting}
            className="min-h-11 min-w-11 inline-flex items-center justify-center text-sm font-medium text-primary hover:text-primary-dark px-3 py-2 rounded-xl"
          >
            Close
          </button>
        </div>

        <div className="p-5 sm:p-6 space-y-5">
          {error && (
            <div className="bg-red-50 border border-red-200 text-red-700 rounded-xl p-3 text-sm" role="alert">
              {error}
            </div>
          )}

          {loading ? (
            <div className="py-10 flex justify-center">
              <div className="animate-spin w-7 h-7 border-4 border-primary border-t-transparent rounded-full" />
            </div>
          ) : preflight?.status === 'retired' && preflight.retirement ? (
            <div className="space-y-4">
              <div className="bg-emerald-50 border border-emerald-200 rounded-xl p-4 text-sm text-emerald-900">
                <p className="font-semibold">Already retired on {formatDate(preflight.retirement.retired_at)}</p>
                <p className="mt-1">
                  C-03 verification: {preflight.retirement.c03_verification_reference} (verified by {preflight.retirement.c03_verified_by}).
                </p>
              </div>
              <div className="flex justify-end">
                <button
                  type="button"
                  onClick={() => onRetired(preflight.retirement!)}
                  className="min-h-11 px-4 py-2 rounded-xl bg-primary text-white text-sm font-medium hover:bg-primary-dark"
                >
                  Done
                </button>
              </div>
            </div>
          ) : (
            <form onSubmit={handleSubmit} className="space-y-5">
              {preflight && (
                <div className="grid grid-cols-2 sm:grid-cols-4 gap-3 text-sm">
                  <div className="rounded-xl border border-neutral-warm bg-secondary/40 p-3">
                    <p className="text-xs text-text-muted">Active Payroll Assignments</p>
                    <p className="text-base font-semibold text-primary-dark mt-0.5">{preflight.active_payroll_assignments_count}</p>
                  </div>
                  <div className="rounded-xl border border-neutral-warm bg-secondary/40 p-3">
                    <p className="text-xs text-text-muted">Historical Payroll Periods</p>
                    <p className="text-base font-semibold text-primary-dark mt-0.5">{preflight.historical_payroll_cycles_count}</p>
                  </div>
                  <div className="rounded-xl border border-neutral-warm bg-secondary/40 p-3">
                    <p className="text-xs text-text-muted">Open cycles</p>
                    <p className={`text-base font-semibold mt-0.5 ${openCycles.length > 0 ? 'text-amber-700' : 'text-emerald-700'}`}>
                      {openCycles.length}
                    </p>
                  </div>
                  <div className="rounded-xl border border-neutral-warm bg-secondary/40 p-3">
                    <p className="text-xs text-text-muted">Unfinished Open Steps</p>
                    <p className={`text-base font-semibold mt-0.5 ${preflight.outstanding_steps_count > 0 ? 'text-amber-700' : 'text-emerald-700'}`}>
                      {preflight.outstanding_steps_count}
                    </p>
                  </div>
                </div>
              )}

              <div className="space-y-3 border border-neutral-warm rounded-xl p-4">
                <div>
                  <h3 className="text-sm font-semibold text-primary-dark">1. C-03 Live Verification</h3>
                  <p className="text-xs text-text-muted mt-0.5">
                    Retire a client only after Cornerstone Payroll C-03 Run Board is enabled and verified live for that client.
                  </p>
                </div>

                <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                  <div>
                    <label htmlFor="retire-verified-by" className="block text-xs font-medium text-primary-dark mb-1">
                      Verified by *
                    </label>
                    <input
                      id="retire-verified-by"
                      type="text"
                      required
                      value={verifiedBy}
                      onChange={e => updateField(setVerifiedBy, e.target.value)}
                      placeholder="e.g. Dafne Shimizu"
                      className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
                    />
                  </div>
                  <div>
                    <label htmlFor="retire-verified-at" className="block text-xs font-medium text-primary-dark mb-1">
                      C-03 verified at *
                    </label>
                    <input
                      id="retire-verified-at"
                      type="datetime-local"
                      required
                      value={verifiedAt}
                      onChange={e => updateField(setVerifiedAt, e.target.value)}
                      className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
                    />
                  </div>
                </div>

                <div>
                  <label htmlFor="retire-verification-ref" className="block text-xs font-medium text-primary-dark mb-1">
                    C-03 verification reference *
                  </label>
                  <input
                    id="retire-verification-ref"
                    type="text"
                    required
                    value={verificationRef}
                    onChange={e => updateField(setVerificationRef, e.target.value)}
                    placeholder="e.g. C-03 live verified on Payroll Run Board"
                    className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
                  />
                </div>

                <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                  <div>
                    <label htmlFor="retire-payroll-company-id" className="block text-xs font-medium text-primary-dark mb-1">
                      Payroll company ID (optional)
                    </label>
                    <input
                      id="retire-payroll-company-id"
                      type="text"
                      value={payrollCompanyId}
                      onChange={e => updateField(setPayrollCompanyId, e.target.value)}
                      placeholder="e.g. 42"
                      className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
                    />
                  </div>
                  <div>
                    <label htmlFor="retire-payroll-board-url" className="block text-xs font-medium text-primary-dark mb-1">
                      Payroll Run Board URL override (optional)
                    </label>
                    <input
                      id="retire-payroll-board-url"
                      type="url"
                      value={payrollRunBoardUrl}
                      onChange={e => updateField(setPayrollRunBoardUrl, e.target.value)}
                      placeholder={preflight?.payroll_run_board_url || 'https://payroll.example.com/app/client-inbox'}
                      className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
                    />
                  </div>
                </div>

                <div>
                  <label htmlFor="retire-notes" className="block text-xs font-medium text-primary-dark mb-1">
                    Handoff notes (optional)
                  </label>
                  <textarea
                    id="retire-notes"
                    rows={2}
                    value={notes}
                    onChange={e => updateField(setNotes, e.target.value)}
                    placeholder="Optional notes recorded alongside this handoff"
                    className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
                  />
                </div>
              </div>

              <div className="space-y-3 border border-neutral-warm rounded-xl p-4">
                <div>
                  <h3 className="text-sm font-semibold text-primary-dark">2. Open Payroll Cycles &amp; Unfinished Steps</h3>
                  <p className="text-xs text-text-muted mt-0.5">
                    Every open Tax payroll cycle closes on retirement. Account for each unfinished step with an owner and proof; choosing &ldquo;Finish in Tax now&rdquo; marks the step done at handoff.
                  </p>
                </div>

                {openCycles.length === 0 ? (
                  <div className="rounded-xl bg-emerald-50 border border-emerald-200 p-3 text-sm text-emerald-800">
                    No open payroll cycles remain in Tax. Historical payroll cycles will remain preserved read-only.
                  </div>
                ) : (
                  <div className="space-y-4">
                    {openCycles.map(cycle => {
                      const cycleUnfinished = cycle.tasks.filter(task => !task.done)
                      return (
                        <div key={cycle.id} className="rounded-xl border border-neutral-warm bg-secondary/20 p-3.5 space-y-3">
                          <div className="flex flex-wrap items-center justify-between gap-2">
                            <div>
                              <p className="text-sm font-semibold text-primary-dark">{cycle.cycle_label}</p>
                              <p className="text-xs text-text-muted">
                                {formatDate(cycle.period_start)} – {formatDate(cycle.period_end)} · {cycle.done_count}/{cycle.total_count} steps done
                              </p>
                            </div>
                            <span className={`px-2.5 py-0.5 rounded-full text-xs font-medium ${
                              cycleUnfinished.length === 0
                                ? 'bg-emerald-100 text-emerald-800'
                                : 'bg-amber-100 text-amber-800'
                            }`}>
                              {cycleUnfinished.length === 0
                                ? 'Closes as completed on retirement'
                                : `${cycleUnfinished.length} unfinished step${cycleUnfinished.length === 1 ? '' : 's'}`}
                            </span>
                          </div>

                          {cycleUnfinished.length === 0 ? (
                            <div className="rounded-lg bg-emerald-50 border border-emerald-200 p-2.5 text-xs text-emerald-800">
                              All steps in this open cycle are already done. This open cycle will close as completed on retirement.
                            </div>
                          ) : (
                            <div className="space-y-3">
                              {cycleUnfinished.map(task => {
                                const draft = stepDrafts[task.id] || {
                                  disposition: 'transferred_to_c03' as const,
                                  owner: '',
                                  proof: '',
                                  note: '',
                                }
                                return (
                                  <div key={task.id} className="rounded-xl border border-amber-200 bg-amber-50/40 p-3 space-y-2.5">
                                    <div className="flex flex-wrap items-center justify-between gap-2">
                                      <div>
                                        <p className="text-sm font-semibold text-primary-dark">
                                          {task.position}. {task.title}
                                        </p>
                                        <p className="text-xs text-text-muted">
                                          Maps to {task.c03_label}
                                        </p>
                                      </div>
                                      <span className="px-2 py-0.5 rounded text-xs font-medium bg-amber-100 text-amber-800">
                                        {task.status}
                                      </span>
                                    </div>

                                    <div className="grid grid-cols-1 sm:grid-cols-3 gap-2">
                                      <div>
                                        <label htmlFor={`step-disp-${task.id}`} className="block text-xs font-medium text-primary-dark mb-1">
                                          Disposition *
                                        </label>
                                        <select
                                          id={`step-disp-${task.id}`}
                                          value={draft.disposition}
                                          onChange={e => updateStepDraft(task.id, {
                                            disposition: e.target.value as 'transferred_to_c03' | 'completed_in_tax',
                                          })}
                                          className="w-full min-h-11 px-2.5 py-2 border border-neutral-warm rounded-lg text-sm bg-white"
                                        >
                                          <option value="transferred_to_c03">Transfer to C-03</option>
                                          <option value="completed_in_tax">Finish in Tax now (marks step done)</option>
                                        </select>
                                      </div>
                                      <div>
                                        <label htmlFor={`step-owner-${task.id}`} className="block text-xs font-medium text-primary-dark mb-1">
                                          Owner *
                                        </label>
                                        <input
                                          id={`step-owner-${task.id}`}
                                          type="text"
                                          required
                                          value={draft.owner}
                                          onChange={e => updateStepDraft(task.id, { owner: e.target.value })}
                                          placeholder="Staff owner"
                                          className="w-full min-h-11 px-2.5 py-2 border border-neutral-warm rounded-lg text-sm bg-white"
                                        />
                                      </div>
                                      <div>
                                        <label htmlFor={`step-proof-${task.id}`} className="block text-xs font-medium text-primary-dark mb-1">
                                          Proof / C-03 ref *
                                        </label>
                                        <input
                                          id={`step-proof-${task.id}`}
                                          type="text"
                                          required
                                          value={draft.proof}
                                          onChange={e => updateStepDraft(task.id, { proof: e.target.value })}
                                          placeholder="Receipt, step ID, or proof"
                                          className="w-full min-h-11 px-2.5 py-2 border border-neutral-warm rounded-lg text-sm bg-white"
                                        />
                                      </div>
                                    </div>

                                    {draft.disposition === 'completed_in_tax' && (
                                      <p className="text-xs text-amber-900">
                                        Finish in Tax now marks this step done at handoff and records the owner and proof in Tax history.
                                      </p>
                                    )}

                                    <div>
                                      <label htmlFor={`step-note-${task.id}`} className="block text-xs font-medium text-primary-dark mb-1">
                                        Handoff note (optional)
                                      </label>
                                      <input
                                        id={`step-note-${task.id}`}
                                        type="text"
                                        value={draft.note}
                                        onChange={e => updateStepDraft(task.id, { note: e.target.value })}
                                        placeholder="Optional handoff note shown in preserved history"
                                        className="w-full min-h-11 px-2.5 py-2 border border-neutral-warm rounded-lg text-sm bg-white"
                                      />
                                    </div>
                                  </div>
                                )
                              })}
                            </div>
                          )}
                        </div>
                      )
                    })}
                  </div>
                )}
              </div>

              <div className="rounded-xl bg-amber-50 border border-amber-300 p-3.5 text-xs text-amber-950 space-y-1.5" role="note">
                <p className="font-semibold text-amber-950">
                  Irreversible retirement — this cannot be undone.
                </p>
                <ul className="list-disc pl-4 space-y-0.5 text-amber-900">
                  <li>
                    {openCycles.length} open payroll cycle{openCycles.length === 1 ? '' : 's'} will close on retirement.
                  </li>
                  <li>
                    {preflight?.active_payroll_assignments_count ?? 0} active payroll assignment{(preflight?.active_payroll_assignments_count ?? 0) === 1 ? '' : 's'} will be paused with auto-generation disabled.
                  </li>
                  <li>
                    {dispositionCounts.completedInTax} step{dispositionCounts.completedInTax === 1 ? '' : 's'} will finish in Tax now (marked done at handoff) and {dispositionCounts.transferredToC03} step{dispositionCounts.transferredToC03 === 1 ? '' : 's'} will transfer to C-03.
                  </li>
                  <li>
                    Non-payroll operations (Bookkeeping, Compliance, General, Custom) and the Daily Task Board stay active for this client.
                  </li>
                </ul>
              </div>

              <div className="flex flex-wrap justify-end gap-2 pt-1">
                <button
                  type="button"
                  onClick={onClose}
                  disabled={submitting}
                  className="min-h-11 px-4 py-2 rounded-xl border border-neutral-warm text-sm font-medium text-primary-dark hover:bg-secondary disabled:opacity-50"
                >
                  Cancel
                </button>
                <button
                  type="submit"
                  disabled={submitting}
                  className="min-h-11 px-4 py-2 rounded-xl bg-primary text-white text-sm font-medium hover:bg-primary-dark disabled:opacity-50"
                >
                  {submitting ? 'Retiring Checklist...' : 'Confirm Retirement'}
                </button>
              </div>
            </form>
          )}
        </div>
      </div>
    </div>
  )
}
