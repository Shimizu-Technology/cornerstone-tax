Rails.application.routes.draw do
  # Health check for load balancers
  get "up" => "rails/health#show", as: :rails_health_check

  # API v1
  namespace :api do
    namespace :v1 do
      # Authentication
      get "auth/me", to: "auth#me"
      post "auth/me", to: "auth#me"

      # Intake form submission (public, no auth required)
      post "intake", to: "intake#create"
      post "intake_documents/presign", to: "intake_documents#presign"
      post "intake_documents", to: "intake_documents#create"

      # Staff review of public intakes that matched an existing client
      resources :intake_submissions, only: [:index, :show] do
        member do
          post :merge
          post :keep_separate
        end
      end

      # Contact form submission (public, no auth required)
      post "contact", to: "contact#create"

      # Workflow stages (public, for form dropdowns)
      resources :workflow_stages, only: [:index]

      # Admin/Employee routes (requires authentication)
      resources :clients, only: [:index, :show, :create, :update] do
        collection do
          get :options
        end
        member do
          post :archive
          post :unarchive
        end
        resources :contacts, controller: "client_contacts", only: [:index, :create, :update, :destroy]
        resources :operation_assignments, controller: "client_operation_assignments", only: [:index, :create]
        resource :payroll_checklist_retirement, controller: "payroll_checklist_retirements", only: [:show, :create]
        resources :operation_cycles, controller: "operation_cycles", only: [:index] do
          collection do
            post :generate
          end
        end
      end
      resources :client_operation_assignments, only: [:update]
      resources :operation_templates, only: [:index, :create, :update, :destroy] do
        resources :tasks, controller: "operation_template_tasks", only: [:index, :create] do
          collection do
            post :reorder
          end
        end
      end
      resources :operation_template_tasks, only: [:update, :destroy]
      resources :operation_cycles, only: [:show]
      resources :operation_tasks, only: [:index, :update] do
        collection do
          get :my_tasks
        end
        member do
          post :complete
          post :reopen
        end
      end

      resources :daily_tasks, only: [:index, :show, :create, :update, :destroy] do
        collection do
          get :my_tasks
          post :reorder
          post :bulk_create
          post :copy_to_date
          post :preview_import
          post :import_spreadsheet
        end
        member do
          post :complete
          post :reopen
        end
      end
      resources :tax_returns, only: [:index, :show, :create, :update] do
        member do
          post :assign
        end
        resources :income_sources, only: [:index, :show, :create, :update, :destroy]
        
        # Documents nested under tax_returns (CST-14: all access scoped through tax_return)
        resources :documents, only: [:index, :show, :create, :destroy] do
          collection do
            post :presign
          end
          member do
            get :download
          end
        end
      end

      # Users list (for assignment dropdowns)
      resources :users, only: [:index]

      # Workflow events / Activity feed
      resources :workflow_events, only: [:index]

      # Audit logs (for general activity tracking)
      resources :audit_logs, only: [:index]

      # Time tracking
      resources :time_entries, only: [:index, :show, :create, :update, :destroy] do
        collection do
          post :clock_in
          post :clock_out
          post :start_break
          post :end_break
          post :bulk_approve
          get :stuck_clock_entries
          get :unscheduled_only_approvals
          post :approve_unscheduled_only
          get :current_status
          get :pending_approvals
          get :whos_working
          get :unassigned
          get :work_line_suggestions
        end
        member do
          post :approve
          post :deny
          post :approve_overtime
          post :mark_completed
          post :deny_overtime
        end
      end
      # Pay-period work summary (own, or anyone's for admins)
      get "work_summary", to: "work_summaries#show"
      get "work_summary/csv", to: "work_summaries#csv"
      get "work_summary/pdf", to: "work_summaries#pdf"
      get "work_summary/pay_periods", to: "work_summaries#pay_periods"
      resources :time_categories, only: [:index]
      resources :time_period_locks, only: [:index]

      # Employee scheduling
      resources :schedules, only: [:index, :show, :create, :update, :destroy] do
        collection do
          get :my_schedule
          post :bulk_create
          delete :clear_week
        end
      end

      # Schedule time presets (active only, for schedule form)
      resources :schedule_time_presets, only: [:index]

      # Service types (active only, for dropdowns)
      resources :service_types, only: [:index]

      # Client Portal (requires client role)
      namespace :portal do
        get :dashboard, to: "dashboard#show"
        resource :settings, only: [:show, :update]
        resources :tax_returns, only: [:index, :show] do
          resources :documents, only: [:index, :create] do
            collection do
              post :presign
            end
            member do
              get :download
            end
          end
        end
      end

      # Where Notice Response routes employer payroll notices (staff only)
      get "payroll_notice_destination", to: "payroll_notice_destinations#show"

      # Moved-to-Payroll time status for the practice time screens (staff only,
      # default-off behind PAYROLL_TIME_HANDOFF_ENABLED)
      get "timekeeping_handoff_status", to: "timekeeping_handoff_statuses#show"

      # Payroll checklist facade endpoints
      get "payroll_checklists/board", to: "payroll_checklists#board"
      resources :payroll_checklists, only: [] do
        collection do
          post "periods", to: "payroll_checklist_periods#create"
        end
      end
      resources :payroll_checklist_periods, path: "payroll_checklists/periods", only: [:show] do
        member do
          post :complete
          post :reopen
        end
      end
      resources :payroll_checklist_items, path: "payroll_checklists/items", only: [:update] do
        member do
          patch :toggle
        end
      end

      # Payroll reads staff hours from here (shared-secret auth, service-to-service)
      namespace :payroll do
        resource :time_summary, only: [ :show ], controller: :time_summaries
        resource :work_hours, only: [ :show ], controller: :work_hours
        resource :work_choices, only: [ :show ], controller: :work_choices
        resource :staff_time_history, only: [ :show ], controller: :staff_time_histories
      end

      # Admin-only routes
      namespace :admin do
        resources :workflow_stages do
          member do
            post :move
          end
          collection do
            post :reorder
          end
        end

        # User management (invite, list, update role, delete)
        resources :users, only: [:index, :show, :create, :update, :destroy] do
          member do
            post :resend_invite
            post :terminate
            post :reactivate
          end
        end

        # Time category management
        resources :time_categories, only: [:index, :show, :create, :update, :destroy]
        resources :time_period_locks, only: [:create, :destroy]

        # Which staff moved live time to Payroll, and from when (default-off)
        resources :timekeeping_handoffs, only: [:index, :create, :update, :destroy], param: :user_id

        # Schedule time presets management
        resources :schedule_time_presets, only: [:index, :show, :create, :update, :destroy] do
          collection do
            post :reorder
          end
        end

        # Service types and tasks management
        resources :service_types, only: [:index, :show, :create, :update, :destroy] do
          collection do
            post :reorder
          end
          resources :tasks, controller: 'service_tasks', only: [:index, :show, :create, :update, :destroy] do
            collection do
              post :reorder
            end
          end
        end

        # Payroll-style hours reporting
        resource :hours_report, only: [ :show ], controller: "hours_reports" do
          get :pdf
          get :timesheet_pdf
          get :detailed_csv
          get :summary_csv
        end

        # System settings
        resource :settings, only: [:show, :update]
      end
    end
  end
end
