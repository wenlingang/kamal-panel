# The saved .kamal/secrets text, edited one variable at a time.
#
# The text stays the source of truth: comments, `$(kamal secrets fetch ...)` lines and the order are
# kept as written, and only the lines of the variables being changed are rewritten. Values are never
# read back out (the field is write-only); callers get variable names only.
class KamalSecretsText
  # Dotenv's own line pattern (dotenv 3.2, Dotenv::Parser::LINE), copied so a key's span here is
  # exactly what Kamal reads: a quoted value may run over several lines.
  LINE = /
    (?:^|\A)
    \s*
    (?<export>export\s+)?
    (?<key>[\w.]+)
    (?<separator>\s*=\s*?|:\s+?)
    (?<value>
      \s*'(?:\\'|[^'])*'
      |
      \s*"(?:\\"|[^"])*"
      |
      [^\#\n]+
    )?
    \s*
    (?:\#.*)?
    (?:$|\z)
  /x

  # What a new variable may be called: a shell-style name, so `deploy.yml`'s env.secret can name it.
  NAME_FORMAT = /\A[A-Za-z_][A-Za-z0-9_]*\z/

  Result = Struct.new(:text, :errors, :added, :changed, :removed, keyword_init: true)

  # A value as a dotenv line Kamal reads back verbatim: single quotes when that is literal enough,
  # otherwise double quotes with `\`, `"` and `$` escaped (so `$(...)` is not run). Newlines stay
  # literal inside the double quotes; dotenv 3 does not expand `\n`.
  def self.encode(value)
    return "'#{value}'" unless value.include?("'") || value.include?("\n")

    escaped = value.gsub("\\") { "\\\\" }.gsub('"') { '\\"' }.gsub("$") { "\\$" }
    "\"#{escaped}\""
  end

  def initialize(text)
    @text = text.to_s
  end

  # Variable names in the order they first appear; a name set twice is listed once (dotenv keeps the
  # last one).
  def names
    entries.map(&:first).uniq
  end

  # set: { NAME => new value } (replaces every line of NAME, or appends it), delete: [NAME].
  # Blank values in set mean "keep" and are ignored, so an untouched row changes nothing.
  def apply(set: {}, delete: [])
    errors = []
    set = set.to_h.transform_keys(&:to_s).reject { |_, value| value.to_s.empty? }
    delete = Array(delete).map(&:to_s).uniq - set.keys
    existing = names

    set.each_key do |name|
      errors << [ :invalid_name, name ] unless existing.include?(name) || name.match?(NAME_FORMAT)
    end
    return Result.new(text: @text, errors:, added: [], changed: [], removed: []) if errors.any?

    text = @text.dup
    removed = delete & existing
    # Right to left, so earlier offsets stay valid while later spans are cut out.
    entries.reverse_each do |name, from, to|
      if removed.include?(name)
        text[from...to] = ""
      elsif set.key?(name)
        last = entries.select { |entry_name, _, _| entry_name == name }.last
        replacement = from == last[1] ? "#{name}=#{self.class.encode(set[name].to_s)}" : nil
        text[from...to] = replacement ? "#{replacement}\n" : ""
      end
    end

    added = set.keys - existing
    if added.any?
      text << "\n" unless text.empty? || text.end_with?("\n")
      added.each { |name| text << "#{name}=#{self.class.encode(set[name].to_s)}\n" }
    end

    Result.new(text:, errors:, added:, changed: set.keys & existing, removed:)
  end

  private
    # [name, from, to]: from is the start of the key's first line, to is past its last line's
    # newline, so cutting [from, to) removes the variable's lines and nothing else.
    def entries
      @entries ||= @text.to_enum(:scan, LINE).map do
        match = Regexp.last_match
        key_start = match.begin(:export) || match.begin(:key)
        from = key_start.zero? ? 0 : (@text.rindex("\n", key_start - 1) || -1) + 1
        # Not match.end(0): the pattern's trailing \s* also swallows the blank lines that follow.
        newline = @text.index("\n", match.end(:value) || match.end(:separator))
        to = newline ? newline + 1 : @text.length
        [ match[:key], from, to ]
      end
    end
end
