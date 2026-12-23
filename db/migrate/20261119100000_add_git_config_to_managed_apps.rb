class AddGitConfigToManagedApps < ActiveRecord::Migration[8.1]
  def change
    # Where the app's deploy.yml lives in its repository; the destination file sits next to it.
    add_column :managed_apps, :config_path, :string, null: false, default: "config/deploy.yml"
    # Deploys apply the repository's config at the deployed commit instead of the stored copy.
    add_column :managed_apps, :config_from_git, :boolean, null: false, default: false
  end
end
