# The stored deploy.yml (and destination file) against the repository's copy at a ref. Text only:
# Kamal config is ERB, so the repository's files are never parsed here, just compared line by line.
# A Git platform outage is an answer too (error), never an exception for the caller.
class GitConfigDiff
  # status: :same, :changed or :missing_in_repo. lines: unified diff lines ("@@", " x", "-x", "+x").
  FileDiff = Data.define(:path, :status, :lines, :repo_text)

  # Lines of unchanged text kept around each change.
  CONTEXT = 3
  # Past this many table cells the LCS gets slow; show a whole-file replacement instead.
  MAX_CELLS = 4_000_000

  def initialize(managed_app, ref)
    @managed_app = managed_app
    @ref = ref.to_s
  end

  attr_reader :managed_app, :ref

  def files
    load
    @files
  end

  def error
    load
    @error
  end

  def changed? = files.to_a.any? { |file| file.status != :same }
  def missing? = files.to_a.any? { |file| file.status == :missing_in_repo }

  # The repository's text for the stored column, nil when the repository has no such file.
  def repo_config_yaml = files.to_a.first&.repo_text
  def repo_destination_config_yaml = files.to_a.second&.repo_text

  # Plain LCS line diff, grouped into hunks with CONTEXT lines around each change.
  def self.unified(old_text, new_text)
    old_lines = normalize(old_text).lines(chomp: true)
    new_lines = normalize(new_text).lines(chomp: true)
    ops = if old_lines.size * new_lines.size > MAX_CELLS
      old_lines.map { |line| [ "-", line ] } + new_lines.map { |line| [ "+", line ] }
    else
      line_ops(old_lines, new_lines)
    end
    hunks(ops)
  end

  def self.normalize(text) = text.to_s.gsub("\r\n", "\n").sub(/\n*\z/, "\n")

  def self.line_ops(a, b)
    # lengths[i][j] = LCS length of a[i..] and b[j..]
    lengths = Array.new(a.size + 1) { Array.new(b.size + 1, 0) }
    (a.size - 1).downto(0) do |i|
      (b.size - 1).downto(0) do |j|
        lengths[i][j] = a[i] == b[j] ? lengths[i + 1][j + 1] + 1 : [ lengths[i + 1][j], lengths[i][j + 1] ].max
      end
    end

    ops = []
    i = j = 0
    while i < a.size && j < b.size
      if a[i] == b[j]
        ops << [ " ", a[i] ]
        i += 1
        j += 1
      elsif lengths[i + 1][j] >= lengths[i][j + 1]
        ops << [ "-", a[i] ]
        i += 1
      else
        ops << [ "+", b[j] ]
        j += 1
      end
    end
    ops.concat(a[i..].map { |line| [ "-", line ] }, b[j..].map { |line| [ "+", line ] })
  end

  def self.hunks(ops)
    changed = ops.each_index.reject { |index| ops[index][0] == " " }
    return [] if changed.empty?

    keep = changed.flat_map { |index| ((index - CONTEXT)..(index + CONTEXT)).to_a }.select { |index| index >= 0 && index < ops.size }.uniq.sort
    keep.slice_when { |prev, cur| cur != prev + 1 }.flat_map do |run|
      [ "@@" ] + run.map { |index| ops[index].join }
    end
  end

  private
    def load
      return if defined?(@files)

      @files = nil
      @error = nil
      return unless managed_app.git_configured?

      client = managed_app.git_client
      pairs = [ [ managed_app.config_path, managed_app.config_yaml ] ]
      pairs << [ managed_app.destination_config_path, managed_app.destination_config_yaml ] if managed_app.destination.present?
      @files = pairs.map { |path, stored| compare(path, stored, client.file_content(path, ref: ref)) }
    rescue GitProviders::Error => e
      @files = nil
      @error = e
    end

    def compare(path, stored, repo_text)
      if repo_text.nil?
        status = stored.blank? ? :same : :missing_in_repo
        return FileDiff.new(path:, status:, lines: [], repo_text: nil)
      end

      lines = self.class.unified(stored, repo_text)
      FileDiff.new(path:, status: lines.empty? ? :same : :changed, lines:, repo_text:)
    end
end
