Rails.application.routes.draw do
  resource :session
  # The second step of signing in, for accounts with two-step verification on: the password was
  # right, the code from the app (or a recovery code) is still owed.
  resource :two_factor_login, only: [ :new, :create ], path: "session/two_factor"
  # First-run setup: create the first admin, with the one-time token from the panel's logs. Only
  # while there are no users (FirstRunSetup).
  resource :setup, only: [ :show, :create ]
  # Change your own UI language. Deliberately [not] under resources :users: that group is
  # admin-only, while changing language must be available to everyone (see the comment at the top of
  # LocalesControllerTest).
  resource :locale, only: [ :update ]
  # Change your own password while signed in. Same reasoning as :locale: no user id, only one's own.
  resource :account_password, only: [ :edit, :update ], path: "account/password"
  # Turning two-step verification on and off for your own account. Same reasoning: no user id.
  resource :account_two_factor, only: [ :show, :new, :create, :destroy ], path: "account/two_factor" do
    post :recovery_codes
  end
  resources :passwords, param: :token
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check
  # Whether the background work (collection, alerting) is still running; 503 when it stalled.
  get "health" => "health#show", as: :panel_health
  # The public status page: no sign-in, only the apps listed on it (StatusPagesController).
  get "status" => "status_pages#show", as: :status_page

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in
  # application.html.erb) get "manifest" => "rails/pwa#manifest", as: :pwa_manifest get
  # "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  resources :managed_apps, path: "apps", only: [ :index, :new, :create, :show, :edit, :update ] do
    resources :actions, only: [ :create, :show ]
    resource :hook_token, only: [ :create ]
    # Deploying a version CI already built: the version list (a frame on the app's deploy tab,
    # since it calls the Git platform and the registry), the confirm page, and the POST that runs
    # it through the closed action set.
    resource :deploy, only: [ :new, :create ], controller: "app_deploys" do
      get :versions
    end
    # Lock status and the action area attached to it. A separate route because reading the lock
    # means a real SSH, and running that synchronously in the detail page would drag the whole page
    # past 3 seconds (see the comment on that frame in show).
    resource :lock, only: [ :show ]
    # Release guardrails: resuming deploys paused by a rollback, and deciding a protected app's
    # pending deploy.
    resource :deploy_pause, only: [ :destroy ]
    # Forget a recorded SSH host key (trust on first use) after a host was reinstalled.
    resource :host_key, only: [ :destroy ]
    resources :deploy_approvals, only: [] do
      post :approve, on: :member
      post :reject, on: :member
    end
    # Manually trigger one collection. A [read] action: takes no deploy lock, writes no audit,
    # usable by all three roles (it only brings forward a collection that would happen automatically
    # anyway).
    resources :refreshes, only: [ :create ]
    # Deactivate rather than delete: audit_logs has a foreign key to managed_apps, and audit rows
    # are undeletable by design. Same shape as "users are only deactivated, never deleted".
    post :deactivate, on: :member
    post :reactivate, on: :member
    # Accessory database backups: a plan per accessory (the app's backups tab is the list), "back up
    # now", and a short-lived download link for one dump.
    resources :backup_plans, only: [ :new, :create, :edit, :update, :destroy ] do
      post :run, on: :member
    end
    resources :backup_runs, only: [] do
      get :download, on: :member
    end
    resources :config_versions, only: [ :show ], path: "config-history" do
      post :restore, on: :member
    end
  end
  # Entry point for hook reports. The client is curl, not a browser, so the controller inherits
  # ActionController::API (no CSRF, no cookies, no allow_browser).
  namespace :api do
    resources :deploys, only: [ :create ]
    # The pre-deploy hook asks here whether deploys are allowed (freeze / paused after rollback).
    get "deploy_gate" => "deploy_gates#show", as: :deploy_gate
  end
  # MCP (Streamable HTTP, stateless subset): POST only. Off unless an admin enables it.
  post "mcp" => "api/mcp#handle", as: :mcp
  get "mcp" => "api/mcp#stream"
  # Personal API tokens for MCP (one's own; admins see and revoke everyone's) and the MCP switch.
  resources :api_tokens, only: [ :index, :create, :destroy ], path: "account/tokens"
  resource :mcp_setting, only: [ :update ], path: "settings/mcp"
  resources :audit_logs, only: [ :index ]
  # Recent deploys across apps; new picks the app to deploy.
  # Deploy freezes: admin-only windows when deploys are refused; destroy ends one early.
  resources :deploy_freezes, only: [ :index, :new, :create, :destroy ], path: "deploys/freezes"
  resources :deploys, only: [ :index, :new ]
  # Centralized logs: the page (form + empty frame) and the frame body, which does the SSH work and
  # also serves follow mode's increments. Conditions are query parameters so a URL can be shared.
  get "logs" => "logs#index", as: :logs
  get "logs/results" => "logs#results", as: :logs_results

  # Alerts (spec 8): the events page and the channels tab are readable by everyone signed in; rules
  # are readable by everyone and edited by admin. No show pages: a rule is its form, an event is
  # its row.
  resources :alerts, only: [ :index ]
  get "alerts/channels" => "alerts#channels", as: :alert_channels
  # Silences hold notifications for an app or every app; destroy ends one early (the row stays).
  resources :alert_silences, only: [ :index, :new, :create, :destroy ], path: "alerts/silences"
  resources :alert_rules, only: [ :index, :new, :create, :edit, :update, :destroy ], path: "alerts/rules"
  # Settings → notifications: admin only, the target and secret are write-only like a Git token.
  # test_delivery sends a test message right away and reports the outcome.
  resources :notification_channels, only: [ :index, :new, :create, :edit, :update, :destroy ],
            path: "settings/notifications" do
    post :test_delivery, on: :member, path: "test"
  end

  # User management. No destroy: users can only be deactivated, not deleted (audit_logs.user_id has
  # a foreign key, and audits are undeletable).
  # Settings → backup storage: admin only, the secret key is write-only. check writes and removes a
  # marker object to prove the bucket and keys work.
  resources :backup_destinations, only: [ :index, :new, :create, :edit, :update, :destroy ],
            path: "settings/backups" do
    post :check, on: :member
  end
  # The panel's own database: settings (destination, keep), "back up now", and downloading a copy.
  resource :panel_backup_settings, only: :update, path: "settings/panel-backup"
  resources :panel_backups, only: :create, path: "settings/panel-backup/runs" do
    get :download, on: :member
  end

  resources :users, only: [ :index, :new, :create, :edit, :update ] do
    post :deactivate, on: :member
    post :reactivate, on: :member
    # For someone who lost their phone and their recovery codes: an admin turns it off (never on).
    post :reset_two_factor, on: :member
  end
  # Credentials are admin-only (design 12). No show: credentials are write-only, there is no such
  # thing as "taking a look at the contents".
  resources :credentials, only: [ :index, :new, :create, :edit, :update, :destroy ]
  resources :registry_credentials, only: [ :new, :create, :edit, :update, :destroy ],
            path: "credentials/registry"
  # No show for the same reason as credentials: the token is write-only. check calls the
  # provider with it and reports whether it works.
  resources :git_connections, only: [ :index, :new, :create, :edit, :update, :destroy ],
            path: "settings/git" do
    post :check, on: :member
  end

  resource :overview, only: [ :show ]
  # "Seen" on an overview needs-attention item (AttentionItems); it returns if the problem restarts.
  resources :dismissed_issues, only: [ :create ], path: "attention/dismissed"

  # Defines the root path route ("/")
  root "overviews#show"
end
