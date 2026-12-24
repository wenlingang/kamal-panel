require "test_helper"

# Trust on first use without a real SSH server: drive net-ssh's own :accept_new verifier against
# the database-backed store, the way Net::SSH::Transport::Session does.
class Collectors::KnownHostsTest < ActiveSupport::TestCase
  FakeSession = Struct.new(:host_keys)

  def verify(host, key)
    session = FakeSession.new(Collectors::KnownHosts.search_for(host))
    Net::SSH::Verifiers::AcceptNew.new.verify(session:, key:, fingerprint: key.fingerprint("sha256"))
  end

  setup do
    @key = OpenSSL::PKey::RSA.new(2048).public_key
    @other = OpenSSL::PKey::RSA.new(2048).public_key
  end

  test "the first key a host shows is remembered and accepted again" do
    assert verify("10.0.0.1", @key)
    record = SshHostKey.find_by!(host: "10.0.0.1")
    assert_equal "ssh-rsa", record.key_type
    assert_equal @key.fingerprint("sha256"), record.fingerprint
    assert_equal @key.to_blob, record.to_key.to_blob

    assert verify("10.0.0.1", @key)
    assert_equal 1, SshHostKey.where(host: "10.0.0.1").count
  end

  test "a different key later is refused until the record is reset" do
    verify("10.0.0.1", @key)

    assert_raises(Net::SSH::HostKeyMismatch) { verify("10.0.0.1", @other) }
    assert_equal @key.fingerprint("sha256"), SshHostKey.find_by!(host: "10.0.0.1").fingerprint

    SshHostKey.where(host: "10.0.0.1").delete_all
    assert verify("10.0.0.1", @other)
  end

  test "hosts on another port or behind another jump host are separate entries" do
    assert_equal "10.0.0.1", SshHostKey.host_alias("10.0.0.1", {})
    assert_equal "10.0.0.1", SshHostKey.host_alias("10.0.0.1", { port: 22 })
    assert_equal "[10.0.0.1]:2222", SshHostKey.host_alias("10.0.0.1", { port: 2222 })
    assert_equal "10.0.0.1 via root@bastion-a",
                 SshHostKey.host_alias("10.0.0.1", { proxy: Net::SSH::Proxy::Jump.new("root@bastion-a") })

    verify("10.0.0.1", @key)
    assert verify("[10.0.0.1]:2222", @other)
  end
end
