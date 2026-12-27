require "test_helper"
require "kamal"

class KamalSecretsTextTest < ActiveSupport::TestCase
  SAMPLE = <<~TEXT
    # 1Password
    SECRETS=$(kamal secrets fetch --adapter 1password --account acme --from Vault/Blog DB_PASSWORD)
    DB_PASSWORD=$(kamal secrets extract DB_PASSWORD $SECRETS)

    export RAILS_MASTER_KEY='old'
    CERT="-----BEGIN-----
    abc
    -----END-----" # multi-line
    RAILS_MASTER_KEY=older
  TEXT

  # What Kamal itself reads from the text: the panel's edit must round-trip through Kamal::Secrets.
  def kamal_read(text, name)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, ".kamal"))
      File.write(File.join(dir, ".kamal/secrets-common"), text)
      Dir.chdir(dir) { Kamal::Secrets.new[name] }
    end
  end

  test "lists names once, in order, never values" do
    assert_equal %w[SECRETS DB_PASSWORD RAILS_MASTER_KEY CERT], KamalSecretsText.new(SAMPLE).names
    assert_equal [], KamalSecretsText.new(nil).names
  end

  test "replacing a duplicated name rewrites its last line only and leaves the rest of the file as written" do
    result = KamalSecretsText.new(SAMPLE).apply(set: { "RAILS_MASTER_KEY" => "new" })

    assert_equal [ "RAILS_MASTER_KEY" ], result.changed
    assert_includes result.text, "export RAILS_MASTER_KEY='old'\n"
    assert result.text.end_with?("RAILS_MASTER_KEY='new'\n")
    assert_includes result.text, "# 1Password\nSECRETS=$(kamal secrets fetch"
    assert_includes result.text, "CERT=\"-----BEGIN-----\nabc\n-----END-----\" # multi-line"
  end

  test "removing a multi-line value takes all of its lines" do
    result = KamalSecretsText.new(SAMPLE).apply(delete: [ "CERT", "NOT_THERE" ])

    assert_equal [ "CERT" ], result.removed
    assert_not_includes result.text, "BEGIN"
    assert_not_includes result.text, "abc"
    assert_equal %w[SECRETS DB_PASSWORD RAILS_MASTER_KEY], KamalSecretsText.new(result.text).names
  end

  test "adds new names at the end and blank values change nothing" do
    result = KamalSecretsText.new("A=1").apply(set: { "B" => "2", "A" => "" })

    assert_equal "A=1\nB='2'\n", result.text
    assert_equal [ "B" ], result.added
    assert_empty result.changed
  end

  test "values come back from Kamal exactly as typed, and $( ) in them is not run" do
    [ "plain", "it's", "a $(touch /tmp/x) ${HOME} \\ \"q\"", "line1\nline2", "x'\n\\n \\\" \"" ].each do |value|
      # No `kamal secrets fetch` line here: reading it back would call the 1Password CLI.
      text = KamalSecretsText.new("# x\nA='1'\n").apply(set: { "NEW_ONE" => value }).text
      assert_equal value, kamal_read(text, "NEW_ONE"), "value #{value.inspect}"
    end
  end

  test "refuses a new name that isn't a shell-style variable, and changes nothing" do
    result = KamalSecretsText.new("A=1").apply(set: { "bad-name" => "x", "B" => "2" }, delete: [ "A" ])

    assert_equal [ [ :invalid_name, "bad-name" ] ], result.errors
    assert_equal "A=1", result.text
  end

  test "a value ending in a backslash is refused instead of swallowing the next variable" do
    result = KamalSecretsText.new("A='old'\nB='#tag'\n").apply(set: { "A" => "p\\" })

    assert_equal [ [ :trailing_backslash, "A" ] ], result.errors
    assert_equal "A='old'\nB='#tag'\n", result.text
  end

  test "half-filled new rows are errors; empty ones are skipped" do
    result = KamalSecretsText.new("A=1").apply(add: [ [ "B", "" ], [ "", "x" ], [ "", "" ] ])

    assert_equal [ [ :blank_value, "B" ], [ :blank_name, "" ] ], result.errors
  end

  test "keeps an export prefix when replacing" do
    assert_equal "export A='2'\n", KamalSecretsText.new("export A=1\n").apply(set: { "A" => "2" }).text
  end

  test "a value needing double quotes may not contain $, which dotenv would not read back as typed" do
    result = KamalSecretsText.new("A=1").apply(set: { "A" => "a'b$(c" })

    assert_equal [ [ :dollar_in_quotes, "A" ] ], result.errors
  end

  test "a ticked remove wins over a typed value" do
    result = KamalSecretsText.new("A=1\nB=2\n").apply(set: { "A" => "typed" }, delete: [ "A" ])

    assert_equal "B=2\n", result.text
    assert_equal [ "A" ], result.removed
  end

  test "reads lines the way dotenv does: bare names and CR line breaks" do
    assert_equal %w[A B DB_URL], KamalSecretsText.new("A=1\rB=2\r\nDB_URL\n").names
    assert_equal "B=2\nDB_URL\n", KamalSecretsText.new("A=1\rB=2\r\nDB_URL\n").apply(delete: [ "A" ]).text
  end

  test "CRLF from a textarea is stored as LF and reads back" do
    result = KamalSecretsText.new("A=1\n").apply(set: { "CERT" => "x'\r\nline" })

    assert_empty result.errors
    assert result.text.end_with?("CERT=\"x'\nline\"\n")
  end

  test "a bare export doesn't count as a definition, and a new row re-creates a removed name" do
    assert_equal [], KamalSecretsText.new("export DB_URL\n").names
    assert_equal "A='new'\n", KamalSecretsText.new("A=1\n").apply(delete: [ "A" ], add: [ [ "A", "new" ] ]).text
  end
end
