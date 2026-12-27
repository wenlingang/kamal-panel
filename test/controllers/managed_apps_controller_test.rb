require "test_helper"

class ManagedAppsControllerTest < ActionDispatch::IntegrationTest
  setup { sign_in_as(users(:two)) } # admin: onboarding an app is a write operation

  def valid_yaml
    file_fixture("simple_deploy.yml").read
  end

  def valid_key
    File.read(Rails.root.join("test/fake_host/id_ed25519"))
  end

  test "does not let ops onboard apps" do
    sign_in_as(users(:one)) # ops

    assert_no_difference "ManagedApp.count" do
      post managed_apps_path, params: {
        managed_app: { name: "blog", config_yaml: valid_yaml }
      }
    end

    assert_redirected_to root_path
  end

  # ---- Editing apps (branch app-edit) -------------------------------------------
  #
  # Before this, an app was permanently immutable once onboarded: no update, no destroy. After
  # credentials went into a shared pool this became a real flaw -- a referenced credential can't be
  # deleted, and "first switch the app to another credential" can't be done in the panel at all.

  def editable_app(**attrs)
    ManagedApp.create!({ name: "blog", config_yaml: valid_yaml, destination: "production" }.merge(attrs))
  end

  test "does not let a non-owning developer edit another app" do
    app = editable_app
    sign_in_as users(:three)

    patch managed_app_path(app), params: { managed_app: { name: "被别人改了" } }

    assert_equal "blog", app.reload.name
  end

  # Rebinding a credential is in effect "which private key to hand to this app", and credentials are
  # managed by admin alone. Hiding the dropdown in the view only saves one doomed click; the real
  # defense must be at the params layer, otherwise a hand-crafted PATCH would let a developer swap
  # their app onto any key in the pool.
  test "drops a developer's forged credential id params at the parameter layer" do
    credential = Credential.create!(kind: "ssh_key", value: valid_key, name: "别人的钥匙")
    app = editable_app
    AppMembership.create!(user: users(:three), managed_app: app)
    sign_in_as users(:three)

    patch managed_app_path(app), params: {
      managed_app: { name: "blog-renamed", ssh_credential_id: credential.id }
    }

    assert_equal "blog-renamed", app.reload.name, "the fields it may edit itself should still take effect"
    assert_nil app.ssh_credential, "the credential binding must not be changed by a non-admin"
  end

  # The edit form never shows secrets/hooks (write-only), so their textareas always submit blank.
  # Saving an unrelated change must not erase them; only the explicit clear checkbox does.
  test "a blank write-only field keeps the saved value, the clear checkbox erases it" do
    app = editable_app(kamal_secrets: "RAILS_MASTER_KEY=abc", kamal_hooks: { "pre-deploy" => "#!/bin/sh" }.to_json)

    patch managed_app_path(app), params: { managed_app: { name: "blog-renamed", kamal_secrets: "", kamal_hooks: "" } }
    app.reload
    assert_equal "blog-renamed", app.name
    assert_equal "RAILS_MASTER_KEY=abc", app.kamal_secrets
    assert_equal({ "pre-deploy" => "#!/bin/sh" }, app.kamal_hooks_scripts)
    assert_equal [ "name" ], AuditLog.where(action_name: "app.update").last.detail_args["fields"]

    patch managed_app_path(app), params: { managed_app: { kamal_secrets: "", kamal_hooks: "" },
                                           clear_kamal_secrets: "1", clear_kamal_hooks: "1" }
    app.reload
    assert_nil app.kamal_secrets
    assert_nil app.kamal_hooks
  end

  # Per-variable .kamal/secrets editing: replace one value, remove one, add one, without retyping the
  # rest; the audit row names the variables but never a value.
  test "an admin edits secrets one variable at a time" do
    app = editable_app(kamal_secrets: "# keep me\nA=old\nB=gone\nC=$(kamal secrets extract C $S)\n")

    patch managed_app_path(app), params: {
      managed_app: { name: "blog", kamal_secrets: "" },
      secret_edits: { set: { "A" => "new'value", "C" => "" }, delete: [ "B" ],
                      add: [ { name: "D", value: "4" }, { name: "", value: "" } ] }
    }

    app.reload
    assert_equal "# keep me\nA=\"new'value\"\nC=$(kamal secrets extract C $S)\nD='4'\n", app.kamal_secrets
    assert_equal [ "kamal_secrets(+D ~A -B)" ], AuditLog.where(action_name: "app.update").last.detail_args["fields"]
    assert_equal I18n.t("flash.app.updated_secrets", name: "blog"), flash[:notice]
  end

  test "submitting the form without touching secrets keeps their stored text as is" do
    app = editable_app(kamal_secrets: "A=1\r\nB=2\r\n")

    patch managed_app_path(app), params: { managed_app: { name: "renamed" }, secret_edits: { set: { "A" => "", "B" => "" } } }

    assert_equal "A=1\r\nB=2\r\n", app.reload.kamal_secrets
    assert_equal [ "name" ], AuditLog.where(action_name: "app.update").last.detail_args["fields"]
  end

  test "a whole-text replace wins over per-variable edits in the same submit" do
    app = editable_app(kamal_secrets: "A=1")

    patch managed_app_path(app), params: { managed_app: { kamal_secrets: "Z=9" },
                                           secret_edits: { set: { "A" => "2" } } }

    assert_equal "Z=9", app.reload.kamal_secrets
  end

  test "an invalid new variable name is refused and nothing is saved" do
    app = editable_app(kamal_secrets: "A=1")

    patch managed_app_path(app), params: { managed_app: { name: "renamed" },
                                           secret_edits: { add: [ { name: "1bad", value: "x" } ] } }

    assert_response :unprocessable_entity
    app.reload
    assert_equal "A=1", app.kamal_secrets
    assert_equal "blog", app.name
  end

  # After a failed save the table lists what is stored, not the edit that wasn't saved.
  test "a failed save re-renders the saved variables and says the secret edits were not kept" do
    app = editable_app(kamal_secrets: "A=1\nB=2")

    patch managed_app_path(app), params: { managed_app: { name: "" },
                                           secret_edits: { delete: [ "B" ], add: [ { name: "C", value: "3" } ] } }

    assert_response :unprocessable_entity
    assert_select "textarea[name='secret_edits[set][B]']", 1
    assert_select "textarea[name='secret_edits[set][C]']", 0
    assert_select ".hint-consequence", text: I18n.t("managed_apps.secret_variables.not_saved")
    assert_equal "A=1\nB=2", app.reload.kamal_secrets
  end

  test "a member's forged per-variable secret edits are ignored" do
    app = editable_app(kamal_secrets: "A=1")
    AppMembership.create!(user: users(:three), managed_app: app)
    sign_in_as users(:three)

    patch managed_app_path(app), params: { managed_app: { name: "blog-renamed" },
                                           secret_edits: { set: { "A" => "2" }, delete: [ "A" ] } }

    app.reload
    assert_equal "blog-renamed", app.name
    assert_equal "A=1", app.kamal_secrets
  end

  test "the edit page lists saved variable names, never values, and flags ones deploy.yml needs" do
    yaml = valid_yaml.sub("builder:\n  arch: amd64", "builder:\n  arch: amd64\nenv:\n  secret:\n    - RAILS_MASTER_KEY\n    - DB_URL")
    app = editable_app(config_yaml: yaml, kamal_secrets: "RAILS_MASTER_KEY=topsecret\nKAMAL_REGISTRY_PASSWORD=pw\n")

    get edit_managed_app_path(app)

    assert_response :success
    assert_select "textarea[name='secret_edits[set][RAILS_MASTER_KEY]']", 1
    assert_select "textarea[name='secret_edits[set][KAMAL_REGISTRY_PASSWORD]']", 1
    assert_select ".hint-consequence", text: /DB_URL/
    assert_select ".hint-consequence", text: /RAILS_MASTER_KEY/, count: 0
    assert_not_includes response.body, "topsecret"
  end

  # Applying the repository's config hands deploy.yml to whoever can push there: admin only.
  test "only admins can turn on config from Git or move config_path" do
    app = editable_app
    AppMembership.create!(user: users(:three), managed_app: app)
    sign_in_as users(:three)

    patch managed_app_path(app), params: { managed_app: { config_from_git: "1", config_path: "x/deploy.yml" } }
    app.reload
    assert_not app.config_from_git?
    assert_equal "config/deploy.yml", app.config_path

    sign_in_as users(:two)
    patch managed_app_path(app), params: { managed_app: { config_from_git: "1", config_path: "x/deploy.yml" } }
    app.reload
    assert app.config_from_git?
    assert_equal "x/deploy.yml", app.config_path
  end

  # ---- Deactivating and activating (branch app-deactivate) ------------------------------------

  test "a member cannot change config, secrets, hooks, repository or public status" do
    app = editable_app(kamal_secrets: "A=1", kamal_hooks: { "pre-deploy" => "#!/bin/sh" }.to_json, repository: "acme/blog")
    AppMembership.create!(user: users(:three), managed_app: app)
    sign_in_as users(:three)
    original_yaml = app.config_yaml

    patch managed_app_path(app), params: {
      managed_app: { name: "blog-2", git_branch: "release", config_yaml: "service: <%= 1 %>\n",
                     destination_config_yaml: "servers: [203.0.113.9]", kamal_secrets: "B=$(id)",
                     kamal_hooks: { "pre-connect" => "id" }.to_json, repository: "other/secret",
                     public_status: "1", public_name: "Blog" },
      clear_kamal_secrets: "1", clear_kamal_hooks: "1"
    }

    app.reload
    assert_equal "blog-2", app.name
    assert_equal "release", app.git_branch
    assert_equal original_yaml, app.config_yaml
    assert_nil app.destination_config_yaml
    assert_equal "A=1", app.kamal_secrets
    assert_equal({ "pre-deploy" => "#!/bin/sh" }, app.kamal_hooks_scripts)
    assert_equal "acme/blog", app.repository
    assert_not app.public_status?
  end

  test "a member sees the config read-only on the edit page" do
    app = editable_app
    AppMembership.create!(user: users(:three), managed_app: app)
    sign_in_as users(:three)

    get edit_managed_app_path(app)

    assert_response :success
    assert_select "textarea[name='managed_app[config_yaml]']", 0
    assert_select "textarea[name='managed_app[kamal_secrets]']", 0
    assert_select "input[name='managed_app[repository]']", 0
    assert_select "input[name='managed_app[public_status]']", 0
    assert_select "input[name='managed_app[git_branch]']", 1
  end

  test "an admin can still change config and public status" do
    app = editable_app
    patch managed_app_path(app), params: { managed_app: { repository: "acme/blog", public_status: "1", public_name: "Blog" } }

    app.reload
    assert_equal "acme/blog", app.repository
    assert app.public_status?
  end
end
