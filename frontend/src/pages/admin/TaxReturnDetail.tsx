import { useState, useEffect, useEffectEvent } from 'react'
import { useParams, Link } from 'react-router-dom'
import { motion, AnimatePresence } from 'framer-motion'
import { api } from '../../lib/api'
import type { Document } from '../../lib/api'
import { formatDate, formatDateTime } from '../../lib/dateUtils'
import { getFilingStatusLabel } from '../../lib/constants'
import NotFound from '../../components/common/NotFound'
import DocumentUpload from '../../components/admin/DocumentUpload'
import PayrollNoticeCue from '../../components/admin/PayrollNoticeCue'
import { FadeUp, StaggerContainer, StaggerItem } from '../../components/ui/MotionComponents'

// Define types locally to avoid Vite import caching issues
interface IncomeSourceLocal {
  id: number
  source_type: string
  payer_name: string
  notes?: string | null
}

interface FeeLineItemLocal {
  label: string
  amount_cents: number
  notes?: string | null
}

interface TaxReturnDetailLocal {
  id: number
  tax_year: number
  return_type: string
  form_type: string | null
  jurisdiction: string
  source: string
  priority: string
  notes: string | null
  received_at: string | null
  due_on: string | null
  payment_status: string
  base_fee_cents: number
  discount_amount_cents: number
  discount_reason: string | null
  amount_paid_cents: number
  fee_line_items: FeeLineItemLocal[]
  fee_line_items_total_cents: number
  final_fee_cents: number
  balance_due_cents: number
  paid_at: string | null
  payment_notes: string | null
  filing_status: string
  filed_at: string | null
  drt_confirmation: string | null
  irs_confirmation: string | null
  tax_outcome_status: string
  tax_outcome_amount_cents: number
  tax_outcome_notes: string | null
  portal_visible: boolean
  documents_enabled: boolean
  signature_status: string
  signature_requested_at: string | null
  signed_at: string | null
  completed_at: string | null
  created_at: string
  updated_at: string
  client: {
    id: number
    full_name: string
    email: string
    phone: string
    filing_status: string
    has_portal_access?: boolean
    portal_invite_pending?: boolean
  }
  workflow_stage: {
    id: number
    name: string
    slug: string
    color: string
  } | null
  assigned_to: {
    id: number
    name: string
    email: string
  } | null
  reviewed_by: {
    id: number
    name: string
  } | null
  income_sources: IncomeSourceLocal[]
  documents: Document[]
  workflow_events: Array<{
    id: number
    event_type: string
    old_value: string | null
    new_value: string | null
    description: string
    actor: string
    created_at: string
  }>
}

interface WorkflowStageLocal {
  id: number
  name: string
  slug: string
  position: number
  color: string | null
  notify_client: boolean
}

interface UserSummaryLocal {
  id: number
  email: string
  first_name: string | null
  last_name: string | null
  full_name: string
  role: string
}

// Income source types
const INCOME_SOURCE_TYPES = [
  { value: 'w2', label: 'W-2 (Employment)' },
  { value: '1099', label: '1099 (Contractor/Freelance)' },
  { value: 'business', label: 'Business Income' },
  { value: 'rental', label: 'Rental Income' },
  { value: 'investment', label: 'Investment Income' },
  { value: 'retirement', label: 'Retirement Income' },
  { value: 'social_security', label: 'Social Security' },
  { value: 'other', label: 'Other' },
]

// Icons
const EditIcon = () => (
  <svg className="h-4 w-4" fill="none" aria-hidden="true" viewBox="0 0 24 24" stroke="currentColor">
    <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M11 5H6a2 2 0 00-2 2v11a2 2 0 002 2h11a2 2 0 002-2v-5m-1.414-9.414a2 2 0 112.828 2.828L11.828 15H9v-2.828l8.586-8.586z" />
  </svg>
)

const PlusIcon = () => (
  <svg className="h-4 w-4" fill="none" aria-hidden="true" viewBox="0 0 24 24" stroke="currentColor">
    <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M12 4v16m8-8H4" />
  </svg>
)

const TrashIcon = () => (
  <svg className="h-4 w-4" fill="none" aria-hidden="true" viewBox="0 0 24 24" stroke="currentColor">
    <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M19 7l-.867 12.142A2 2 0 0116.138 21H7.862a2 2 0 01-1.995-1.858L5 7m5 4v6m4-6v6m1-10V4a1 1 0 00-1-1h-4a1 1 0 00-1 1v3M4 7h16" />
  </svg>
)

const UserIcon = () => (
  <svg className="h-4 w-4" fill="none" aria-hidden="true" viewBox="0 0 24 24" stroke="currentColor">
    <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M16 7a4 4 0 11-8 0 4 4 0 018 0zM12 14a7 7 0 00-7 7h14a7 7 0 00-7-7z" />
  </svg>
)

const dollarsFromCents = (cents: number | null | undefined) => ((cents || 0) / 100).toFixed(2)
const centsFromDollars = (value: string) => Math.round((parseFloat(value || '0') || 0) * 100)
const labelize = (value: string | null | undefined) => (value || '').replaceAll('_', ' ').replace(/\b\w/g, c => c.toUpperCase())
const apiErrorMessage = (result: { error?: string; errors?: string[] }, fallback: string) => {
  if (result.errors?.length) return result.errors.join(', ')
  return result.error || fallback
}

const SIGNATURE_REQUEST_STAGE_SLUGS = ['ready_to_sign', 'filing', 'ready_for_pickup', 'complete']
const SIGNATURE_COMPLETE_STAGE_SLUGS = ['filing', 'ready_for_pickup', 'complete']

const getSignatureStatusLabel = (status: string) => {
  const labels: Record<string, string> = {
    not_needed: 'Not needed yet',
    requested: 'Signature requested',
    signed: 'Signed',
    waived: 'Waived',
  }
  return labels[status] || labelize(status)
}

const signatureStatusOptionsForStage = (requiresSignatureRequest: boolean) => [
  { value: 'not_needed', label: 'Not Needed' },
  ...(requiresSignatureRequest ? [{ value: 'requested', label: 'Requested' }] : []),
  { value: 'signed', label: 'Signed' },
  { value: 'waived', label: 'Waived' },
]

export default function TaxReturnDetailPage() {
  useEffect(() => { document.title = 'Tax Return Details | Cornerstone Admin' }, [])

  const { id } = useParams<{ id: string }>()
  const [taxReturn, setTaxReturn] = useState<TaxReturnDetailLocal | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  // Dropdown data
  const [stages, setStages] = useState<WorkflowStageLocal[]>([])
  const [users, setUsers] = useState<UserSummaryLocal[]>([])
  
  // Edit states
  const [saving, setSaving] = useState(false)
  const [editingNotes, setEditingNotes] = useState(false)
  const [notes, setNotes] = useState('')
  const [paymentForm, setPaymentForm] = useState({
    payment_status: 'unpaid',
    base_fee: '0.00',
    fee_line_items: [] as Array<{ id: string; label: string; amount: string; notes: string }>,
    discount_amount: '0.00',
    discount_reason: '',
    amount_paid: '0.00',
    payment_notes: '',
    tax_outcome_status: 'unknown',
    tax_outcome_amount: '0.00',
    tax_outcome_notes: '',
  })
  const [filingForm, setFilingForm] = useState({
    filing_status: 'not_filed',
    filed_at: '',
    drt_confirmation: '',
    irs_confirmation: '',
  })
  const [portalForm, setPortalForm] = useState({
    portal_visible: false,
    documents_enabled: true,
    signature_status: 'not_needed',
  })
  const [detailsForm, setDetailsForm] = useState({
    return_type: 'individual',
    form_type: '',
    jurisdiction: 'both',
    priority: 'normal',
    due_on: '',
  })

  // Income source modal
  const [showIncomeModal, setShowIncomeModal] = useState(false)
  const [editingIncomeSource, setEditingIncomeSource] = useState<IncomeSourceLocal | null>(null)
  const [incomeForm, setIncomeForm] = useState({ source_type: 'w2', payer_name: '', notes: '' })
  const [incomeError, setIncomeError] = useState<string | null>(null)

  // Deduplicate users by full_name (CST-5: Leon appears twice)
  const deduplicatedUsers = (() => {
    const nameCount = new Map<string, number>()
    users.forEach(u => {
      const name = u.full_name || u.email
      nameCount.set(name, (nameCount.get(name) || 0) + 1)
    })
    const seen = new Map<string, number>()
    return users
      .filter(u => {
        const name = u.full_name || u.email
        if (seen.has(name)) return false
        seen.set(name, u.id)
        return true
      })
      .map(u => ({
        ...u,
        showEmail: (nameCount.get(u.full_name || u.email) || 0) > 1
      }))
  })()

  const loadTaxReturn = async () => {
    if (!id) return
    setLoading(true)
    try {
      const result = await api.getTaxReturn(parseInt(id))
      if (result.data) {
        setTaxReturn(result.data.tax_return)
        setNotes(result.data.tax_return.notes || '')
        syncForms(result.data.tax_return)
      } else if (result.error) {
        setError(result.error)
      }
    } catch {
      setError('Failed to load tax return')
    } finally {
      setLoading(false)
    }
  }

  const refreshTaxReturn = async () => {
    if (!id) return
    try {
      const result = await api.getTaxReturn(parseInt(id))
      if (result.data) {
        setTaxReturn(result.data.tax_return)
        setNotes(result.data.tax_return.notes || '')
        syncForms(result.data.tax_return)
      }
    } catch (err) {
      console.error('Failed to refresh tax return:', err)
    }
  }

  const syncForms = (tr: TaxReturnDetailLocal) => {
    setPaymentForm({
      payment_status: tr.payment_status || 'unpaid',
      base_fee: dollarsFromCents(tr.base_fee_cents),
      fee_line_items: (tr.fee_line_items || []).map((item, index) => ({
        id: `${index}-${item.label}`,
        label: item.label || '',
        amount: dollarsFromCents(item.amount_cents),
        notes: item.notes || '',
      })),
      discount_amount: dollarsFromCents(tr.discount_amount_cents),
      discount_reason: tr.discount_reason || '',
      amount_paid: dollarsFromCents(tr.amount_paid_cents),
      payment_notes: tr.payment_notes || '',
      tax_outcome_status: tr.tax_outcome_status || 'unknown',
      tax_outcome_amount: dollarsFromCents(tr.tax_outcome_amount_cents),
      tax_outcome_notes: tr.tax_outcome_notes || '',
    })
    setFilingForm({
      filing_status: tr.filing_status || 'not_filed',
      filed_at: tr.filed_at ? tr.filed_at.slice(0, 10) : '',
      drt_confirmation: tr.drt_confirmation || '',
      irs_confirmation: tr.irs_confirmation || '',
    })
    setPortalForm({
      portal_visible: tr.portal_visible,
      documents_enabled: tr.documents_enabled,
      signature_status: tr.signature_status || 'not_needed',
    })
    setDetailsForm({
      return_type: tr.return_type || 'individual',
      form_type: tr.form_type || '',
      jurisdiction: tr.jurisdiction || 'both',
      priority: tr.priority || 'normal',
      due_on: tr.due_on || '',
    })
  }

  const loadDropdownData = async () => {
    try {
      const [stagesRes, usersRes] = await Promise.all([
        api.getWorkflowStages(),
        api.getUsers()
      ])
      if (stagesRes.data) setStages(stagesRes.data.workflow_stages)
      if (usersRes.data) setUsers(usersRes.data.users)
    } catch (err) {
      console.error('Failed to load dropdown data:', err)
    }
  }

  const loadTaxReturnForEffect = useEffectEvent(loadTaxReturn)
  const loadDropdownDataForEffect = useEffectEvent(loadDropdownData)

  useEffect(() => {
    loadTaxReturnForEffect()
    loadDropdownDataForEffect()
  }, [id])

  const handleStatusChange = async (stageId: number) => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = await api.updateTaxReturn(taxReturn.id, { workflow_stage_id: stageId })
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to update status'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to update status')
    } finally {
      setSaving(false)
    }
  }

  const handleAssign = async (userId: number | null) => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = userId
        ? await api.assignTaxReturn(taxReturn.id, userId)
        : await api.updateTaxReturn(taxReturn.id, { assigned_to_id: null })

      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to update assignment'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to update assignment')
    } finally {
      setSaving(false)
    }
  }

  const handleReviewerChange = async (userId: number | null) => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = await api.updateTaxReturn(taxReturn.id, { reviewed_by_id: userId })
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to update reviewer'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to update reviewer')
    } finally {
      setSaving(false)
    }
  }

  const handleSaveNotes = async () => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = await api.updateTaxReturn(taxReturn.id, { notes })
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to save notes'))
        return
      }
      await loadTaxReturn()
      setEditingNotes(false)
    } catch {
      alert('Failed to save notes')
    } finally {
      setSaving(false)
    }
  }

  const handleSaveDetails = async () => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = await api.updateTaxReturn(taxReturn.id, detailsForm)
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to save return details'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to save return details')
    } finally {
      setSaving(false)
    }
  }

  const handleSavePayment = async () => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = await api.updateTaxReturn(taxReturn.id, {
        payment_status: paymentForm.payment_status,
        base_fee_cents: centsFromDollars(paymentForm.base_fee),
        fee_line_items: paymentForm.fee_line_items.map(item => ({
          label: item.label,
          amount_cents: centsFromDollars(item.amount),
          notes: item.notes,
        })),
        discount_amount_cents: centsFromDollars(paymentForm.discount_amount),
        discount_reason: paymentForm.discount_reason,
        amount_paid_cents: centsFromDollars(paymentForm.amount_paid),
        payment_notes: paymentForm.payment_notes,
        tax_outcome_status: paymentForm.tax_outcome_status,
        tax_outcome_amount_cents: centsFromDollars(paymentForm.tax_outcome_amount),
        tax_outcome_notes: paymentForm.tax_outcome_notes,
      })
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to save payment details'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to save payment details')
    } finally {
      setSaving(false)
    }
  }

  const addPaymentFeeLine = () => {
    setPaymentForm(prev => ({
      ...prev,
      fee_line_items: [
        ...prev.fee_line_items,
        { id: crypto.randomUUID(), label: '', amount: '', notes: '' },
      ],
    }))
  }

  const updatePaymentFeeLine = (id: string, updates: Partial<{ label: string; amount: string; notes: string }>) => {
    setPaymentForm(prev => ({
      ...prev,
      fee_line_items: prev.fee_line_items.map(item => item.id === id ? { ...item, ...updates } : item),
    }))
  }

  const removePaymentFeeLine = (id: string) => {
    setPaymentForm(prev => ({
      ...prev,
      fee_line_items: prev.fee_line_items.filter(item => item.id !== id),
    }))
  }

  const handleSaveFiling = async () => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = await api.updateTaxReturn(taxReturn.id, {
        filing_status: filingForm.filing_status,
        filed_at: filingForm.filed_at || null,
        drt_confirmation: filingForm.drt_confirmation,
        irs_confirmation: filingForm.irs_confirmation,
      })
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to save filing details'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to save filing details')
    } finally {
      setSaving(false)
    }
  }

  const handleSavePortal = async () => {
    if (!taxReturn) return
    setSaving(true)
    try {
      const result = await api.updateTaxReturn(taxReturn.id, portalForm)
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to save portal settings'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to save portal settings')
    } finally {
      setSaving(false)
    }
  }

  const openAddIncomeModal = () => {
    setEditingIncomeSource(null)
    setIncomeForm({ source_type: 'w2', payer_name: '', notes: '' })
    setIncomeError(null)
    setShowIncomeModal(true)
  }

  const openEditIncomeModal = (src: IncomeSourceLocal) => {
    setEditingIncomeSource(src)
    setIncomeForm({
      source_type: src.source_type,
      payer_name: src.payer_name,
      notes: src.notes || ''
    })
    setIncomeError(null)
    setShowIncomeModal(true)
  }

  const handleSaveIncomeSource = async () => {
    if (!taxReturn || !incomeForm.payer_name.trim()) return
    setSaving(true)
    setIncomeError(null)
    try {
      const result = editingIncomeSource
        ? await api.updateIncomeSource(taxReturn.id, editingIncomeSource.id, incomeForm)
        : await api.createIncomeSource(taxReturn.id, incomeForm)

      if (result.error || result.errors?.length) {
        setIncomeError(apiErrorMessage(result, 'Failed to save income source'))
        return
      }

      setShowIncomeModal(false)
      if (editingIncomeSource) {
        setEditingIncomeSource(null)
      }
      await loadTaxReturn()
    } catch {
      setIncomeError('Failed to save income source')
    } finally {
      setSaving(false)
    }
  }

  const handleDeleteIncomeSource = async (srcId: number) => {
    if (!taxReturn) return
    if (!confirm('Are you sure you want to delete this income source?')) return
    setSaving(true)
    try {
      const result = await api.deleteIncomeSource(taxReturn.id, srcId)
      if (result.error || result.errors?.length) {
        alert(apiErrorMessage(result, 'Failed to delete income source'))
        return
      }
      await loadTaxReturn()
    } catch {
      alert('Failed to delete income source')
    } finally {
      setSaving(false)
    }
  }

  if (loading) {
    return (
      <div className="flex items-center justify-center h-64">
        <div className="animate-spin w-8 h-8 border-4 border-primary border-t-transparent rounded-full" />
      </div>
    )
  }

  if (error || !taxReturn) {
    return (
      <NotFound 
        title="Tax Return Not Found"
        message={error || 'This tax return does not exist or may have been removed.'}
        backTo="/admin/returns"
        backLabel="← Back to Tax Returns"
      />
    )
  }

  const signatureStageRequiresRequest = taxReturn.workflow_stage ? SIGNATURE_REQUEST_STAGE_SLUGS.includes(taxReturn.workflow_stage.slug) : false
  const signatureStageRequiresCompletion = taxReturn.workflow_stage ? SIGNATURE_COMPLETE_STAGE_SLUGS.includes(taxReturn.workflow_stage.slug) : false

  return (
    <div className="space-y-6">
      {/* Header */}
      <FadeUp>
        <div className="flex flex-col sm:flex-row sm:items-start sm:justify-between gap-4">
          <div>
            <Link to="/admin/returns" className="text-gray-500 hover:text-gray-700 text-sm mb-2 inline-block transition-colors">
              ← Back to Tax Returns
            </Link>
            <h1 className="text-2xl font-bold text-gray-900 tracking-tight">
              {taxReturn.tax_year} Tax Return
            </h1>
            <Link 
              to={`/admin/clients/${taxReturn.client.id}`}
              className="text-primary hover:text-primary-dark font-medium transition-colors"
            >
              {taxReturn.client.full_name}
            </Link>
            <p className="text-gray-500">{taxReturn.client.email}</p>
          </div>

          {taxReturn.workflow_stage && (
            <motion.span
              initial={{ opacity: 0, scale: 0.9 }}
              animate={{ opacity: 1, scale: 1 }}
              className="px-4 py-2 rounded-full text-sm font-medium text-white self-start shadow-sm"
              style={{ backgroundColor: taxReturn.workflow_stage.color || '#6B7280' }}
            >
              {taxReturn.workflow_stage.name}
            </motion.span>
          )}
        </div>
      </FadeUp>

      <div className="grid grid-cols-1 xl:grid-cols-3 gap-6">
        {/* Main Content */}
        <div className="xl:col-span-2 space-y-6 min-w-0">
          {/* Workflow Card */}
          <FadeUp delay={0.05}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <h2 className="text-lg font-semibold text-gray-900 tracking-tight mb-4">Workflow</h2>
              <div className="grid grid-cols-1 sm:grid-cols-3 gap-4">
                <div>
                  <label htmlFor="return-status" className="block text-sm font-medium text-gray-700 mb-2">Status</label>
                  <select
                    id="return-status"
                    value={taxReturn.workflow_stage?.id || ''}
                    onChange={(e) => handleStatusChange(parseInt(e.target.value))}
                    disabled={saving}
                    className="w-full px-3 py-2 border border-secondary-dark rounded-xl focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors"
                  >
                    {stages.map((stage) => (
                      <option key={stage.id} value={stage.id}>
                        {stage.name}
                      </option>
                    ))}
                  </select>
                </div>
                <div>
                  <label htmlFor="return-assignee" className="block text-sm font-medium text-gray-700 mb-2">Assigned To</label>
                  <select
                    id="return-assignee"
                    value={taxReturn.assigned_to?.id || ''}
                    onChange={(e) => handleAssign(e.target.value ? parseInt(e.target.value) : null)}
                    disabled={saving}
                    className="w-full px-3 py-2 border border-secondary-dark rounded-xl focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors"
                  >
                    <option value="">Unassigned</option>
                    {deduplicatedUsers.map((user) => (
                      <option key={user.id} value={user.id}>
                        {user.full_name}{user.showEmail ? ` (${user.email})` : ''}
                      </option>
                    ))}
                  </select>
                </div>
                <div>
                  <label htmlFor="return-reviewer" className="block text-sm font-medium text-gray-700 mb-2">Reviewed By</label>
                  <select
                    id="return-reviewer"
                    value={taxReturn.reviewed_by?.id || ''}
                    onChange={(e) => handleReviewerChange(e.target.value ? parseInt(e.target.value) : null)}
                    disabled={saving}
                    className="w-full px-3 py-2 border border-secondary-dark rounded-xl focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors"
                  >
                    <option value="">Not Reviewed</option>
                    {deduplicatedUsers.map((user) => (
                      <option key={user.id} value={user.id}>
                        {user.full_name}{user.showEmail ? ` (${user.email})` : ''}
                      </option>
                    ))}
                  </select>
                </div>
              </div>
            </div>
          </FadeUp>

          {/* Return Setup */}
          <FadeUp delay={0.08}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <div className="flex items-center justify-between mb-4">
                <h2 className="text-lg font-semibold text-gray-900 tracking-tight">Return Setup</h2>
                <button onClick={handleSaveDetails} disabled={saving} className="text-primary hover:text-primary-dark text-sm font-medium disabled:opacity-50">
                  Save
                </button>
              </div>
              <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-4 gap-4">
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Type</label>
                  <select value={detailsForm.return_type} onChange={e => setDetailsForm({ ...detailsForm, return_type: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl">
                    <option value="individual">Individual</option>
                    <option value="business">Business</option>
                    <option value="amended">Amended</option>
                    <option value="prior_year">Prior Year</option>
                    <option value="extension">Extension</option>
                    <option value="notice">Notice Response</option>
                    <option value="other">Other</option>
                  </select>
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Form</label>
                  <input value={detailsForm.form_type} onChange={e => setDetailsForm({ ...detailsForm, form_type: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" placeholder="1040" />
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Priority</label>
                  <select value={detailsForm.priority} onChange={e => setDetailsForm({ ...detailsForm, priority: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl">
                    <option value="normal">Normal</option>
                    <option value="high">High</option>
                    <option value="urgent">Urgent</option>
                  </select>
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Due Date</label>
                  <input type="date" value={detailsForm.due_on} onChange={e => setDetailsForm({ ...detailsForm, due_on: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" />
                </div>
              </div>
              {detailsForm.return_type === 'notice' && (
                <div className="mt-4">
                  <PayrollNoticeCue />
                </div>
              )}
            </div>
          </FadeUp>

          {/* Payment */}
          <FadeUp delay={0.1}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3 mb-4">
                <div>
                  <h2 className="text-lg font-semibold text-gray-900 tracking-tight">Payment & Discount</h2>
                  <p className="text-sm text-gray-500">
                    Final fee ${dollarsFromCents(taxReturn.final_fee_cents)} • Balance due ${dollarsFromCents(taxReturn.balance_due_cents)}
                  </p>
                </div>
                <button onClick={handleSavePayment} disabled={saving} className="px-4 py-2 bg-primary text-white rounded-xl hover:bg-primary-dark font-medium disabled:opacity-50">
                  Save Payment
                </button>
              </div>
              <div className="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-5 gap-4">
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Base Fee</label>
                  <input value={paymentForm.base_fee} onChange={e => setPaymentForm({ ...paymentForm, base_fee: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" inputMode="decimal" />
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Discount</label>
                  <input value={paymentForm.discount_amount} onChange={e => setPaymentForm({ ...paymentForm, discount_amount: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" inputMode="decimal" />
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Amount Paid</label>
                  <input value={paymentForm.amount_paid} onChange={e => setPaymentForm({ ...paymentForm, amount_paid: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" inputMode="decimal" />
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-2">Status</label>
                  <select value={paymentForm.payment_status} onChange={e => setPaymentForm({ ...paymentForm, payment_status: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl">
                    <option value="unpaid">Unpaid</option>
                    <option value="partially_paid">Partially Paid</option>
                    <option value="paid">Paid</option>
                    <option value="waived">Waived</option>
                  </select>
                </div>
                <div className="rounded-xl bg-secondary/50 p-3">
                  <p className="text-xs text-gray-500">Current Balance</p>
                  <p className="text-xl font-bold text-gray-900">${dollarsFromCents(taxReturn.balance_due_cents)}</p>
                </div>
                <div className="md:col-span-2 xl:col-span-5 space-y-3 rounded-xl border border-secondary-dark p-4">
                  <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
                    <div>
                      <h3 className="text-sm font-semibold text-gray-900">Fee Add-ons</h3>
                      <p className="text-xs text-gray-500">Schedules, rentals, business income, or other extra prep work.</p>
                    </div>
                    <button type="button" onClick={addPaymentFeeLine} className="self-start text-sm font-medium text-primary hover:text-primary-dark sm:self-auto">
                      Add fee line
                    </button>
                  </div>
                  {paymentForm.fee_line_items.length === 0 ? (
                    <p className="text-sm text-gray-400 italic">No add-ons added.</p>
                  ) : (
                    <div className="space-y-2">
                      {paymentForm.fee_line_items.map(item => (
                        <div key={item.id} className="grid grid-cols-1 gap-2 md:grid-cols-2 2xl:grid-cols-[minmax(0,1fr)_120px_minmax(0,1fr)_auto]">
                          <input value={item.label} onChange={e => updatePaymentFeeLine(item.id, { label: e.target.value })} className="min-w-0 px-3 py-2 border border-secondary-dark rounded-xl" placeholder="Schedule C, rental, dividends..." />
                          <input value={item.amount} onChange={e => updatePaymentFeeLine(item.id, { amount: e.target.value })} className="min-w-0 px-3 py-2 border border-secondary-dark rounded-xl" placeholder="Amount" inputMode="decimal" />
                          <input value={item.notes} onChange={e => updatePaymentFeeLine(item.id, { notes: e.target.value })} className="min-w-0 px-3 py-2 border border-secondary-dark rounded-xl md:col-span-2 2xl:col-span-1" placeholder="Optional note" />
                          <button type="button" onClick={() => removePaymentFeeLine(item.id)} className="justify-self-start px-3 py-2 text-sm font-medium text-red-600 hover:bg-red-50 rounded-xl 2xl:justify-self-auto">
                            Remove
                          </button>
                        </div>
                      ))}
                    </div>
                  )}
                </div>
                <div className="md:col-span-1 xl:col-span-3">
                  <label className="block text-sm font-medium text-gray-700 mb-2">Discount Reason</label>
                  <input value={paymentForm.discount_reason} onChange={e => setPaymentForm({ ...paymentForm, discount_reason: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" placeholder="CEO approved discount, courtesy adjustment..." />
                </div>
                <div className="md:col-span-1 xl:col-span-2">
                  <label className="block text-sm font-medium text-gray-700 mb-2">Payment Notes</label>
                  <input value={paymentForm.payment_notes} onChange={e => setPaymentForm({ ...paymentForm, payment_notes: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" placeholder="Cash, check #, partial payment..." />
                </div>
                <div className="md:col-span-2 xl:col-span-5 rounded-xl border border-secondary-dark p-4">
                  <h3 className="text-sm font-semibold text-gray-900">Tax Refund or Amount Owed</h3>
                  <p className="mb-3 text-xs text-gray-500">This is separate from Cornerstone's fee balance.</p>
                  <div className="grid grid-cols-1 gap-3 md:grid-cols-3">
                    <select value={paymentForm.tax_outcome_status} onChange={e => setPaymentForm({ ...paymentForm, tax_outcome_status: e.target.value })} className="px-3 py-2 border border-secondary-dark rounded-xl">
                      <option value="unknown">Unknown</option>
                      <option value="refund">Refund</option>
                      <option value="tax_due">Tax Due</option>
                      <option value="no_balance">No Refund / No Balance</option>
                    </select>
                    <input value={paymentForm.tax_outcome_amount} onChange={e => setPaymentForm({ ...paymentForm, tax_outcome_amount: e.target.value })} className="px-3 py-2 border border-secondary-dark rounded-xl" placeholder="Refund/owed amount" inputMode="decimal" />
                    <input value={paymentForm.tax_outcome_notes} onChange={e => setPaymentForm({ ...paymentForm, tax_outcome_notes: e.target.value })} className="px-3 py-2 border border-secondary-dark rounded-xl" placeholder="Cash/check or filing note" />
                  </div>
                </div>
              </div>
            </div>
          </FadeUp>

          {/* Filing and Portal */}
          <FadeUp delay={0.12}>
            <div className="grid grid-cols-1 xl:grid-cols-2 gap-6">
              <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
                <div className="flex items-center justify-between mb-4">
                  <h2 className="text-lg font-semibold text-gray-900 tracking-tight">Filing</h2>
                  <button onClick={handleSaveFiling} disabled={saving} className="text-primary hover:text-primary-dark text-sm font-medium disabled:opacity-50">Save</button>
                </div>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-2">Filing Status</label>
                    <select value={filingForm.filing_status} onChange={e => setFilingForm({ ...filingForm, filing_status: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl">
                      <option value="not_filed">Not Filed</option>
                      <option value="ready_to_file">Ready to File</option>
                      <option value="filed_drt">Filed with DRT</option>
                      <option value="filed_irs">Filed with IRS</option>
                      <option value="accepted">Accepted</option>
                      <option value="rejected">Rejected</option>
                      <option value="paper_filed">Paper Filed</option>
                    </select>
                  </div>
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-2">Filed Date</label>
                    <input type="date" value={filingForm.filed_at} onChange={e => setFilingForm({ ...filingForm, filed_at: e.target.value })} className="w-full px-3 py-2 border border-secondary-dark rounded-xl" />
                  </div>
                  <input value={filingForm.drt_confirmation} onChange={e => setFilingForm({ ...filingForm, drt_confirmation: e.target.value })} className="px-3 py-2 border border-secondary-dark rounded-xl" placeholder="DRT confirmation" />
                  <input value={filingForm.irs_confirmation} onChange={e => setFilingForm({ ...filingForm, irs_confirmation: e.target.value })} className="px-3 py-2 border border-secondary-dark rounded-xl" placeholder="IRS confirmation" />
                </div>
              </div>

              <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
                <div className="flex items-center justify-between mb-4">
                  <div>
                    <h2 className="text-lg font-semibold text-gray-900 tracking-tight">Client Portal</h2>
                    <p className="text-sm text-gray-500">
                      {taxReturn.client.has_portal_access ? 'Portal account active' : taxReturn.client.portal_invite_pending ? 'Invite pending' : 'Client not invited yet'}
                    </p>
                  </div>
                  <button onClick={handleSavePortal} disabled={saving} className="text-primary hover:text-primary-dark text-sm font-medium disabled:opacity-50">Save</button>
                </div>
                <div className="space-y-3">
                  <label className="flex items-start gap-3 rounded-xl border border-secondary-dark p-3">
                    <input type="checkbox" checked={portalForm.portal_visible} onChange={e => setPortalForm({ ...portalForm, portal_visible: e.target.checked })} className="mt-1" />
                    <span><span className="block font-medium text-gray-900">Visible to client</span><span className="text-sm text-gray-500">Shows this return in the client portal.</span></span>
                  </label>
                  <label className="flex items-start gap-3 rounded-xl border border-secondary-dark p-3">
                    <input type="checkbox" checked={portalForm.documents_enabled} onChange={e => setPortalForm({ ...portalForm, documents_enabled: e.target.checked })} className="mt-1" />
                    <span><span className="block font-medium text-gray-900">Allow document uploads</span><span className="text-sm text-gray-500">Client can upload missing or signed documents.</span></span>
                  </label>
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-2">Signature Status</label>
                    <select
                      value={portalForm.signature_status === 'requested' && !signatureStageRequiresRequest ? 'not_needed' : portalForm.signature_status}
                      onChange={e => setPortalForm({ ...portalForm, signature_status: e.target.value })}
                      className="w-full px-3 py-2 border border-secondary-dark rounded-xl"
                    >
                      {signatureStatusOptionsForStage(signatureStageRequiresRequest).map(option => (
                        <option key={option.value} value={option.value}>{option.label}</option>
                      ))}
                    </select>
                    <div className={`mt-2 rounded-xl border px-3 py-2 text-xs ${
                      signatureStageRequiresCompletion
                        ? 'border-amber-200 bg-amber-50 text-amber-800'
                        : signatureStageRequiresRequest
                          ? 'border-green-200 bg-green-50 text-green-800'
                          : 'border-gray-200 bg-gray-50 text-gray-600'
                    }`}>
                      {signatureStageRequiresCompletion
                        ? 'Signature must be signed or waived before filing continues.'
                        : signatureStageRequiresRequest
                          ? 'This workflow stage requests the client signature automatically.'
                          : `Current status: ${getSignatureStatusLabel(portalForm.signature_status)}.`}
                    </div>
                  </div>
                </div>
              </div>
            </div>
          </FadeUp>

          {/* Client Info Card */}
          <FadeUp delay={0.14}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <div className="flex items-center justify-between mb-4">
                <h2 className="text-lg font-semibold text-gray-900 tracking-tight">Client Information</h2>
                <Link 
                  to={`/admin/clients/${taxReturn.client.id}`}
                  className="text-primary hover:text-primary-dark text-sm font-medium transition-colors"
                >
                  View Full Profile →
                </Link>
              </div>
              <dl className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div>
                  <dt className="text-sm text-gray-500">Name</dt>
                  <dd className="font-medium">{taxReturn.client.full_name}</dd>
                </div>
                <div>
                  <dt className="text-sm text-gray-500">Email</dt>
                  <dd className="font-medium">{taxReturn.client.email}</dd>
                </div>
                <div>
                  <dt className="text-sm text-gray-500">Phone</dt>
                  <dd className="font-medium">{taxReturn.client.phone || '—'}</dd>
                </div>
                <div>
                  <dt className="text-sm text-gray-500">Filing Status</dt>
                  <dd className="font-medium">{getFilingStatusLabel(taxReturn.client.filing_status)}</dd>
                </div>
              </dl>
            </div>
          </FadeUp>

          {/* Income Sources */}
          <FadeUp delay={0.15}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <div className="flex items-center justify-between mb-4">
                <h2 className="text-lg font-semibold text-gray-900 tracking-tight">
                  Income Sources ({taxReturn.income_sources.length})
                </h2>
                <button
                  onClick={openAddIncomeModal}
                  className="inline-flex items-center gap-1 text-primary hover:text-primary-dark text-sm font-medium transition-colors"
                >
                  <PlusIcon />
                  Add Source
                </button>
              </div>
              {taxReturn.income_sources.length === 0 ? (
                <p className="text-gray-400 italic">No income sources added yet</p>
              ) : (
                <StaggerContainer className="space-y-3">
                  {taxReturn.income_sources.map((src) => (
                    <StaggerItem key={src.id}><div className="flex items-center justify-between p-3 bg-gray-50 rounded-xl hover:bg-gray-100 transition-colors">
                      <div>
                        <p className="font-medium">{src.payer_name}</p>
                        <p className="text-sm text-gray-500">
                          {INCOME_SOURCE_TYPES.find(t => t.value === src.source_type)?.label || src.source_type.toUpperCase()}
                        </p>
                      </div>
                      <div className="flex items-center gap-2">
                        <button
                          onClick={() => openEditIncomeModal(src)}
                          className="p-2 text-gray-500 hover:text-primary hover:bg-white rounded-lg transition-colors"
                          title="Edit"
                        >
                          <EditIcon />
                        </button>
                        <button
                          onClick={() => handleDeleteIncomeSource(src.id)}
                          className="p-2 text-gray-500 hover:text-red-600 hover:bg-white rounded-lg transition-colors"
                          title="Delete"
                        >
                          <TrashIcon />
                        </button>
                      </div>
                    </div></StaggerItem>
                  ))}
                </StaggerContainer>
              )}
            </div>
          </FadeUp>

          {/* Documents */}
          <FadeUp delay={0.2}>
            <DocumentUpload
              taxReturnId={taxReturn.id}
              documents={taxReturn.documents}
              onDocumentsChange={refreshTaxReturn}
            />
          </FadeUp>

          {/* Notes */}
          <FadeUp delay={0.25}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <div className="flex items-center justify-between mb-4">
                <h2 className="text-lg font-semibold text-gray-900 tracking-tight">Internal Notes</h2>
                {!editingNotes && (
                  <button
                    onClick={() => setEditingNotes(true)}
                    className="inline-flex items-center gap-1 text-primary hover:text-primary-dark text-sm font-medium transition-colors"
                  >
                    <EditIcon />
                    {taxReturn.notes ? 'Edit' : 'Add Note'}
                  </button>
                )}
              </div>
              
              {editingNotes ? (
                <div className="space-y-3">
                  <textarea
                    value={notes}
                    onChange={(e) => setNotes(e.target.value)}
                    rows={5}
                    className="w-full px-3 py-2 border border-secondary-dark rounded-xl focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors"
                    placeholder="Add internal notes about this tax return..."
                    autoFocus
                  />
                  <div className="flex justify-end gap-2">
                    <button
                      onClick={() => {
                        setEditingNotes(false)
                        setNotes(taxReturn.notes || '')
                      }}
                      className="px-4 py-2 text-gray-600 hover:bg-gray-100 rounded-xl font-medium transition-colors"
                      disabled={saving}
                    >
                      Cancel
                    </button>
                    <button
                      onClick={handleSaveNotes}
                      disabled={saving}
                      className="px-4 py-2 bg-primary text-white rounded-xl hover:bg-primary-dark font-medium disabled:opacity-50 transition-colors"
                    >
                      {saving ? 'Saving...' : 'Save Notes'}
                    </button>
                  </div>
                </div>
              ) : (
                <p className="text-gray-700 whitespace-pre-wrap">
                  {taxReturn.notes || <span className="text-gray-400 italic">No notes yet</span>}
                </p>
              )}
            </div>
          </FadeUp>
        </div>

        {/* Sidebar */}
        <div className="space-y-6">
          <FadeUp delay={0.1}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <h2 className="text-lg font-semibold text-gray-900 tracking-tight mb-4">Details</h2>
              <dl className="space-y-3">
                <div className="flex justify-between">
                  <dt className="text-gray-500">Tax Year</dt>
                  <dd className="font-bold text-lg">{taxReturn.tax_year}</dd>
                </div>
                <div className="flex justify-between">
                  <dt className="text-gray-500">Return</dt>
                  <dd className="font-medium text-right">{taxReturn.form_type || 'General'} • {labelize(taxReturn.return_type)}</dd>
                </div>
                <div className="flex justify-between">
                  <dt className="text-gray-500">Payment</dt>
                  <dd className="font-medium capitalize">{labelize(taxReturn.payment_status)}</dd>
                </div>
                <div className="flex justify-between">
                  <dt className="text-gray-500">Filing</dt>
                  <dd className="font-medium capitalize">{labelize(taxReturn.filing_status)}</dd>
                </div>
                <div className="flex justify-between">
                  <dt className="text-gray-500">Portal</dt>
                  <dd className="font-medium">{taxReturn.portal_visible ? 'Visible' : 'Hidden'}</dd>
                </div>
                <div className="flex justify-between">
                  <dt className="text-gray-500">Assigned To</dt>
                  <dd className="font-medium">
                    {taxReturn.assigned_to ? (
                      <span className="inline-flex items-center gap-1">
                        <UserIcon />
                        {taxReturn.assigned_to.name}
                      </span>
                    ) : (
                      <span className="text-gray-400">Unassigned</span>
                    )}
                  </dd>
                </div>
                <div className="flex justify-between">
                  <dt className="text-gray-500">Reviewed By</dt>
                  <dd className="font-medium">
                    {taxReturn.reviewed_by ? (
                      <span className="inline-flex items-center gap-1">
                        <UserIcon />
                        {taxReturn.reviewed_by.name}
                      </span>
                    ) : (
                      <span className="text-gray-400">Not Reviewed</span>
                    )}
                  </dd>
                </div>
                {taxReturn.completed_at && (
                  <div className="flex justify-between">
                    <dt className="text-gray-500">Completed</dt>
                    <dd className="font-medium">{formatDate(taxReturn.completed_at)}</dd>
                  </div>
                )}
              </dl>
            </div>
          </FadeUp>

          <FadeUp delay={0.15}>
            <div className="bg-white rounded-2xl shadow-sm p-6 hover:shadow-md transition-shadow duration-300">
              <h2 className="text-lg font-semibold text-gray-900 tracking-tight mb-4">Activity</h2>
              {taxReturn.workflow_events.length === 0 ? (
                <p className="text-gray-500 text-sm">No activity yet</p>
              ) : (
                <StaggerContainer className="space-y-4 max-h-96 overflow-y-auto">
                  {taxReturn.workflow_events.map((event) => (
                    <StaggerItem key={event.id}><div className="border-l-2 border-gray-200 pl-4">
                      <p className="text-sm font-medium text-gray-900">
                        {event.description || event.event_type}
                      </p>
                      <p className="text-xs text-gray-500">
                        {event.actor} · {formatDateTime(event.created_at)}
                      </p>
                    </div></StaggerItem>
                  ))}
                </StaggerContainer>
              )}
            </div>
          </FadeUp>

          <FadeUp delay={0.2}>
            <div className="bg-secondary/50 rounded-2xl p-4 text-sm text-gray-500">
              <p>Created: {formatDateTime(taxReturn.created_at)}</p>
              <p>Updated: {formatDateTime(taxReturn.updated_at)}</p>
            </div>
          </FadeUp>
        </div>
      </div>

      {/* Income Source Modal */}
      <AnimatePresence>
        {showIncomeModal && (
          <motion.div
            initial={{ opacity: 0 }}
            animate={{ opacity: 1 }}
            exit={{ opacity: 0 }}
            transition={{ duration: 0.2 }}
            className="fixed inset-0 bg-black/50 flex items-center justify-center z-50 p-4"
            onClick={() => setShowIncomeModal(false)}
          >
            <motion.div
              initial={{ opacity: 0, scale: 0.95, y: 10 }}
              animate={{ opacity: 1, scale: 1, y: 0 }}
              exit={{ opacity: 0, scale: 0.95, y: 10 }}
              transition={{ duration: 0.25, ease: [0.22, 1, 0.36, 1] }}
              className="bg-white rounded-2xl shadow-xl max-w-md w-full"
              onClick={e => e.stopPropagation()}
            >
              <div className="p-6 border-b border-secondary-dark">
                <h2 className="text-xl font-bold text-primary-dark tracking-tight">
                  {editingIncomeSource ? 'Edit Income Source' : 'Add Income Source'}
                </h2>
              </div>

              <div className="p-6 space-y-4">
                {incomeError && (
                  <div className="rounded-xl border border-red-200 bg-red-50 px-4 py-3 text-sm text-red-700">
                    {incomeError}
                  </div>
                )}

                <div>
                  <label htmlFor="income-doc-type" className="block text-sm font-medium text-gray-700 mb-2">Type *</label>
                  <select
                    id="income-doc-type"
                    value={incomeForm.source_type}
                    onChange={e => setIncomeForm({ ...incomeForm, source_type: e.target.value })}
                    className="w-full px-3 py-2 border border-secondary-dark rounded-xl focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors"
                  >
                    {INCOME_SOURCE_TYPES.map(type => (
                      <option key={type.value} value={type.value}>{type.label}</option>
                    ))}
                  </select>
                </div>

                <div>
                  <label htmlFor="payer-name" className="block text-sm font-medium text-gray-700 mb-2">Payer Name *</label>
                  <input
                    id="payer-name"
                    type="text"
                    value={incomeForm.payer_name}
                    onChange={e => setIncomeForm({ ...incomeForm, payer_name: e.target.value })}
                    className="w-full px-3 py-2 border border-secondary-dark rounded-xl focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors"
                    placeholder="e.g., Shimizu Technology"
                  />
                </div>

                <div>
                  <label htmlFor="income-notes" className="block text-sm font-medium text-gray-700 mb-2">Notes (optional)</label>
                  <textarea
                    id="income-notes"
                    value={incomeForm.notes}
                    onChange={e => setIncomeForm({ ...incomeForm, notes: e.target.value })}
                    rows={3}
                    className="w-full px-3 py-2 border border-secondary-dark rounded-xl focus:ring-2 focus:ring-primary/20 focus:border-primary transition-colors"
                    placeholder="Any additional notes..."
                  />
                </div>
              </div>

              <div className="p-6 border-t border-secondary-dark flex justify-end gap-3">
                <button
                  onClick={() => setShowIncomeModal(false)}
                  className="px-4 py-2 text-gray-700 font-medium hover:bg-gray-100 rounded-xl transition-colors"
                  disabled={saving}
                >
                  Cancel
                </button>
                <button
                  onClick={handleSaveIncomeSource}
                  disabled={saving || !incomeForm.payer_name.trim()}
                  className="px-6 py-2 bg-primary text-white font-medium rounded-xl hover:bg-primary-dark transition-colors disabled:opacity-50"
                >
                  {saving ? 'Saving...' : editingIncomeSource ? 'Save Changes' : 'Add Source'}
                </button>
              </div>
            </motion.div>
          </motion.div>
        )}
      </AnimatePresence>
    </div>
  )
}
