# Hands a stored backup to the browser: object storage gets a short-lived signed link, a backup on
# the panel host's own disk is sent by the panel itself (after the same permission check).
module BackupDownload
  extend ActiveSupport::Concern

  LINK_TTL = 5.minutes

  private
    # Returns false when the file is gone, so the caller can say so.
    def send_backup(destination, key)
      storage = destination.storage
      if destination.local?
        send_file storage.path_for(key), filename: File.basename(key), type: "application/gzip", disposition: "attachment"
      else
        redirect_to storage.presigned_url(key, expires_in: LINK_TTL.to_i), allow_other_host: true
      end
      true
    rescue ObjectStorage::Error
      false
    end
end
