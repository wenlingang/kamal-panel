# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2027_01_01_040000) do
  create_table "alert_events", force: :cascade do |t|
    t.integer "alert_rule_id", null: false
    t.datetime "created_at", null: false
    t.string "dedupe_key"
    t.datetime "fired_at"
    t.datetime "last_notified_at"
    t.integer "managed_app_id", null: false
    t.json "message_args", default: {}, null: false
    t.string "message_key", null: false
    t.datetime "resolved_at"
    t.datetime "started_at", null: false
    t.string "state", null: false
    t.datetime "updated_at", null: false
    t.index ["alert_rule_id", "dedupe_key"], name: "index_alert_events_one_per_source_record", unique: true, where: "dedupe_key IS NOT NULL"
    t.index ["alert_rule_id", "managed_app_id"], name: "index_alert_events_one_open_per_rule_and_app", unique: true, where: "state IN ('pending', 'firing') AND dedupe_key IS NULL"
    t.index ["alert_rule_id"], name: "index_alert_events_on_alert_rule_id"
    t.index ["managed_app_id", "state"], name: "index_alert_events_on_managed_app_id_and_state"
    t.index ["managed_app_id"], name: "index_alert_events_on_managed_app_id"
    t.index ["state", "started_at"], name: "index_alert_events_on_state_and_started_at"
  end

  create_table "alert_rule_channels", force: :cascade do |t|
    t.integer "alert_rule_id", null: false
    t.integer "notification_channel_id", null: false
    t.index ["alert_rule_id", "notification_channel_id"], name: "idx_on_alert_rule_id_notification_channel_id_0165204d3c", unique: true
    t.index ["alert_rule_id"], name: "index_alert_rule_channels_on_alert_rule_id"
    t.index ["notification_channel_id"], name: "index_alert_rule_channels_on_notification_channel_id"
  end

  create_table "alert_rules", force: :cascade do |t|
    t.string "condition", null: false
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.integer "for_minutes", default: 2, null: false
    t.text "last_error"
    t.datetime "last_error_at"
    t.datetime "last_evaluated_at"
    t.integer "managed_app_id"
    t.string "name", null: false
    t.json "params", default: {}, null: false
    t.datetime "updated_at", null: false
    t.index ["managed_app_id"], name: "index_alert_rules_on_managed_app_id"
  end

  create_table "alert_silences", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "ends_at"
    t.integer "managed_app_id"
    t.string "reason"
    t.string "source", default: "manual", null: false
    t.datetime "starts_at", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["managed_app_id"], name: "index_alert_silences_on_managed_app_id"
    t.index ["starts_at", "ends_at"], name: "index_alert_silences_on_starts_at_and_ends_at"
    t.index ["user_id"], name: "index_alert_silences_on_user_id"
  end

  create_table "api_tokens", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.datetime "last_used_at"
    t.string "last_used_ip"
    t.string "name", null: false
    t.datetime "revoked_at"
    t.string "scope", default: "read", null: false
    t.string "token_digest", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["token_digest"], name: "index_api_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_api_tokens_on_user_id"
  end

  create_table "app_memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "managed_app_id", null: false
    t.integer "user_id", null: false
    t.index ["managed_app_id"], name: "index_app_memberships_on_managed_app_id"
    t.index ["user_id", "managed_app_id"], name: "index_app_memberships_on_user_id_and_managed_app_id", unique: true
    t.index ["user_id"], name: "index_app_memberships_on_user_id"
  end

  create_table "audit_logs", force: :cascade do |t|
    t.string "action_name", null: false
    t.text "command"
    t.string "config_digest"
    t.datetime "created_at", null: false
    t.string "detail"
    t.text "detail_args"
    t.string "detail_key"
    t.text "diagnosis"
    t.integer "duration_ms"
    t.datetime "finished_at"
    t.text "hosts"
    t.integer "managed_app_id"
    t.text "output_digest"
    t.string "result", default: "pending", null: false
    t.string "target"
    t.integer "target_user_id"
    t.string "target_version"
    t.integer "user_id", null: false
    t.index ["created_at"], name: "index_audit_logs_on_created_at"
    t.index ["managed_app_id", "created_at"], name: "index_audit_logs_on_managed_app_id_and_created_at"
    t.index ["managed_app_id"], name: "index_audit_logs_on_managed_app_id"
    t.index ["target_user_id"], name: "index_audit_logs_on_target_user_id"
    t.index ["user_id"], name: "index_audit_logs_on_user_id"
  end

  create_table "backup_destinations", force: :cascade do |t|
    t.string "access_key_id"
    t.string "bucket"
    t.datetime "created_at", null: false
    t.string "directory"
    t.string "endpoint"
    t.text "last_check_error"
    t.datetime "last_checked_at"
    t.string "name", null: false
    t.boolean "path_style", default: true, null: false
    t.string "prefix"
    t.string "provider", default: "s3", null: false
    t.string "region", default: "us-east-1", null: false
    t.text "secret_access_key"
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_backup_destinations_on_name", unique: true
  end

  create_table "backup_plans", force: :cascade do |t|
    t.string "accessory", null: false
    t.integer "backup_destination_id", null: false
    t.datetime "created_at", null: false
    t.string "database"
    t.boolean "enabled", default: true, null: false
    t.string "engine", null: false
    t.integer "every_hours", default: 24, null: false
    t.integer "keep", default: 7, null: false
    t.integer "managed_app_id", null: false
    t.datetime "next_run_at"
    t.datetime "updated_at", null: false
    t.index ["backup_destination_id"], name: "index_backup_plans_on_backup_destination_id"
    t.index ["managed_app_id", "accessory"], name: "index_backup_plans_on_managed_app_id_and_accessory", unique: true
    t.index ["managed_app_id"], name: "index_backup_plans_on_managed_app_id"
  end

  create_table "backup_runs", force: :cascade do |t|
    t.integer "backup_plan_id", null: false
    t.datetime "created_at", null: false
    t.text "diagnosis"
    t.text "error"
    t.datetime "finished_at"
    t.integer "managed_app_id", null: false
    t.string "object_key"
    t.datetime "pruned_at"
    t.bigint "size_bytes"
    t.datetime "started_at", null: false
    t.string "state", default: "running", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["backup_plan_id", "started_at"], name: "index_backup_runs_on_backup_plan_id_and_started_at"
    t.index ["backup_plan_id"], name: "index_backup_runs_on_backup_plan_id"
    t.index ["managed_app_id", "finished_at"], name: "index_backup_runs_on_managed_app_id_and_finished_at"
    t.index ["managed_app_id"], name: "index_backup_runs_on_managed_app_id"
    t.index ["user_id"], name: "index_backup_runs_on_user_id"
  end

  create_table "certificate_checks", force: :cascade do |t|
    t.datetime "checked_at", null: false
    t.datetime "created_at", null: false
    t.text "error"
    t.string "host", null: false
    t.string "issuer"
    t.datetime "not_after"
    t.datetime "updated_at", null: false
    t.index ["host"], name: "index_certificate_checks_on_host", unique: true
  end

  create_table "config_versions", force: :cascade do |t|
    t.text "changed_fields"
    t.text "config_yaml", null: false
    t.datetime "created_at", null: false
    t.string "destination"
    t.text "destination_config_yaml"
    t.text "kamal_hooks"
    t.integer "managed_app_id", null: false
    t.integer "number", null: false
    t.integer "restored_from_number"
    t.text "secret_digests"
    t.string "source", default: "edit", null: false
    t.integer "user_id"
    t.index ["managed_app_id", "number"], name: "index_config_versions_on_managed_app_id_and_number", unique: true
    t.index ["managed_app_id"], name: "index_config_versions_on_managed_app_id"
    t.index ["user_id"], name: "index_config_versions_on_user_id"
  end

  create_table "container_metrics", force: :cascade do |t|
    t.bigint "block_read_bytes"
    t.bigint "block_write_bytes"
    t.string "container_name", null: false
    t.float "cpu_percent"
    t.string "host", null: false
    t.string "kind", null: false
    t.integer "managed_app_id", null: false
    t.bigint "mem_bytes"
    t.bigint "mem_limit_bytes"
    t.float "mem_percent"
    t.bigint "net_rx_bytes"
    t.bigint "net_tx_bytes"
    t.integer "pids"
    t.datetime "sampled_at", null: false
    t.string "source", null: false
    t.string "version"
    t.index ["managed_app_id", "host", "container_name", "sampled_at"], name: "index_container_metrics_unique_sample", unique: true
    t.index ["managed_app_id", "sampled_at"], name: "index_container_metrics_on_managed_app_id_and_sampled_at"
    t.index ["sampled_at"], name: "index_container_metrics_on_sampled_at"
  end

  create_table "credentials", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "fingerprint"
    t.string "kind", default: "ssh_key", null: false
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.text "value", null: false
    t.index ["name"], name: "index_credentials_on_name", unique: true
  end

  create_table "deploy_approvals", force: :cascade do |t|
    t.string "action_name", default: "deploy", null: false
    t.integer "api_token_id"
    t.integer "audit_log_id"
    t.boolean "auto_deploy", default: false, null: false
    t.string "config_digest"
    t.datetime "created_at", null: false
    t.datetime "decided_at"
    t.integer "decided_by_id"
    t.integer "managed_app_id", null: false
    t.string "status", default: "pending", null: false
    t.string "target_version", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["api_token_id"], name: "index_deploy_approvals_on_api_token_id"
    t.index ["audit_log_id"], name: "index_deploy_approvals_on_audit_log_id"
    t.index ["decided_by_id"], name: "index_deploy_approvals_on_decided_by_id"
    t.index ["managed_app_id"], name: "index_deploy_approvals_on_managed_app_id"
    t.index ["managed_app_id"], name: "index_deploy_approvals_one_pending_mcp", unique: true, where: "status = 'pending' AND api_token_id IS NOT NULL"
    t.index ["user_id"], name: "index_deploy_approvals_on_user_id"
  end

  create_table "deploy_events", force: :cascade do |t|
    t.integer "audit_log_id"
    t.string "command"
    t.datetime "created_at", null: false
    t.string "destination"
    t.datetime "failed_at"
    t.string "git_deployment_url"
    t.integer "managed_app_id", null: false
    t.datetime "observed_at"
    t.string "performer"
    t.datetime "recorded_at"
    t.string "source", default: "hook", null: false
    t.datetime "started_at"
    t.datetime "succeeded_at"
    t.datetime "updated_at", null: false
    t.string "verification"
    t.text "verification_notes"
    t.datetime "verified_at"
    t.string "version", null: false
    t.index ["audit_log_id"], name: "index_deploy_events_on_audit_log_id"
    t.index ["managed_app_id", "created_at"], name: "index_deploy_events_on_managed_app_id_and_created_at"
    t.index ["managed_app_id", "version", "succeeded_at"], name: "idx_on_managed_app_id_version_succeeded_at_fe5db543c5"
    t.index ["managed_app_id"], name: "index_deploy_events_on_managed_app_id"
  end

  create_table "deploy_freezes", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "ends_at"
    t.integer "managed_app_id"
    t.string "reason"
    t.datetime "starts_at", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["managed_app_id"], name: "index_deploy_freezes_on_managed_app_id"
    t.index ["starts_at", "ends_at"], name: "index_deploy_freezes_on_starts_at_and_ends_at"
    t.index ["user_id"], name: "index_deploy_freezes_on_user_id"
  end

  create_table "dismissed_issues", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "issue_key", null: false
    t.string "since", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["issue_key", "since"], name: "index_dismissed_issues_on_issue_key_and_since", unique: true
    t.index ["user_id"], name: "index_dismissed_issues_on_user_id"
  end

  create_table "git_connections", force: :cascade do |t|
    t.string "api_url", null: false
    t.text "ca_certificate"
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.string "provider", null: false
    t.text "token", null: false
    t.datetime "updated_at", null: false
    t.string "web_url", null: false
    t.boolean "write_deployments", default: false, null: false
    t.index ["name"], name: "index_git_connections_on_name", unique: true
  end

  create_table "host_metrics", force: :cascade do |t|
    t.bigint "cpu_idle_jiffies"
    t.float "cpu_percent"
    t.bigint "cpu_total_jiffies"
    t.integer "cpus"
    t.bigint "disk_total_bytes"
    t.bigint "disk_used_bytes"
    t.string "host", null: false
    t.float "load1"
    t.float "load15"
    t.float "load5"
    t.integer "managed_app_id", null: false
    t.bigint "mem_available_bytes"
    t.bigint "mem_total_bytes"
    t.datetime "sampled_at", null: false
    t.bigint "swap_free_bytes"
    t.bigint "swap_total_bytes"
    t.index ["managed_app_id", "host", "sampled_at"], name: "index_host_metrics_on_managed_app_id_and_host_and_sampled_at", unique: true
    t.index ["managed_app_id"], name: "index_host_metrics_on_managed_app_id"
    t.index ["sampled_at"], name: "index_host_metrics_on_sampled_at"
  end

  create_table "instance_settings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "license_text"
    t.boolean "mcp_enabled", default: false, null: false
    t.integer "panel_backup_destination_id"
    t.integer "panel_backup_keep", default: 7, null: false
    t.datetime "updated_at", null: false
    t.index ["panel_backup_destination_id"], name: "index_instance_settings_on_panel_backup_destination_id"
  end

  create_table "managed_apps", force: :cascade do |t|
    t.integer "auto_deploy_audit_log_id"
    t.integer "auto_deploy_by_id"
    t.datetime "auto_deploy_checked_at"
    t.string "auto_deploy_detail"
    t.boolean "auto_deploy_enabled", default: false, null: false
    t.string "auto_deploy_status"
    t.string "auto_deploy_version"
    t.boolean "config_from_git", default: false, null: false
    t.string "config_path", default: "config/deploy.yml", null: false
    t.text "config_yaml", null: false
    t.datetime "created_at", null: false
    t.datetime "deactivated_at"
    t.datetime "deploys_paused_at"
    t.integer "deploys_paused_by_id"
    t.string "deploys_paused_reason"
    t.string "destination"
    t.text "destination_config_yaml"
    t.datetime "first_poll_error_at"
    t.string "git_branch"
    t.integer "git_connection_id"
    t.string "hook_token_digest"
    t.text "kamal_hooks"
    t.text "kamal_secrets"
    t.datetime "last_converged_at"
    t.string "last_converged_version"
    t.text "last_hook_rejection"
    t.datetime "last_hook_rejection_at"
    t.text "last_poll_error"
    t.datetime "last_poll_error_at"
    t.boolean "mcp_actions_allowed", default: false, null: false
    t.string "name", null: false
    t.string "public_name"
    t.boolean "public_status", default: false, null: false
    t.integer "registry_credential_id"
    t.string "repository"
    t.boolean "require_deploy_approval", default: false, null: false
    t.integer "ssh_credential_id"
    t.datetime "updated_at", null: false
    t.string "version_format", default: "sha", null: false
    t.index ["auto_deploy_by_id"], name: "index_managed_apps_on_auto_deploy_by_id"
    t.index ["deploys_paused_by_id"], name: "index_managed_apps_on_deploys_paused_by_id"
    t.index ["git_connection_id"], name: "index_managed_apps_on_git_connection_id"
    t.index ["hook_token_digest"], name: "index_managed_apps_on_hook_token_digest", unique: true
    t.index ["name"], name: "index_managed_apps_on_name", unique: true
    t.index ["registry_credential_id"], name: "index_managed_apps_on_registry_credential_id"
    t.index ["ssh_credential_id"], name: "index_managed_apps_on_ssh_credential_id"
  end

  create_table "notification_channels", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.string "kind", null: false
    t.datetime "last_delivered_at"
    t.text "last_error"
    t.datetime "last_error_at"
    t.string "name", null: false
    t.text "secret"
    t.text "target", null: false
    t.datetime "updated_at", null: false
    t.boolean "weekly_summary", default: false, null: false
    t.index ["name"], name: "index_notification_channels_on_name", unique: true
  end

  create_table "observations", force: :cascade do |t|
    t.string "container_name"
    t.datetime "created_at", null: false
    t.string "docker_status"
    t.string "error"
    t.string "health"
    t.string "host", null: false
    t.integer "managed_app_id", null: false
    t.datetime "observed_at", null: false
    t.boolean "reachable", default: true, null: false
    t.string "role"
    t.string "version"
    t.index ["managed_app_id", "host", "observed_at"], name: "index_observations_on_managed_app_id_and_host_and_observed_at"
    t.index ["managed_app_id", "observed_at"], name: "index_observations_on_managed_app_id_and_observed_at"
    t.index ["managed_app_id"], name: "index_observations_on_managed_app_id"
  end

  create_table "panel_backups", force: :cascade do |t|
    t.integer "backup_destination_id", null: false
    t.datetime "created_at", null: false
    t.text "error"
    t.datetime "finished_at"
    t.string "object_key"
    t.datetime "pruned_at"
    t.integer "size_bytes"
    t.datetime "started_at", null: false
    t.string "state", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["backup_destination_id"], name: "index_panel_backups_on_backup_destination_id"
    t.index ["started_at"], name: "index_panel_backups_on_started_at"
    t.index ["user_id"], name: "index_panel_backups_on_user_id"
  end

  create_table "proxy_targets", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "error"
    t.string "host", null: false
    t.integer "managed_app_id", null: false
    t.datetime "observed_at", null: false
    t.string "proxy_version"
    t.text "raw"
    t.boolean "reachable", default: true, null: false
    t.string "service_name"
    t.string "state"
    t.string "target"
    t.index ["managed_app_id", "host", "observed_at"], name: "index_proxy_targets_on_managed_app_id_and_host_and_observed_at"
    t.index ["managed_app_id", "observed_at"], name: "index_proxy_targets_on_managed_app_id_and_observed_at"
    t.index ["managed_app_id"], name: "index_proxy_targets_on_managed_app_id"
  end

  create_table "registry_credentials", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.string "server"
    t.datetime "updated_at", null: false
    t.text "value", null: false
    t.index ["name"], name: "index_registry_credentials_on_name", unique: true
  end

  create_table "sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "ip_address"
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.integer "user_id", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "ssh_host_keys", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "fingerprint", null: false
    t.string "host", null: false
    t.string "key_type", null: false
    t.text "public_key", null: false
    t.datetime "updated_at", null: false
    t.index ["host", "key_type"], name: "index_ssh_host_keys_on_host_and_key_type", unique: true
  end

  create_table "status_samples", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.date "day", null: false
    t.integer "degraded", default: 0, null: false
    t.integer "managed_app_id", null: false
    t.integer "ok", default: 0, null: false
    t.integer "total", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["managed_app_id", "day"], name: "index_status_samples_on_managed_app_id_and_day", unique: true
    t.index ["managed_app_id"], name: "index_status_samples_on_managed_app_id"
  end

  create_table "users", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "deactivated_at"
    t.string "email_address", null: false
    t.string "locale"
    t.string "nickname"
    t.datetime "otp_enabled_at"
    t.integer "otp_last_step"
    t.text "otp_recovery_digests"
    t.string "otp_secret"
    t.string "password_digest", null: false
    t.string "role", default: "ops", null: false
    t.datetime "updated_at", null: false
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
  end

  add_foreign_key "alert_events", "alert_rules"
  add_foreign_key "alert_events", "managed_apps"
  add_foreign_key "alert_rule_channels", "alert_rules"
  add_foreign_key "alert_rule_channels", "notification_channels"
  add_foreign_key "alert_rules", "managed_apps"
  add_foreign_key "alert_silences", "managed_apps"
  add_foreign_key "alert_silences", "users"
  add_foreign_key "api_tokens", "users"
  add_foreign_key "app_memberships", "managed_apps"
  add_foreign_key "app_memberships", "users"
  add_foreign_key "audit_logs", "managed_apps"
  add_foreign_key "audit_logs", "users"
  add_foreign_key "audit_logs", "users", column: "target_user_id"
  add_foreign_key "backup_plans", "backup_destinations"
  add_foreign_key "backup_plans", "managed_apps"
  add_foreign_key "backup_runs", "backup_plans"
  add_foreign_key "backup_runs", "managed_apps"
  add_foreign_key "backup_runs", "users"
  add_foreign_key "config_versions", "managed_apps"
  add_foreign_key "config_versions", "users"
  add_foreign_key "container_metrics", "managed_apps"
  add_foreign_key "deploy_approvals", "api_tokens", on_delete: :nullify
  add_foreign_key "deploy_approvals", "audit_logs"
  add_foreign_key "deploy_approvals", "managed_apps"
  add_foreign_key "deploy_approvals", "users"
  add_foreign_key "deploy_approvals", "users", column: "decided_by_id"
  add_foreign_key "deploy_events", "audit_logs"
  add_foreign_key "deploy_events", "managed_apps"
  add_foreign_key "deploy_freezes", "managed_apps"
  add_foreign_key "deploy_freezes", "users"
  add_foreign_key "dismissed_issues", "users"
  add_foreign_key "host_metrics", "managed_apps"
  add_foreign_key "instance_settings", "backup_destinations", column: "panel_backup_destination_id"
  add_foreign_key "managed_apps", "credentials", column: "ssh_credential_id"
  add_foreign_key "managed_apps", "git_connections"
  add_foreign_key "managed_apps", "registry_credentials"
  add_foreign_key "managed_apps", "users", column: "auto_deploy_by_id", on_delete: :nullify
  add_foreign_key "managed_apps", "users", column: "deploys_paused_by_id"
  add_foreign_key "observations", "managed_apps"
  add_foreign_key "panel_backups", "backup_destinations"
  add_foreign_key "panel_backups", "users"
  add_foreign_key "proxy_targets", "managed_apps"
  add_foreign_key "sessions", "users"
  add_foreign_key "status_samples", "managed_apps"
end
