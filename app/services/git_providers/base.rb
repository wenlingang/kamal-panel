require "base64"
require "json"

module GitProviders
  # Shared plumbing: authenticated JSON GETs with the panel's timeout, one error type, and a short
  # cache. Subclasses only know their provider's paths and payload shapes.
  #
  # Interface (every provider): current_user, default_branch, commits(branch:, limit:), tags(limit:),
  # commit(sha), commit_for_tag(tag), ci_status(sha), compare(from, to), file_content(path, ref:)
  # (the file's text at that ref, nil when the file isn't there), change_requests(commits), and
  # the URL builders commit_url / tag_url / compare_url, which never touch the network (deploy
  # history and the overview render links from them).
  class Base
    # Long enough to absorb a page reload or a tab switch, short enough that a pipeline finishing
    # shows up within a minute.
    CACHE_TTL = 60.seconds

    # The token is decrypted here, on the caller's thread: provider calls may run on worker
    # threads (OutboundHttp.parallel_map).
    def initialize(connection, repository)
      @connection = connection
      @repository = repository
      @token = connection.token
    end

    attr_reader :connection, :repository

    def commit_for_tag(tag) = tag.commit || commit(tag.sha)

    # The pull / merge requests these commits bring in, newest first, each once. Read from the
    # merge or squash commit messages the platform writes by default, so a request merged by
    # rebase, or a squash whose message was rewritten, isn't listed (the commits still are).
    def change_requests(commits)
      commits.filter_map { |commit| change_request_in(commit) }.uniq(&:number)
    end

    # Writing a deploy's result back (GitConnection#write_deployments): providers that can
    # implement create_deployment(sha:, ref:, environment:, success:, log_url:), which records a
    # finished deployment and returns the page to see it on.
    def supports_deployments? = respond_to?(:create_deployment)

    private
      attr_reader :token

      def repo_web_url = "#{connection.web_url}/#{repository}"

      def segment(value) = ERB::Util.url_encode(value.to_s)

      # [number, title] when the message is one the platform writes on merge, else nil.
      def change_request_reference(_message) = nil

      def change_request_in(commit)
        number, title = change_request_reference(commit.message.to_s)
        return nil unless number

        ChangeRequest.new(number: number.to_i, title: title.to_s.strip.presence || commit.title,
                          web_url: change_request_url(number.to_i))
      end

      # The first non-empty line after the subject: where GitHub and GitLab put the request's
      # title in a merge commit.
      def body_title(message) = message.lines.drop(1).map(&:strip).find(&:present?)

      # The token's own id is not in the key: rotating it bumps updated_at, which is.
      def cached(*parts, expires_in: CACHE_TTL, &)
        key = [ "git", connection.id, connection.updated_at.to_i, repository, *parts ].join("/")
        Rails.cache.fetch(key, expires_in:, &)
      end

      def post_json(path, body)
        response = OutboundHttp.request(:post, "#{connection.api_url}#{path}", body: body.compact.to_json,
                                        headers: auth_headers.merge("Accept" => accept_header, "Content-Type" => "application/json"),
                                        ca_certificate: connection.ca_certificate)
        handle(response)
      rescue OutboundHttp::TlsError => e
        raise Error.new(:tls, detail: e.message)
      rescue OutboundHttp::Error => e
        raise Error.new(:unreachable, detail: e.message)
      end

      def get_json(path, params = {})
        url = "#{connection.api_url}#{path}"
        url += "?#{params.compact.to_query}" if params.compact.any?

        response = OutboundHttp.request(:get, url, headers: auth_headers.merge("Accept" => accept_header),
                                                   ca_certificate: connection.ca_certificate)
        handle(response)
      rescue OutboundHttp::TlsError => e
        raise Error.new(:tls, detail: e.message)
      rescue OutboundHttp::Error => e
        raise Error.new(:unreachable, detail: e.message)
      end

      def handle(response)
        status = response.code.to_i
        case status
        when 200..299
          JSON.parse(response.body.to_s)
        when 401
          raise Error.new(:unauthorized)
        when 403, 429
          raise Error.new(rate_limited?(response, status) ? :rate_limited : :forbidden)
        when 404
          raise Error.new(:not_found, repository: repository.to_s)
        else
          raise Error.new(:http_status, status: status)
        end
      rescue JSON::ParserError
        raise Error.new(:bad_response)
      end

      def rate_limited?(response, status)
        status == 429 || response["x-ratelimit-remaining"] == "0" || response["ratelimit-remaining"] == "0"
      end

      def accept_header = "application/json"

      # Contents payloads carry the file base64-encoded (line-wrapped on some providers).
      def decoded_content(data)
        return nil unless data.is_a?(Hash) && data["content"].is_a?(String)

        Base64.decode64(data["content"]).force_encoding(Encoding::UTF_8)
      end

      # A missing file is an answer, not an outage: nil, cached like any other answer.
      def unless_missing
        yield
      rescue Error => e
        raise unless e.key == :not_found

        nil
      end

      def parse_time(value)
        Time.iso8601(value.to_s)
      rescue ArgumentError
        nil
      end
  end
end
