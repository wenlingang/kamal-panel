module Actions
  # Releases Kamal's deploy lock (`kamal lock release`) even if a deploy may still hold it.
  # Runs without taking the lock itself, and the operator must confirm by typing the app's name.
  class ForceUnlock < Base
    def self.requires_lock? = false
    def self.confirm_by_name? = true

    def cli_args = %w[lock release]
  end
end
