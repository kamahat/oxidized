module Oxidized
  class Input
    module CLI
      attr_reader :node

      def initialize
        @post_login = []
        @pre_logout = []
        @username, @password, @exec = nil
      end

      def get
        connect_cli
        d = node.model.get
        disconnect
        d
      rescue StandardError
        # close the session whatever failed (prompt, timeout, model error),
        # devices with few vty lines would otherwise run out of them
        begin
          disconnect
        rescue StandardError => e
          logger.debug "#{node.name}: error while disconnecting: #{e.class}: #{e.message}"
        end
        raise
      end

      def connect_cli
        logger.debug "Running post_login commands at #{node.name}"
        @post_login.each do |command, block|
          logger.debug "Running post_login command: #{command.inspect}, " \
                       "block: #{block.inspect} at #{node.name}"
          block ? block.call : (cmd command)
        end
      end

      def disconnect_cli
        logger.debug "Running pre_logout commands at #{node.name}"
        @pre_logout.each { |command, block| block ? block.call : (cmd command, nil) }
      end

      def post_login(cmd = nil, &block)
        return if @exec

        @post_login << [cmd, block]
      end

      def pre_logout(cmd = nil, &block)
        return if @exec

        @pre_logout << [cmd, block]
      end

      def username(regex = /^(Username|login)/)
        @username || (@username = regex)
      end

      def password(regex = /^Password/)
        @password || (@password = regex)
      end

      def newline(newline_str = "\n")
        @newline || (@newline = newline_str)
      end

      def login
        match_re = [@node.prompt]
        match_re << @username if @username
        match_re << @password if @password
        until (match = expect(match_re)) == @node.prompt
          send_credential(:username) if match == @username
          send_credential(:password) if match == @password
          match_re.delete match
        end
      end

      private

      def send_credential(type)
        credential = @node.public_send(type)
        unless credential.is_a?(String)
          logger.error "Missing #{type} for CLI login at #{@node.name}"
          raise ArgumentError, "missing #{type} for CLI login"
        end

        @hide_cmd_in_log = true
        cmd credential, nil
      ensure
        @hide_cmd_in_log = false
      end

      # the command as it may be logged: never a credential
      def cmd_for_log(command)
        @hide_cmd_in_log ? '<credential hidden>' : command.dump
      end
    end
  end
end
