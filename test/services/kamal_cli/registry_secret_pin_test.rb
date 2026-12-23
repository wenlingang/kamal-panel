require "test_helper"

# The registry password goes into .kamal/secrets-common only for the registry the credential was
# registered for. Plain TestCase (no fake host): only the secrets content is under test.
class KamalCli::RegistrySecretPinTest < ActiveSupport::TestCase
  setup do
    @managed_app = ManagedApp.create!(name: "blog", config_yaml: file_fixture("simple_deploy.yml").read,
                                      destination: "production")
  end

  def secrets_for(server)
    @managed_app.update!(registry_credential: RegistryCredential.create!(name: "reg-#{SecureRandom.hex(3)}", value: "s3cret", server:))
    KamalCli::Invocation.new(ManagedApp.find(@managed_app.id)).send(:secrets_common_content)
  end

  test "injects the password for the registry the credential was registered for" do
    assert_equal "KAMAL_REGISTRY_PASSWORD='s3cret'\n", secrets_for("https://registry.example.com/")
  end

  test "refuses to hand the password to a registry deploy.yml was pointed at afterwards" do
    error = assert_raises(ArgumentError) { secrets_for("evil.example.net") }
    assert_match "evil.example.net", error.message
  end

  test "a credential without a recorded server keeps working as before" do
    assert_equal "KAMAL_REGISTRY_PASSWORD='s3cret'\n", secrets_for(nil)
  end
end
