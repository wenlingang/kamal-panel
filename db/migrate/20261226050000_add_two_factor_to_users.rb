# Two-step verification (TOTP). All nullable: nobody has it on after upgrading, and signing in
# works as before until a person turns it on for their own account.
class AddTwoFactorToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :otp_secret, :string
    add_column :users, :otp_enabled_at, :datetime
    add_column :users, :otp_last_step, :integer
    add_column :users, :otp_recovery_digests, :text
  end
end
