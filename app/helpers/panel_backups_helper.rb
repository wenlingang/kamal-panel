module PanelBackupsHelper
  # The encryption keys were generated into the panel's volume (lib/panel_secrets.rb) instead of
  # coming from environment variables: a lost volume loses them too, and a backup alone can't be read.
  def panel_secrets_in_volume? = Rails.root.join("storage/panel_secrets.yml").exist?
end
