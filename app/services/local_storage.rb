require "fileutils"

# The same interface as ObjectStorage for a destination that is a directory on the panel host.
# Keys come from the panel (app/accessory names and timestamps), but every one is still resolved
# under the destination's directory and refused if it would land outside it.
# Errors are raised as ObjectStorage::Error so the runners and the check treat both alike.
class LocalStorage
  def initialize(destination)
    @destination = destination
  end

  def put(key, io, size:, sha256: nil, content_type: nil)
    write(key, size:) { |file| IO.copy_stream(io, file) }
  end

  def put_string(key, string)
    write(key) { |file| file.write(string) }
  end

  def delete(key)
    FileUtils.rm_f(resolve(key))
  rescue SystemCallError => e
    raise ObjectStorage::Error, e.message
  end

  def check!
    key = destination.key_for(".kamal-panel-check")
    put_string(key, "ok")
    delete(key)
  end

  # The file for a stored key, for sending it as a download. Raises when it's gone.
  def path_for(key)
    path = resolve(key)
    raise ObjectStorage::Error, "#{path} does not exist" unless File.file?(path)

    path
  end

  private
    attr_reader :destination

    def root = File.absolute_path(destination.directory.to_s)

    def resolve(key)
      path = File.absolute_path(key.to_s, root)
      raise ObjectStorage::Error, "#{key} is outside #{root}" unless path.start_with?("#{root.chomp('/')}/")

      path
    end

    # Written to a temp file next to the target and renamed, so a half-written backup never sits
    # under the final name.
    def write(key, size: nil)
      path = resolve(key)
      FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
      temp = "#{path}.part-#{SecureRandom.hex(4)}"
      File.open(temp, "wb", 0o600) { |file| yield file }
      raise ObjectStorage::Error, "wrote #{File.size(temp)} bytes, expected #{size}" if size && File.size(temp) != size

      File.rename(temp, path)
    rescue SystemCallError, IOError, ObjectStorage::Error => e
      FileUtils.rm_f(temp) if temp
      raise e.is_a?(ObjectStorage::Error) ? e : ObjectStorage::Error.new(e.message)
    end
end
