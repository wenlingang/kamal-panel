# Panel-wide settings: one row. Read through .current so callers never deal with "no row yet".
class InstanceSetting < ApplicationRecord
  def self.current = first || create!

  def self.mcp_enabled? = current.mcp_enabled?
end
