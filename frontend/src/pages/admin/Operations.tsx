import { useCallback, useEffect, useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { api } from '../../lib/api'
import type {
  CurrentUser,
  PayrollChecklistBoardResponse,
  PayrollChecklistPeriodDetailResponse,
  PayrollChecklistRetiredClientEntry,
} from '../../lib/api'
import { formatDate, formatDateISO } from '../../lib/dateUtils'
import { getSafeExternalUrl } from '../../lib/safeExternalUrl'
import PayrollChecklistRetirementModal from '../../components/admin/PayrollChecklistRetirementModal'

interface SelectedCell {
  clientId: number
  clientName: string
  periodStart: string
  periodEnd: string
  periodId: number | null
  readOnly?: boolean
}

type ChecklistItem = PayrollChecklistPeriodDetailResponse['items'][0]

function addDaysToIsoDate(isoDate: string, days: number): string {
  const date = new Date(`${isoDate}T00:00:00`)
  date.setDate(date.getDate() + days)
  return formatDateISO(date)
}

interface RetiredConflictBanner {
  message: string
  boardUrl: string | null
  boardLabel: string
}

export default function OperationsPage() {
  useEffect(() => {
    document.title = 'Payroll Checklist Board | Cornerstone Admin'
  }, [])

  const [currentUser, setCurrentUser] = useState<CurrentUser | null>(null)
  const [startDate, setStartDate] = useState('')
  const [endDate, setEndDate] = useState('')
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [board, setBoard] = useState<PayrollChecklistBoardResponse | null>(null)
  const [selectedCell, setSelectedCell] = useState<SelectedCell | null>(null)
  const [drawerLoading, setDrawerLoading] = useState(false)
  const [drawerError, setDrawerError] = useState<string | null>(null)
  const [periodDetail, setPeriodDetail] = useState<PayrollChecklistPeriodDetailResponse | null>(null)
  const [savingItemId, setSavingItemId] = useState<number | null>(null)
  const [creatingPeriod, setCreatingPeriod] = useState(false)
  const [completingPeriod, setCompletingPeriod] = useState(false)
  const [reopeningPeriod, setReopeningPeriod] = useState(false)
  const [creatingNextPeriod, setCreatingNextPeriod] = useState(false)
  const [compactMode, setCompactMode] = useState(false)
  const [expandedItemDetails, setExpandedItemDetails] = useState<Record<number, boolean>>({})
  const [retiringClient, setRetiringClient] = useState<{ id: number; name: string } | null>(null)
  const [retiredConflictBanner, setRetiredConflictBanner] = useState<RetiredConflictBanner | null>(null)

  const [itemDrafts, setItemDrafts] = useState<Record<number, { note: string; proof_url: string }>>({})

  useEffect(() => {
    const today = new Date()
    const year = today.getFullYear()
    const month = today.getMonth()
    const start = new Date(year, month, 1)
    const end = new Date(year, month + 1, 0)
    setStartDate(formatDateISO(start))
    setEndDate(formatDateISO(end))
  }, [])

  useEffect(() => {
    if (typeof api.getCurrentUser !== 'function') return
    let active = true
    void api.getCurrentUser().then(result => {
      if (active && result.data) {
        setCurrentUser(result.data.user)
      }
    }).catch(() => {
      // Optional for role-gated retirement button; board itself stays usable
    })
    return () => {
      active = false
    }
  }, [])

  const loadBoard = useCallback(async (range?: { start?: string; end?: string }) => {
    const start = range?.start ?? startDate
    const end = range?.end ?? endDate
    if (!start || !end) return
    setLoading(true)
    setError(null)
    try {
      const result = await api.getPayrollChecklistBoard({ start, end })
      if (result.data) {
        setBoard(result.data)
      } else if (result.error) {
        setError(result.error)
      }
    } catch (err) {
      console.error('Failed to load payroll checklist board:', err)
      setError('Failed to load payroll checklist board')
    } finally {
      setLoading(false)
    }
  }, [startDate, endDate])

  useEffect(() => {
    loadBoard()
  }, [loadBoard])

  const loadPeriodDetail = useCallback(async (periodId: number) => {
    setDrawerLoading(true)
    setDrawerError(null)
    try {
      const result = await api.getPayrollChecklistPeriod(periodId)
      if (result.data) {
        setPeriodDetail(result.data)
        setExpandedItemDetails({})
        setItemDrafts(
          result.data.items.reduce((acc, item) => {
            acc[item.id] = { note: item.note || '', proof_url: item.proof_url || '' }
            return acc
          }, {} as Record<number, { note: string; proof_url: string }>)
        )
      } else if (result.error) {
        setDrawerError(result.error)
      }
    } catch (err) {
      console.error('Failed to load payroll period detail:', err)
      setDrawerError('Failed to load payroll period detail')
    } finally {
      setDrawerLoading(false)
    }
  }, [])

  const handleRetiredWriteConflict = useCallback(async (
    result: {
      status?: number
      code?: string
      error?: string
      payroll_run_board_url?: string | null
      payroll_run_board_label?: string
      retirement?: { payroll_run_board_url?: string | null; payroll_run_board_label?: string } | null
    },
    periodId?: number | null,
  ) => {
    if (result.status !== 409) return false

    if (result.code === 'payroll_checklist_retired') {
      setDrawerError(null)
      setRetiredConflictBanner({
        message: result.error || 'Payroll checklist has been retired for this client. The board has been refreshed with the latest status.',
        boardUrl:
          result.payroll_run_board_url ??
          result.retirement?.payroll_run_board_url ??
          board?.handoff_summary?.payroll_run_board_url ??
          null,
        boardLabel:
          result.payroll_run_board_label ||
          result.retirement?.payroll_run_board_label ||
          board?.handoff_summary?.payroll_run_board_label ||
          'Cornerstone Payroll → Client Inbox → Payroll Run Board',
      })
      await loadBoard()
      if (periodId) {
        await loadPeriodDetail(periodId)
      }
      return true
    }

    await loadBoard()
    if (periodId) {
      await loadPeriodDetail(periodId)
    }
    return false
  }, [board, loadBoard, loadPeriodDetail])

  const createPeriodForCell = useCallback(async (cell: SelectedCell) => {
    if (cell.readOnly) return null
    setCreatingPeriod(true)
    setDrawerError(null)
    try {
      const result = await api.createPayrollChecklistPeriod({
        client_id: cell.clientId,
        start: cell.periodStart,
        end: cell.periodEnd,
      })
      if (result.data) {
        await loadBoard()
        return result.data.period.id
      }
      if (result.error) {
        const handledRetired = await handleRetiredWriteConflict(result, null)
        if (!handledRetired) {
          setDrawerError(result.error)
        }
      }
      return null
    } catch (err) {
      console.error('Failed to create payroll period:', err)
      setDrawerError('Failed to create payroll period')
      return null
    } finally {
      setCreatingPeriod(false)
    }
  }, [handleRetiredWriteConflict, loadBoard])

  const openCell = async (cell: SelectedCell) => {
    setSelectedCell(cell)
    setPeriodDetail(null)
    setDrawerError(null)
    if (cell.readOnly) {
      if (cell.periodId) {
        await loadPeriodDetail(cell.periodId)
      }
      return
    }
    const periodId = cell.periodId || await createPeriodForCell(cell)
    if (periodId) {
      setSelectedCell(prev => prev ? { ...prev, periodId } : prev)
      await loadPeriodDetail(periodId)
    }
  }

  const openRetiredHistoricalPeriod = async (
    retiredClient: PayrollChecklistRetiredClientEntry,
    period: PayrollChecklistRetiredClientEntry['historical_periods'][number]
  ) => {
    await openCell({
      clientId: retiredClient.client_id,
      clientName: retiredClient.client_name,
      periodStart: period.period_start,
      periodEnd: period.period_end,
      periodId: period.checklist_period_id,
      readOnly: true,
    })
  }

  const closeDrawer = () => {
    setSelectedCell(null)
    setPeriodDetail(null)
    setDrawerError(null)
  }

  const handleToggleItem = async (item: ChecklistItem, done: boolean) => {
    if (periodDetail?.read_only) return
    setSavingItemId(item.id)
    setDrawerError(null)
    try {
      const result = await api.togglePayrollChecklistItem(item.id, done)
      if (result.error) {
        const handledRetired = await handleRetiredWriteConflict(result, selectedCell?.periodId)
        if (!handledRetired) {
          setDrawerError(result.error)
        }
      } else if (selectedCell?.periodId) {
        await loadPeriodDetail(selectedCell.periodId)
        await loadBoard()
      }
    } catch (err) {
      console.error('Failed to toggle checklist step:', err)
      setDrawerError('Failed to toggle checklist step')
    } finally {
      setSavingItemId(null)
    }
  }

  const handleItemDraftChange = (itemId: number, patch: Partial<{ note: string; proof_url: string }>) => {
    setItemDrafts(prev => ({
      ...prev,
      [itemId]: {
        ...prev[itemId],
        ...patch,
      },
    }))
  }

  const toggleItemDetails = (itemId: number) => {
    setExpandedItemDetails(prev => ({
      ...prev,
      [itemId]: !prev[itemId],
    }))
  }

  const handleSaveItem = async (itemId: number) => {
    if (periodDetail?.read_only) return
    const draft = itemDrafts[itemId]
    if (!draft) return

    setSavingItemId(itemId)
    setDrawerError(null)
    try {
      const result = await api.updatePayrollChecklistItem(itemId, {
        note: draft.note,
        proof_url: draft.proof_url || undefined,
      })
      if (result.error) {
        const handledRetired = await handleRetiredWriteConflict(result, selectedCell?.periodId)
        if (!handledRetired) {
          setDrawerError(result.error)
        }
      } else if (selectedCell?.periodId) {
        await loadPeriodDetail(selectedCell.periodId)
      }
    } catch (err) {
      console.error('Failed to save checklist step:', err)
      setDrawerError('Failed to save checklist step')
    } finally {
      setSavingItemId(null)
    }
  }

  const handleCompletePeriod = async () => {
    if (!selectedCell?.periodId || periodDetail?.read_only) return
    setCompletingPeriod(true)
    setDrawerError(null)
    try {
      const result = await api.completePayrollChecklistPeriod(selectedCell.periodId)
      if (result.error) {
        const handledRetired = await handleRetiredWriteConflict(result, selectedCell.periodId)
        if (!handledRetired) {
          setDrawerError(result.error)
        }
      } else {
        await loadPeriodDetail(selectedCell.periodId)
        await loadBoard()
      }
    } catch (err) {
      console.error('Failed to complete payroll period:', err)
      setDrawerError('Failed to complete payroll period')
    } finally {
      setCompletingPeriod(false)
    }
  }

  const handleReopenPeriod = async () => {
    if (!selectedCell?.periodId || periodDetail?.read_only) return
    setReopeningPeriod(true)
    setDrawerError(null)
    try {
      const result = await api.reopenPayrollChecklistPeriod(selectedCell.periodId)
      if (result.error) {
        const handledRetired = await handleRetiredWriteConflict(result, selectedCell.periodId)
        if (!handledRetired) {
          setDrawerError(result.error)
        }
      } else {
        await loadPeriodDetail(selectedCell.periodId)
        await loadBoard()
      }
    } catch (err) {
      console.error('Failed to reopen payroll period:', err)
      setDrawerError('Failed to reopen payroll period')
    } finally {
      setReopeningPeriod(false)
    }
  }

  const handleCreateNextPeriod = async () => {
    if (!selectedCell || periodDetail?.read_only) return

    const nextStart = addDaysToIsoDate(selectedCell.periodEnd, 1)
    const nextEnd = addDaysToIsoDate(nextStart, 13)
    setCreatingNextPeriod(true)
    setDrawerError(null)
    try {
      const result = await api.createPayrollChecklistPeriod({
        client_id: selectedCell.clientId,
        start: nextStart,
        end: nextEnd,
      })
      if (result.data) {
        const nextBoardEnd = endDate && nextEnd > endDate ? nextEnd : endDate
        if (nextBoardEnd && nextBoardEnd !== endDate) {
          setEndDate(nextBoardEnd)
        }
        await loadBoard({ end: nextBoardEnd || nextEnd })
        setSelectedCell(prev => prev ? {
          ...prev,
          periodStart: nextStart,
          periodEnd: nextEnd,
          periodId: result.data!.period.id,
        } : prev)
        await loadPeriodDetail(result.data.period.id)
      } else if (result.error) {
        const handledRetired = await handleRetiredWriteConflict(result, selectedCell.periodId)
        if (!handledRetired) {
          setDrawerError(result.error)
        }
      }
    } catch (err) {
      console.error('Failed to create next payroll period:', err)
      setDrawerError('Failed to create next payroll period')
    } finally {
      setCreatingNextPeriod(false)
    }
  }

  const handleRetryCreatePeriod = async () => {
    if (!selectedCell || selectedCell.readOnly) return
    if (selectedCell.periodId) {
      await loadPeriodDetail(selectedCell.periodId)
      return
    }
    const periodId = await createPeriodForCell(selectedCell)
    if (periodId) {
      setSelectedCell(prev => prev ? { ...prev, periodId } : prev)
      await loadPeriodDetail(periodId)
    }
  }

  const rows = useMemo(() => board?.rows || [], [board])
  // Rollout gate (PAYROLL_CHECKLIST_RETIREMENT_ENABLED): fail closed while loading or when unknown.
  const retirementEnabled = board?.payroll_checklist_retirement_enabled === true
  const retiredClients = useMemo(
    () => (retirementEnabled ? board?.retired_clients || [] : []),
    [board, retirementEnabled]
  )
  const handoffSummary = retirementEnabled ? board?.handoff_summary : undefined
  const drawerReadOnly = Boolean(periodDetail?.read_only || selectedCell?.readOnly)
  const drawerRetirement = periodDetail?.retirement || null
  const summaryBoardUrl = getSafeExternalUrl(handoffSummary?.payroll_run_board_url)
  const drawerBoardUrl = getSafeExternalUrl(drawerRetirement?.payroll_run_board_url)
  const conflictBoardUrl = getSafeExternalUrl(retiredConflictBanner?.boardUrl)

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-3">
        <div>
          <h1 className="text-2xl sm:text-3xl font-bold text-primary-dark tracking-tight">Payroll Checklist Board</h1>
          <p className="text-text-muted mt-1">
            {retirementEnabled
              ? 'Active rows track clients pending C-03 Payroll Run Board cutover. Moved clients stay below as read-only history, while non-payroll operations and Daily Tasks stay active in Tax.'
              : 'Rows are clients, columns are payroll periods. Click any cell to check off steps.'}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2 text-xs">
          <Link
            to="/admin/tasks"
            className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-lg border border-neutral-warm bg-white text-primary-dark font-medium hover:bg-secondary"
          >
            Daily Task Board
          </Link>
          {handoffSummary && (
            <>
              <span className="px-2.5 py-1 rounded-full bg-amber-100 text-amber-800 font-medium">
                {handoffSummary.pending_count} pending in Tax
              </span>
              <span className="px-2.5 py-1 rounded-full bg-emerald-100 text-emerald-800 font-medium">
                {handoffSummary.retired_count} moved to Payroll Run Board
              </span>
              {summaryBoardUrl ? (
                <a
                  href={summaryBoardUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-lg bg-primary text-white font-medium hover:bg-primary-dark"
                >
                  Open Payroll Run Board{' '}
                  <span aria-hidden="true">↗</span>
                  <span className="sr-only"> (opens in new tab)</span>
                </a>
              ) : (
                <span className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-lg bg-secondary text-primary-dark font-medium">
                  {handoffSummary.payroll_run_board_label || 'Cornerstone Payroll → Client Inbox → Payroll Run Board'}
                </span>
              )}
            </>
          )}
        </div>
      </div>

      <div className="bg-white rounded-2xl border border-neutral-warm shadow-sm p-4 sm:p-5">
        <div className="flex flex-col sm:flex-row gap-2">
          <input
            type="date"
            value={startDate}
            onChange={(e) => setStartDate(e.target.value)}
            className="min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
          />
          <input
            type="date"
            value={endDate}
            onChange={(e) => setEndDate(e.target.value)}
            className="min-h-11 px-3 py-2 border border-neutral-warm rounded-xl text-sm"
          />
          <button
            type="button"
            onClick={() => { void loadBoard() }}
            className="min-h-11 px-4 py-2 rounded-xl text-sm font-medium bg-primary text-white hover:bg-primary-dark"
          >
            Refresh Board
          </button>
          <button
            type="button"
            onClick={() => setCompactMode(prev => !prev)}
            className="min-h-11 px-4 py-2 rounded-xl text-sm font-medium border border-neutral-warm text-primary-dark hover:bg-secondary"
          >
            {compactMode ? 'Standard Mode' : 'Compact Mode'}
          </button>
        </div>
      </div>

      {retiredConflictBanner && (
        <div
          role="alert"
          className="rounded-xl border border-amber-300 bg-amber-50 p-4 text-sm text-amber-950 flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3"
        >
          <div className="space-y-1">
            <p className="font-semibold">Payroll checklist retired — board refreshed</p>
            <p className="text-xs text-amber-900">{retiredConflictBanner.message}</p>
          </div>
          <div className="flex flex-wrap items-center gap-2 shrink-0">
            {conflictBoardUrl ? (
              <a
                href={conflictBoardUrl}
                target="_blank"
                rel="noopener noreferrer"
                className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-lg bg-primary text-white text-xs font-medium hover:bg-primary-dark"
              >
                Open Payroll Run Board{' '}
                <span aria-hidden="true">↗</span>
                <span className="sr-only"> (opens in new tab)</span>
              </a>
            ) : (
              <span className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-lg bg-white border border-amber-300 text-xs font-medium text-amber-950">
                {retiredConflictBanner.boardLabel}
              </span>
            )}
            <button
              type="button"
              onClick={() => setRetiredConflictBanner(null)}
              className="min-h-11 inline-flex items-center px-3 py-2 rounded-lg border border-amber-300 text-xs font-medium text-amber-950 hover:bg-amber-100"
            >
              Dismiss
            </button>
          </div>
        </div>
      )}

      {error && (
        <div className="bg-red-50 text-red-700 border border-red-200 rounded-xl p-3 text-sm">
          {error}
        </div>
      )}

      {loading ? (
        <div className="py-12 flex justify-center">
          <div className="animate-spin w-8 h-8 border-4 border-primary border-t-transparent rounded-full" />
        </div>
      ) : !board || rows.length === 0 ? (
        <div className="bg-white rounded-2xl border border-neutral-warm shadow-sm p-8 text-center text-text-muted">
          {retiredClients.length > 0
            ? 'No active Tax payroll checklist clients remain in this range. Moved clients are listed below with read-only history.'
            : 'No payroll checklist rows found in this period range.'}
        </div>
      ) : (
        <div className="bg-white rounded-2xl border border-neutral-warm shadow-sm overflow-auto">
          <table className={`min-w-full ${compactMode ? 'text-xs' : 'text-sm'}`}>
            <thead className="bg-secondary">
              <tr>
                <th className="text-left p-3 font-semibold text-primary-dark sticky left-0 bg-secondary z-10">Client</th>
                {board.periods.map(period => (
                  <th key={`${period.start}-${period.end}`} className={`text-left p-3 font-semibold text-primary-dark ${compactMode ? 'min-w-[130px]' : 'min-w-[170px]'}`}>
                    {period.label}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {rows.map(row => (
                <tr key={row.client_id} className="border-t border-neutral-warm">
                  <td className="p-3 font-medium text-primary-dark sticky left-0 bg-white z-10 align-top">
                    <div className="space-y-1.5">
                      <div>{row.client_name}</div>
                      {retirementEnabled && currentUser?.is_admin && (
                        <button
                          type="button"
                          onClick={() => setRetiringClient({ id: row.client_id, name: row.client_name })}
                          className="min-h-11 inline-flex items-center text-xs font-medium text-primary hover:text-primary-dark underline"
                        >
                          Retire to Payroll
                        </button>
                      )}
                    </div>
                  </td>
                  {row.cells.map(cell => (
                    <td key={`${row.client_id}-${cell.period_start}`} className="p-3">
                      {(() => {
                        const isCompleted = cell.status === 'completed'
                        const isInProgress = !isCompleted && cell.done_count > 0
                        const cellClasses = isCompleted
                          ? 'border-emerald-300 bg-emerald-50 text-emerald-800'
                          : isInProgress
                            ? 'border-amber-300 bg-amber-50 text-amber-800'
                            : 'border-slate-300 bg-slate-50 text-slate-800 hover:bg-slate-100'
                        return (
                          <button
                            type="button"
                            onClick={() => openCell({
                              clientId: row.client_id,
                              clientName: row.client_name,
                              periodStart: cell.period_start,
                              periodEnd: cell.period_end,
                              periodId: cell.checklist_period_id,
                            })}
                            className={`w-full ${compactMode ? 'min-h-11' : 'min-h-14'} px-3 py-2 rounded-lg border text-left ${cellClasses}`}
                          >
                            <div className={`${compactMode ? 'text-base' : 'text-lg'} font-semibold leading-tight`}>
                              {cell.done_count}/{cell.total_count}
                            </div>
                            <div className="text-xs opacity-80">
                              {cell.status === 'completed' ? 'Done' : 'Open'}
                            </div>
                          </button>
                        )
                      })()}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {!loading && retiredClients.length > 0 && (
        <section aria-labelledby="moved-payroll-clients-heading" className="space-y-3">
          <div>
            <h2 id="moved-payroll-clients-heading" className="text-lg font-bold text-primary-dark">
              Moved to Payroll Run Board (Read-Only History)
            </h2>
            <p className="text-sm text-text-muted">
              Automatic generation and Tax checklist edits are fenced for these clients. Track active payroll runs in Cornerstone Payroll; inspect historical Tax cycles below.
            </p>
          </div>

          <div className="space-y-3">
            {retiredClients.map(entry => {
              const boardUrl = getSafeExternalUrl(entry.retirement.payroll_run_board_url)
              return (
                <div
                  key={entry.client_id}
                  className="bg-white rounded-2xl border border-neutral-warm shadow-sm p-4 sm:p-5 space-y-3"
                >
                  <div className="flex flex-col sm:flex-row sm:items-start sm:justify-between gap-3">
                    <div className="space-y-1">
                      <div className="flex flex-wrap items-center gap-2">
                        <Link
                          to={`/admin/clients/${entry.client_id}`}
                          className="min-h-11 inline-flex items-center text-base font-semibold text-primary-dark hover:underline"
                        >
                          {entry.client_name}
                        </Link>
                        <span className="px-2 py-0.5 rounded-full text-xs font-medium bg-slate-100 text-slate-700 border border-slate-200">
                          Retired · Read-only history
                        </span>
                      </div>
                      <p className="text-xs text-text-muted">
                        Moved {formatDate(entry.retirement.retired_at)} · C-03 ref: <span className="font-medium text-primary-dark">{entry.retirement.c03_verification_reference}</span>
                        {entry.retirement.open_cycles_accounted_count > 0 && (
                          <>
                            {' · '}
                            {entry.retirement.open_cycles_accounted_count} open cycle{entry.retirement.open_cycles_accounted_count === 1 ? '' : 's'} accounted for
                            {entry.retirement.transferred_steps_count > 0 ? ` (${entry.retirement.transferred_steps_count} transferred to C-03)` : ''}
                          </>
                        )}
                      </p>
                      <p className="text-xs text-text-muted">
                        Active run tracker: <span className="font-medium text-primary-dark">{entry.retirement.payroll_run_board_label}</span>
                      </p>
                    </div>

                    <div className="flex flex-wrap items-center gap-2">
                      {boardUrl ? (
                        <a
                          href={boardUrl}
                          target="_blank"
                          rel="noopener noreferrer"
                          className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-xl bg-primary text-white text-xs font-medium hover:bg-primary-dark"
                        >
                          Open Payroll Run Board{' '}
                          <span aria-hidden="true">↗</span>
                          <span className="sr-only"> (opens in new tab)</span>
                        </a>
                      ) : (
                        <span className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-xl bg-secondary text-primary-dark text-xs font-medium">
                          {entry.retirement.payroll_run_board_label || 'Track in Payroll Run Board (C-03)'}
                        </span>
                      )}
                    </div>
                  </div>

                  {entry.historical_periods.length === 0 ? (
                    <p className="text-xs text-text-muted italic">No historical Tax payroll cycles recorded for this client.</p>
                  ) : (
                    <div className="space-y-1.5">
                      <p className="text-xs font-medium text-text-muted">
                        Preserved Tax history ({entry.historical_periods_count} period{entry.historical_periods_count === 1 ? '' : 's'})
                      </p>
                      <div className="flex flex-wrap gap-2">
                        {entry.historical_periods.map(period => (
                          <button
                            key={period.checklist_period_id}
                            type="button"
                            onClick={() => { void openRetiredHistoricalPeriod(entry, period) }}
                            className="min-h-11 px-3 py-2 rounded-lg border border-neutral-warm bg-secondary/40 hover:bg-secondary text-left text-xs"
                          >
                            <span className="font-semibold text-primary-dark">{period.label}</span>
                            <span className="ml-2 text-text-muted">
                              {period.done_count}/{period.total_count} · {period.status === 'transferred' ? 'Transferred to C-03' : period.status === 'completed' ? 'Completed' : 'Archived'}
                            </span>
                          </button>
                        ))}
                      </div>
                    </div>
                  )}
                </div>
              )
            })}
          </div>
        </section>
      )}

      {selectedCell && (
        <div className="fixed inset-0 bg-black/40 z-50 flex justify-end">
          <div className="w-full max-w-xl h-full bg-white shadow-xl overflow-y-auto p-5 space-y-4">
            <div className="flex items-center justify-between">
              <div>
                <h2 className="text-lg font-semibold text-primary-dark">{selectedCell.clientName}</h2>
                <p className="text-sm text-text-muted">
                  Period: {formatDate(selectedCell.periodStart)} - {formatDate(selectedCell.periodEnd)}
                </p>
              </div>
              <button
                type="button"
                onClick={closeDrawer}
                className="min-h-11 min-w-11 inline-flex items-center justify-center px-3 py-2 rounded-lg text-sm font-medium text-primary hover:text-primary-dark"
              >
                Close
              </button>
            </div>

            {retiredConflictBanner && (
              <div role="alert" className="rounded-xl border border-amber-300 bg-amber-50 p-3.5 text-sm text-amber-950 space-y-2">
                <p className="font-semibold">This client&apos;s payroll checklist was retired</p>
                <p className="text-xs text-amber-900">{retiredConflictBanner.message}</p>
                {conflictBoardUrl ? (
                  <a
                    href={conflictBoardUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-lg bg-primary text-white text-xs font-medium hover:bg-primary-dark"
                  >
                    Open Payroll Run Board{' '}
                    <span aria-hidden="true">↗</span>
                    <span className="sr-only"> (opens in new tab)</span>
                  </a>
                ) : (
                  <p className="text-xs font-medium text-amber-950">{retiredConflictBanner.boardLabel}</p>
                )}
              </div>
            )}

            {drawerError && (
              <div className="bg-red-50 text-red-700 border border-red-200 rounded-lg p-3 text-sm">
                {drawerError}
              </div>
            )}

            {creatingPeriod ? (
              <div className="space-y-3">
                <p className="text-sm text-text-muted">Creating payroll period...</p>
              </div>
            ) : drawerLoading ? (
              <div className="py-10 flex justify-center">
                <div className="animate-spin w-6 h-6 border-4 border-primary border-t-transparent rounded-full" />
              </div>
            ) : periodDetail ? (
              <div className="space-y-4">
                {drawerReadOnly && (
                  <div className="rounded-xl border border-slate-300 bg-slate-50 p-3.5 space-y-2 text-sm">
                    <p className="font-semibold text-primary-dark">
                      Read-only historical record — moved to Payroll Run Board
                    </p>
                    {drawerRetirement && (
                      <p className="text-xs text-text-muted">
                        Retired {formatDate(drawerRetirement.retired_at)} · C-03 ref: {drawerRetirement.c03_verification_reference} (verified by {drawerRetirement.c03_verified_by}).
                        Checklist changes are disabled in Tax.
                      </p>
                    )}
                    {drawerBoardUrl ? (
                      <a
                        href={drawerBoardUrl}
                        target="_blank"
                        rel="noopener noreferrer"
                        className="min-h-11 inline-flex items-center px-3.5 py-2 rounded-lg bg-primary text-white text-xs font-medium hover:bg-primary-dark"
                      >
                        Open Payroll Run Board{' '}
                        <span aria-hidden="true">↗</span>
                        <span className="sr-only"> (opens in new tab)</span>
                      </a>
                    ) : (
                      <p className="text-xs font-medium text-primary-dark">
                        Destination: {drawerRetirement?.payroll_run_board_label || 'Cornerstone Payroll → Client Inbox → Payroll Run Board'}
                      </p>
                    )}
                  </div>
                )}

                <div className="flex items-center justify-between">
                  <span className={`text-xs px-2 py-1 rounded font-medium ${
                    periodDetail.period.status === 'completed'
                      ? 'bg-emerald-100 text-emerald-700'
                      : periodDetail.period.status === 'transferred'
                        ? 'bg-slate-200 text-slate-800'
                        : 'bg-amber-100 text-amber-700'
                  }`}>
                    {periodDetail.period.status === 'transferred' ? 'transferred to C-03' : periodDetail.period.status}
                  </span>
                  <span className="text-xs text-text-muted">{periodDetail.period.done_count}/{periodDetail.period.total_count} done</span>
                </div>

                <div className="space-y-3">
                  {periodDetail.items.map(item => {
                    const draft = itemDrafts[item.id] || { note: '', proof_url: '' }
                    const saving = savingItemId === item.id
                    const detailsExpanded = !!expandedItemDetails[item.id]

                    if (drawerReadOnly) {
                      const disp = item.handoff_disposition
                      return (
                        <div key={item.id} className="border border-neutral-warm rounded-lg p-3 space-y-1.5 bg-slate-50/50">
                          <div className="flex items-start justify-between gap-2">
                            <p className="font-medium text-primary-dark">{item.position}. {item.label}</p>
                            <span className={`px-2 py-0.5 rounded text-xs font-medium shrink-0 ${
                              item.done
                                ? 'bg-emerald-100 text-emerald-800'
                                : disp?.disposition === 'transferred_to_c03'
                                  ? 'bg-blue-100 text-blue-800'
                                  : 'bg-slate-200 text-slate-700'
                            }`}>
                              {item.done ? 'Done' : disp?.disposition === 'transferred_to_c03' ? 'Transferred to C-03' : 'Open at handoff'}
                            </span>
                          </div>
                          {item.completed_by && item.completed_at && (
                            <p className="text-xs text-text-muted">
                              Completed by {item.completed_by.name} on {formatDate(item.completed_at)}
                            </p>
                          )}
                          {item.note && (
                            <p className="text-xs text-primary-dark whitespace-pre-wrap">Note: {item.note}</p>
                          )}
                          {(() => {
                            const proofUrl = getSafeExternalUrl(item.proof_url)
                            return proofUrl ? (
                              <p className="text-xs">
                                <a
                                  href={proofUrl}
                                  target="_blank"
                                  rel="noopener noreferrer"
                                  className="min-h-11 inline-flex items-center text-primary underline"
                                >
                                  Preserved proof link{' '}
                                  <span aria-hidden="true">↗</span>
                                  <span className="sr-only"> (opens in new tab)</span>
                                </a>
                              </p>
                            ) : null
                          })()}
                          {disp && (
                            <div className="mt-1.5 rounded-lg bg-white border border-neutral-warm p-2 text-xs text-text-muted space-y-0.5">
                              <p className="font-medium text-primary-dark">
                                Handoff disposition: {disp.disposition === 'transferred_to_c03' ? `Transferred to ${disp.c03_label}` : 'Completed in Tax at handoff'}
                              </p>
                              <p>Owner: {disp.owner} · Proof: {disp.proof}</p>
                              {disp.note && <p>Handoff note: {disp.note}</p>}
                            </div>
                          )}
                        </div>
                      )
                    }

                    return (
                      <div key={item.id} className="border border-neutral-warm rounded-lg p-3 space-y-2">
                        <label className="min-h-11 flex items-start gap-3">
                          <input
                            type="checkbox"
                            checked={item.done}
                            onChange={(e) => handleToggleItem(item, e.target.checked)}
                            disabled={saving}
                            className="mt-1 h-5 w-5"
                          />
                          <div className="flex-1">
                            <p className="font-medium text-primary-dark">{item.position}. {item.label}</p>
                            {item.completed_by && item.completed_at && (
                              <p className="text-xs text-text-muted">
                                Completed by {item.completed_by.name} on {formatDate(item.completed_at)}
                              </p>
                            )}
                          </div>
                        </label>
                        <button
                          type="button"
                          onClick={() => toggleItemDetails(item.id)}
                          className="min-h-11 inline-flex items-center text-sm text-primary hover:text-primary-dark underline"
                        >
                          {detailsExpanded ? 'Hide note/proof' : 'Add note/proof'}
                        </button>
                        {detailsExpanded && (
                          <div className="space-y-2">
                            <input
                              type="text"
                              value={draft.note}
                              onChange={(e) => handleItemDraftChange(item.id, { note: e.target.value })}
                              placeholder="Note"
                              className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-lg text-sm"
                            />
                            <input
                              type="url"
                              value={draft.proof_url}
                              onChange={(e) => handleItemDraftChange(item.id, { proof_url: e.target.value })}
                              placeholder="Proof URL (optional)"
                              className="w-full min-h-11 px-3 py-2 border border-neutral-warm rounded-lg text-sm"
                            />
                            <button
                              type="button"
                              onClick={() => handleSaveItem(item.id)}
                              disabled={saving}
                              className="min-h-11 px-3 py-2 rounded-lg bg-secondary text-primary-dark text-sm font-medium hover:bg-secondary-dark disabled:opacity-50"
                            >
                              {saving ? 'Saving...' : 'Save note/proof'}
                            </button>
                          </div>
                        )}
                      </div>
                    )
                  })}
                </div>

                {!drawerReadOnly && (
                  <div className="flex flex-wrap gap-2 pt-1">
                    {periodDetail.period.status === 'open' ? (
                      <button
                        type="button"
                        onClick={handleCompletePeriod}
                        disabled={completingPeriod}
                        className="min-h-11 px-4 py-2 rounded-lg bg-emerald-600 text-white text-sm font-medium hover:bg-emerald-700 disabled:opacity-50"
                      >
                        {completingPeriod ? 'Completing...' : 'Mark Period Complete'}
                      </button>
                    ) : (
                      <button
                        type="button"
                        onClick={handleReopenPeriod}
                        disabled={reopeningPeriod}
                        className="min-h-11 px-4 py-2 rounded-lg bg-amber-500 text-white text-sm font-medium hover:bg-amber-600 disabled:opacity-50"
                      >
                        {reopeningPeriod ? 'Reopening...' : 'Reopen Period'}
                      </button>
                    )}
                    <button
                      type="button"
                      onClick={handleCreateNextPeriod}
                      disabled={creatingNextPeriod}
                      className="min-h-11 px-4 py-2 rounded-lg border border-neutral-warm text-sm font-medium text-primary hover:bg-secondary disabled:opacity-50"
                    >
                      {creatingNextPeriod ? 'Creating Next...' : 'Create Next Period'}
                    </button>
                  </div>
                )}
                <Link
                  to={`/admin/clients/${selectedCell.clientId}`}
                  className="min-h-11 inline-flex items-center text-sm text-primary hover:text-primary-dark underline"
                >
                  Open client details
                </Link>
              </div>
            ) : (
              <div className="space-y-3">
                <p className="text-sm text-text-muted">Unable to open this period yet.</p>
                {!selectedCell.readOnly && (
                  <button
                    type="button"
                    onClick={handleRetryCreatePeriod}
                    className="min-h-11 px-4 py-2 rounded-lg bg-primary text-white text-sm font-medium hover:bg-primary-dark"
                  >
                    Retry opening period
                  </button>
                )}
              </div>
            )}
          </div>
        </div>
      )}

      {retirementEnabled && retiringClient && (
        <PayrollChecklistRetirementModal
          clientId={retiringClient.id}
          clientName={retiringClient.name}
          defaultVerifiedBy={currentUser?.full_name || ''}
          onClose={() => setRetiringClient(null)}
          onRetired={() => {
            setRetiringClient(null)
            closeDrawer()
            void loadBoard()
          }}
        />
      )}
    </div>
  )
}
