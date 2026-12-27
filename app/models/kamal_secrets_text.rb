# The saved .kamal/secrets text, edited one variable at a time.
#
# The text stays the source of truth: comments, `$(kamal secrets fetch ...)` lines and the order are
# kept as written, and only the lines of the variables being changed are rewritten. Values are never
# read back out (the field is write-only); callers get variable names only.
class KamalSecretsText
  # Dotenv's own line pattern (dotenv 3.2, Dotenv::Parser::LINE; only the separator group is named
  # here), copied so a key's span is exactly what Kamal reads: a quoted value may run over several
  # lines, and a bare `NAME` line defines NAME as empty.
  LINE = /
    (?:^|\A)
    \s*
    (?<export>export\s+)?
    (?<key>[\w.]+)
    (?:
      (?<separator>\s*=\s*?|:\s+?)
      (?<value>
        \s*'(?:\\'|[^'])*'
        |
        \s*"(?:\\"|[^"])*"
        |
        [^\#\n]+
      )?
    )?
    \s*
    (?:\#.*)?
    (?:$|\z)
  /x

  # What a new variable may be called: a shell-style name, so `deploy.yml`'s env.secret can name it.
  NAME_FORMAT = /\A[A-Za-z_][A-Za-z0-9_]*\z/

  Result = Struct.new(:text, :errors, :added, :changed, :removed, keyword_init: true)

  # A value as a dotenv line Kamal reads back verbatim: single quotes when that is literal enough,
  # otherwise double quotes with `\` and `"` escaped. Newlines stay literal inside the double quotes;
  # dotenv 3 does not expand `\n`. A `$` inside double quotes can't be written reliably (dotenv keeps
  # or drops the backslash of `\$` depending on what follows), so apply refuses those values.
  def self.encode(value)
    return "'#{value}'" unless value.include?("'") || value.include?("\n")

    escaped = value.gsub("\\") { "\\\\" }.gsub('"') { '\\"' }
    "\"#{escaped}\""
  end

  def initialize(text)
    # Dotenv reads \r\n and a lone \r as line breaks; so must the spans here.
    @text = text.to_s.gsub(/\r\n?/, "\n")
  end

  # Variable names in the order they first appear; a name set twice is listed once (dotenv keeps the
  # last one).
  def names
    entries.select { |entry| entry[4] }.map(&:first).uniq
  end

  # set: { NAME => new value }, delete: [NAME], add: [[name, value]] (new rows; an existing name is
  # replaced). Blank values in set mean "keep" and are ignored, so an untouched row changes nothing;
  # a half-filled add row is an error, not silently dropped; a ticked remove wins over a typed value.
  # A name defined more than once has only its last line rewritten: lines in between may read the
  # earlier value through $NAME, and dotenv's result is the last definition anyway.
  def apply(set: {}, delete: [], add: [])
    errors = []
    # A textarea submits CRLF; the text is read with LF (as dotenv does), so values must match it.
    set = set.to_h.to_h { |name, value| [ name.to_s, value.to_s.gsub(/\r\n?/, "\n") ] }.reject { |_, value| value.empty? }
    delete = Array(delete).map(&:to_s).uniq
    # A ticked remove wins over a value typed into the same row; a new row with that name re-creates it.
    set = set.except(*delete)
    add.each do |name, value|
      value = value.to_s.gsub(/\r\n?/, "\n")
      name = name.to_s.strip
      next if name.empty? && value.to_s.empty?

      if name.empty? then errors << [ :blank_name, "" ]
      elsif value.to_s.empty? then errors << [ :blank_value, name ]
      else set[name] = value.to_s
      end
    end
    delete -= set.keys
    existing = names

    set.each do |name, value|
      errors << [ :invalid_name, name ] unless existing.include?(name) || name.match?(NAME_FORMAT)
      # Dotenv's pattern reads a backslash before the closing quote as an escaped quote, so the value
      # would run on into the next variable's line.
      errors << [ :trailing_backslash, name ] if value.end_with?("\\")
      errors << [ :dollar_in_quotes, name ] if value.include?("$") && (value.include?("'") || value.include?("\n"))
    end
    return unchanged(errors) if errors.any?

    text = @text.dup
    removed = delete & existing
    # Right to left, so earlier offsets stay valid while later spans are cut out.
    entries.reverse_each do |name, from, to, export|
      if removed.include?(name)
        text[from...to] = ""
      elsif set.key?(name) && from == entries.reverse.find { |entry| entry[0] == name }[1]
        text[from...to] = "#{export}#{line_for(name, set[name])}\n"
      end
    end

    added = set.keys - existing
    if added.any?
      text << "\n" unless text.empty? || text.end_with?("\n")
      added.each { |name| text << "#{line_for(name, set[name])}\n" }
    end

    # The rewritten text must read back as intended: the same names, each set line spanning exactly
    # what was written. Anything else would hand Kamal a different file than the form showed.
    check = self.class.new(text)
    expected = (existing - removed) | added
    written = set.all? { |name, value| check.last_lines(name).to_s.end_with?("#{line_for(name, value)}\n") }
    return unchanged([ [ :unreadable, set.keys.join(", ") ] ]) unless check.names.sort == expected.sort && written

    Result.new(text:, errors:, added:, changed: set.keys & existing, removed:)
  end

  # The lines of NAME's last definition, as written.
  def last_lines(name)
    _, from, to = entries.reverse.find { |entry| entry[0] == name }
    @text[from...to] if from
  end

  private
    def line_for(name, value) = "#{name}=#{self.class.encode(value)}"

    def unchanged(errors) = Result.new(text: @text, errors:, added: [], changed: [], removed: [])

    # [name, from, to, export, defines]: from is the start of the key's first line, to is past its last line's
    # newline, so cutting [from, to) removes the variable's lines and nothing else.
    def entries
      @entries ||= @text.to_enum(:scan, LINE).map do
        match = Regexp.last_match
        key_start = match.begin(:export) || match.begin(:key)
        from = key_start.zero? ? 0 : (@text.rindex("\n", key_start - 1) || -1) + 1
        # Not match.end(0): the pattern's trailing \s* also swallows the blank lines that follow.
        newline = @text.index("\n", match.end(:value) || match.end(:separator) || match.end(:key))
        to = newline ? newline + 1 : @text.length
        # `export NAME` without a value only re-exports an earlier definition (dotenv fails if there
        # is none), so it doesn't define NAME; removing NAME still removes that line.
        [ match[:key], from, to, match[:export], !(match[:export] && match[:value].nil?) ]
      end
    end
end
