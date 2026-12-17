module Oxidized
  require 'ipaddr'
  require 'oxidized/node'
  class NotSupported < OxidizedError; end
  class NodeNotFound < OxidizedError; end
  class ConfigNotFound < OxidizedError; end
  class VersionNotFound < OxidizedError; end
  class AmbiguousNode < OxidizedError; end
  class SourceLoadError < OxidizedError; end

  class Nodes < Array
    include SemanticLogger::Loggable

    attr_accessor :source, :jobs
    alias put unshift
    def load(node_want = nil)
      with_lock do
        new = []
        failed = 0
        @source = Oxidized.config.source.default
        Oxidized.mgr.add_source(@source) || raise(MethodNotFound, "cannot load node source '#{@source}', not found")
        logger.info "Loading nodes"
        begin
          nodes = Oxidized.mgr.source[@source].new.load node_want
        rescue StandardError => e
          msg = "Unable to load nodes from source '#{@source}'"
          # Without nodes there is nothing to work on, so fail on initial load
          raise SourceLoadError, "#{msg}: #{e.message} [#{e.class}]" if empty?

          logger.error "#{msg}, keeping the current #{size} nodes: #{e.message} [#{e.class}]"
          next
        end
        nodes.each do |node|
          # we want to load specific node(s), not all of them
          next unless node_want? node_want, node

          begin
            node_obj = Node.new node
            new.push node_obj
          rescue InvalidCredentials => e
            failed += 1
            logger.error "node #{node[:name]}: #{e.message}"
          # log the node name only: the node hash holds its credentials
          rescue ModelNotFound, MethodNotFound => e
            failed += 1
            logger.error "node %s raised %s with message '%s'" % [node[:name], e.class, e.message]
          rescue Resolv::ResolvError => e
            failed += 1
            logger.error "node %s is not resolvable, raised %s with message '%s'" % [node[:name], e.class, e.message]
          end
        end
        if node_want
          merge_nodes(new)
        elsif new.empty? && !empty?
          logger.error "The source returned no usable node, keeping the current list of #{size} nodes"
          next
        else
          size.zero? ? replace(new) : update_nodes(new)
        end
        if Oxidized.hooks
          Oxidized.hooks.nodes_loaded(nodes: self)
          # hooks may have restored the last run of the nodes
          sort_by! { |x| x.last.nil? ? Time.new(0) : x.last.end }
        end
        clean_obsolete_nodes(failed) if node_want.nil?
        logger.info "Loaded #{size} nodes"
      end
    end

    def node_want?(node_want, node)
      return true unless node_want

      node_want_ip = IPAddr.new(node_want) rescue false
      name_is_ip   = IPAddr.new(node[:name]) rescue false
      (name_is_ip && node_want_ip == node[:name]) ||
        (node[:ip] && node_want_ip == node[:ip]) ||
        node_want == node[:name]
    end

    def list
      with_lock do
        map { |e| e.serialize }
      end
    end

    # Runs the block under the lock of the node list (used by Extensions::API)
    def synchronize(...)
      with_lock(...)
    end

    # The same node name may exist in several groups, e.g. a device backed up
    # at two sites, so the group is needed to tell them apart.
    #
    # @param node [String] name or IP address of the node
    # @param group [String, nil, :any] group of the node, nil for the node
    #   without group, :any for any group
    # @return [Node]
    def find_node(node, group = :any)
      found = select_nodes(node, group)
      raise NodeNotFound, "unable to find '#{node}'" if found.empty?

      if found.size > 1
        full_names = found.map { |n| [n.group, n.name].compact.join('/') }.join(', ')
        raise AmbiguousNode, "'#{node}' matches several nodes (#{full_names}), specify the name and group"
      end

      found.first
    end

    # @deprecated Only for oxidized-web <= 0.19.0, use Extensions::API.node
    def show(node)
      with_lock do
        i = find_node_index node
        self[i].serialize
      end
    end

    # @deprecated Only for oxidized-web <= 0.19.0, use Extensions::API.stored_config
    def fetch(node_name, group)
      legacy_output_call(node_name, group) do |_node, api_group|
        Extensions::API.stored_config(node_name, group: api_group)
      rescue ConfigNotFound
        'node not found'
      end
    end

    # Moves the node into the head of the array. Without group, every node
    # with this name (e.g. in several groups) is moved. Running nodes are
    # skipped.
    #
    # @param node [String] name or IP address of the node
    # @param group [String, nil, :any] group of the node, nil for the node
    #   without group, :any for any group
    def next(node, opt = {}, group: :any)
      with_lock do
        found = select_nodes(node, group)
        raise NodeNotFound, "unable to find '#{node}'" if found.empty?

        found.reject(&:running?).reverse_each do |n|
          logger.info "Add node #{[n.group, n.name].compact.join('/')} to running jobs"
          delete_at(index { |e| e.equal? n })
          n.user = opt['user']
          n.email = opt['email']
          n.msg  = opt['msg']
          n.from = opt['from']
          # set last job to nil so that the node is picked for immediate update
          n.last = nil
          # set nexted to true so that the node will not be skipped with interval 0
          n.nexted = true
          put n
          jobs.increment if Oxidized.config.next_adds_job?
        end
      end
    end
    alias top next

    # @return [String] node from the head of the array
    def get
      with_lock do
        (self << shift).last
      end
    end

    # @param node node whose index number in Nodes to find
    # @return [Fixnum] index number of node in Nodes
    def find_node_index(node)
      find_index(node) || raise(NodeNotFound, "unable to find '#{node}'")
    end

    # @deprecated Only for oxidized-web <= 0.19.0, use Extensions::API.stored_versions
    def version(node_name, group)
      legacy_output_call(node_name, group) do |node, api_group|
        Extensions::API.stored_versions(node_name, group: api_group)
      rescue ConfigNotFound
        'node not found'
      rescue NotSupported
        raise unless legacy_file_output?(node)

        []
      end
    end

    # @deprecated Only for oxidized-web <= 0.19.0, use Extensions::API.stored_config_version
    def get_version(node_name, group, oid)
      legacy_output_call(node_name, group) do |node, api_group|
        Extensions::API.stored_config_version(node_name, oid, group: api_group)
      rescue VersionNotFound
        'version not found'
      rescue NotSupported
        raise unless legacy_file_output?(node)

        'not supported'
      end
    end

    # @deprecated Only for oxidized-web <= 0.19.0, use Extensions::API.stored_diff
    def get_diff(node_name, group, oid1, oid2)
      legacy_output_call(node_name, group) do |_node, api_group|
        Extensions::API.stored_diff(node_name, oid1, oid2, group: api_group)
      rescue VersionNotFound
        'no diffs'
      end
    end

    def find_index(node)
      index { |e| e.name == node } || index { |e| e.ip == node }
    end

    private

    def initialize(opts = {})
      super()
      node = opts.delete :node
      @mutex = Mutex.new # we compete for the nodes with webapi thread
      if (nodes = opts.delete(:nodes))
        replace nodes
      else
        load node
      end
    end

    def with_lock(...)
      @mutex.synchronize(...)
    end

    # @return [Nodes] list of nodes waiting (not running)
    def waiting
      Nodes.new nodes: select { |node| not node.running? }
    end

    # Replaces the nodes and copies last, stats, error and credentials position
    # from the old node with the same full name (group and name)
    #
    # @param [Array] nodes Array of nodes used to replace+update old
    def update_nodes(nodes)
      old = to_h { |node| [[node.group, node.name], node] }
      # load the Array "nodes" in self (the class Nodes inherits Array)
      replace(nodes)
      each do |node|
        next unless (old_node = old[[node.group, node.name]])

        copy_state(old_node, node)
      end
      sort_by! { |x| x.last.nil? ? Time.new(0) : x.last.end }
    end

    # replaces the nodes of the list that have the same full name (group and
    # name) as the given ones, adds the others, and keeps the rest of the list
    # (reload of single nodes)
    # @param [Array] nodes Array of nodes to update or add
    def merge_nodes(nodes)
      nodes.each do |node|
        if (i = index { |n| n.group == node.group && n.name == node.name })
          copy_state(self[i], node)
          self[i] = node
        else
          push node
        end
      end
      sort_by! { |x| x.last.nil? ? Time.new(0) : x.last.end }
    end

    # copies the state of the previous object of a node to its new object
    def copy_state(old, node)
      node.stats      = old.stats
      node.last       = old.last
      node.err_type   = old.err_type
      node.err_reason = old.err_reason
      node.retry      = old.retry
      node.running    = old.running
      node.nexted     = old.nexted
      node.user       = old.user
      node.email      = old.email
      node.msg        = old.msg
      node.from       = old.from
      # the position only means something with the same credentials list
      node.auth_index = old.auth_index if old.auth == node.auth
    end

    # Do not delete the configurations of nodes that are missing from the
    # list only because they could not be loaded this time (DNS failure, ...)
    def clean_obsolete_nodes(failed)
      if failed.positive?
        logger.warn "Not cleaning obsolete nodes: #{failed} node(s) could not be loaded"
        return
      end
      return if empty?

      Output.clean_obsolete_nodes(self)
    end

    # A node name may look like the IP address of another node, so the name
    # takes precedence
    def select_nodes(node, group)
      in_group = group == :any ? self : select { |n| n.group == group }
      by_name = in_group.select { |n| n.name == node }
      by_name.empty? ? in_group.select { |n| n.ip == node } : by_name
    end

    # oxidized-web <= 0.19.0 expects NodeNotFound for an unknown or ambiguous
    # node; the block maps the other exceptions of the API to the former
    # return values.
    #
    # The block calls Extensions::API, which uses the Nodes passed to
    # Extensions::API.attach, not self. Both are the same object, as
    # oxidized-web <= 0.19.0 receives the attached Nodes.
    def legacy_output_call(node_name, group)
      node = with_lock { legacy_find_node(node_name, group) }
      yield node, node.group
    rescue AmbiguousNode => e
      raise NodeNotFound, e.message
    end

    # oxidized-web <= 0.19.0 passes group nil both for the node without group
    # (e.g. configuration search) and for any group (URL without group)
    def legacy_find_node(node_name, group)
      group = :any if group.nil? && select_nodes(node_name, nil).empty?
      find_node(node_name, group)
    end

    # The output file used to implement version and get_version with these
    # return values, other outputs without them raised NotSupported
    def legacy_file_output?(node)
      node.output.name == 'Oxidized::Output::File'
    end
  end
end
