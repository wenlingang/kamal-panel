# The kamal-proxy version running on the host when the row was collected (nil when it can't be told).
class AddProxyVersionToProxyTargets < ActiveRecord::Migration[8.1]
  def change
    add_column :proxy_targets, :proxy_version, :string
  end
end
