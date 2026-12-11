require_relative 'spec_helper'

describe Oxidized::Nodes do
  before(:each) do
    Resolv.any_instance.stubs(:getaddress)
    Oxidized.asetus = Asetus.new

    opts = {
      input:    'ssh',
      output:   'git',
      model:    'junos',
      username: 'alma',
      password: 'armud',
      prompt:   'test_prompt'
    }

    Oxidized::Node.any_instance.stubs(:resolve_repo)
    Oxidized::Node.any_instance.stubs(:resolve_output)
    @nodes_org = %w[ltt-pe1.hel kes2-rr1.tku tor-peer1.oul
                    hal-p2.tre sav-gr1-sw1.kuo psl-sec-pe1.hel].map { |e| Oxidized::Node.new(opts.merge(name: e)) }
    @node = @nodes_org.delete_at(0)
    @nodes = Oxidized::Nodes.new(nodes: @nodes_org.dup)
  end

  describe '#node_want?' do
    it 'wants every node when node_want is nil' do
      _(@nodes.node_want?(nil, { name: 'router1' })).must_equal true
    end

    it 'matches the node name' do
      _(@nodes.node_want?('router1', { name: 'router1' })).must_equal true
      _(@nodes.node_want?('router2', { name: 'router1' })).must_equal false
    end

    it 'does not match partial node names' do
      _(@nodes.node_want?('router10', { name: 'router1' })).must_equal false
      _(@nodes.node_want?('router1', { name: 'router10' })).must_equal false
      _(@nodes.node_want?('router1.example.com', { name: 'router1' })).must_equal false
    end

    it 'does not interpret the node name as a regexp' do
      _(@nodes.node_want?('router1', { name: 'r.uter1' })).must_equal false
    end

    it 'matches an IP address used as node name' do
      _(@nodes.node_want?('10.0.0.1', { name: '10.0.0.1' })).must_equal true
      _(@nodes.node_want?('10.0.0.10', { name: '10.0.0.1' })).must_equal false
    end

    it 'matches the IP address of the node' do
      node = { name: 'router1', ip: '10.0.0.1' }
      _(@nodes.node_want?('10.0.0.1', node)).must_equal true
      _(@nodes.node_want?('10.0.0.2', node)).must_equal false
    end
  end

  describe '#put' do
    it 'adds node to top of queue' do
      @nodes.put @node
      _(@nodes).must_equal [@node] + @nodes_org
    end
  end

  describe '#get' do
    it 'returns node from top of queue' do
      _(@nodes.get).must_equal @nodes_org.first
    end
    it 'moves node from top to bottom' do
      @nodes.get
      _(@nodes.last).must_equal @nodes_org.first
    end
    it 'does not change node count' do
      before = @nodes.size
      @nodes.get
      _(before).must_equal @nodes.size
    end
  end

  describe '#next' do
    before(:each) do
      Oxidized::Nodes.logger.expects(:info)
                     .with('Add node sav-gr1-sw1.kuo to running jobs')
    end
    it 'moves node to top of queue' do
      node = @nodes[3]
      @nodes.next node.name
      _(@nodes.first).must_equal node
    end
    it 'does not change node count' do
      before = @nodes.size
      @nodes.next @nodes[3].name
      _(before).must_equal @nodes.size
    end
  end

  describe '#load' do
    before do
      # built before Oxidized.mgr is stubbed: Node.new loads the model through it
      @fresh = Oxidized::Node.new(name: 'kes2-rr1.tku', input: 'ssh', output: 'git', model: 'junos',
                                  username: 'alma', password: 'armud', prompt: 'test_prompt')
      @source = mock('source')
      source_class = mock('source class')
      source_class.stubs(:new).returns(@source)
      mgr = mock('manager')
      mgr.stubs(:add_source).returns(true)
      mgr.stubs(:source).returns(Hash.new(source_class))
      Oxidized.stubs(:mgr).returns(mgr)
      Oxidized::Nodes.logger.stubs(:info)
    end

    it 'keeps the other nodes when it reloads a single node' do
      @source.stubs(:load).returns([{ name: 'kes2-rr1.tku' }])
      Oxidized::Node.stubs(:new).returns(@fresh)
      Oxidized::Output.expects(:clean_obsolete_nodes).never
      old = @nodes.find { |n| n.name == 'kes2-rr1.tku' }

      @nodes.load('kes2-rr1.tku')

      _(@nodes.size).must_equal @nodes_org.size
      node = @nodes.find { |n| n.name == 'kes2-rr1.tku' }
      _(node).must_be_same_as @fresh
      _(node.stats).must_be_same_as old.stats
    end

    it 'keeps the current list when the source returns no node' do
      @source.stubs(:load).returns([])
      Oxidized::Nodes.logger.expects(:error)
      Oxidized::Output.expects(:clean_obsolete_nodes).never

      @nodes.load

      _(@nodes.size).must_equal @nodes_org.size
    end

    it 'does not clean obsolete nodes when a node failed to load' do
      @source.stubs(:load).returns([{ name: 'kes2-rr1.tku', password: 'armud' }, { name: 'new.node' }])
      Oxidized::Node.stubs(:new).returns(@fresh).then.raises(Oxidized::ModelNotFound, 'not found')
      Oxidized::Nodes.logger.expects(:error).with { |msg| msg.include?('new.node') && !msg.include?('armud') }
      Oxidized::Nodes.logger.expects(:warn)
      Oxidized::Output.expects(:clean_obsolete_nodes).never

      @nodes.load

      _(@nodes.map(&:name)).must_equal ['kes2-rr1.tku']
    end

    it 'cleans obsolete nodes after a complete load' do
      @source.stubs(:load).returns([{ name: 'kes2-rr1.tku' }])
      Oxidized::Node.stubs(:new).returns(@fresh)
      Oxidized::Output.expects(:clean_obsolete_nodes).once

      @nodes.load
    end
  end

  describe 'Oxidized::Node::Stats' do
    it 'keeps history_size entries per status' do
      job = Struct.new(:start, :end, :time, :status).new(Time.now.utc, Time.now.utc, 1, :fail)
      stats = Oxidized::Node::Stats.new
      12.times { stats.add job }
      _(stats.get(:fail).size).must_equal Oxidized::Node::Stats::MAX_STAT
    end
  end
end
