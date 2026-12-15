module Oxidized
  module Output
    class Http < Output
      attr_reader :commitref

      def initialize
        super
        @cfg = Oxidized.config.output.http
      end

      def setup
        return unless @cfg.empty?

        Oxidized.asetus.user.output.http.user = 'Oxidized'
        Oxidized.asetus.user.output.http.password = 'secret'
        Oxidized.asetus.user.output.http.url = 'http://localhost/web-api/oxidized'
        Oxidized.asetus.save :user
        raise NoConfig, "no output http config, edit #{Oxidized::Config.configfile}"
      end

      require "net/http"
      require "uri"
      require "json"

      def store(node, outputs, opt = {}) # rubocop:disable Naming/PredicateMethod
        @commitref = nil
        uri = URI.parse @cfg.url
        http = Net::HTTP.new uri.host, uri.port

        # if uri scheme is https, enable ssl and set verify mode
        if uri.scheme == "https"
          http.use_ssl = true
          http.verify_mode = @cfg.ssl_verify? ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
        end

        # @cfg.headers is an Asetus::ConfigStruct, not a Hash
        headers = @cfg.headers? ? @cfg.headers._asetus_to_hash.transform_keys(&:to_s) : {}

        req = Net::HTTP::Post.new(uri.request_uri, headers.merge('Content-Type' => 'application/json'))
        req.basic_auth(@cfg.user, @cfg.password) if @cfg.user? && @cfg.password?

        req.body = generate_json(node, outputs, opt)
        begin
          response = http.request req
        rescue StandardError => e
          # an unreachable collector must not stop Oxidized
          logger.error "Configuration http backup for #{node} failed: #{e.class}: #{e.message}"
          return false
        end

        # store returns true only when the backup was accepted, as the worker
        # then reports an update and runs the post_store hooks
        if response.is_a?(Net::HTTPSuccess)
          logger.info "Configuration http backup complete for #{node}"
          true
        else
          logger.error "Configuration http backup for #{node} failed, status #{response.code}: #{response.body}"
          false
        end
      end

      private

      def generate_json(node, outputs, opt)
        JSON.pretty_generate(
          'msg'    => opt[:msg],
          'user'   => opt[:user],
          'email'  => opt[:email],
          'group'  => opt[:group],
          'node'   => node,
          'config' => outputs.to_cfg.force_encoding(Encoding::UTF_8).scrub
          # actually we need to also iterate outputs, for other types like in gitlab.
          # But most people don't use 'type' functionality.
        )
      end
    end
  end
end
