require_relative '../spec_helper'
require 'oxidized/hook/sqlstatus'

SqlStatusSpecModel = Class.new
SqlStatusSpecNode = Struct.new(:name, :group, :model, :err_type, :err_reason, :last, :stats, :auth_index, :usernames) do
  def username
    usernames[auth_index || 0]
  end
end
SqlStatusSpecJob = Struct.new(:status, :start, :end, :time)

describe SqlStatus do
  before(:each) do
    @timezones = [Sequel.application_timezone, Sequel.database_timezone]
    Sequel.default_timezone = :utc
    SqlStatus.instance_variable_set(:@databases, {})
    Oxidized.asetus = Asetus.new
    Oxidized.config.hooks.sql.type = 'sqlstatus'
    Oxidized.config.hooks.sql.url = 'sqlite:/'
    @hook = SqlStatus.new
    @hook.cfg = Oxidized.config.hooks.sql
    @t0 = Time.utc(2026, 12, 1, 10, 0, 0)
  end

  after(:each) do
    Sequel.application_timezone, Sequel.database_timezone = @timezones
  end

  def node(name = 'sw1')
    SqlStatusSpecNode.new(name, 'hpe/aruba-6100', SqlStatusSpecModel.new, nil, nil, nil,
                          Oxidized::Node::Stats.new, nil, %w[admin backup])
  end

  def job(status, start)
    SqlStatusSpecJob.new(status, start, start + 5, 5.0)
  end

  def fire(event, **ctx)
    @hook.run_hook(Oxidized::HookManager::HookContext.new(event: event, **ctx))
  end

  def db
    @hook.send(:db)
  end

  def status_of(name)
    db[:oxidized_node_status].where(node: name).first
  end

  it 'requires url' do
    Oxidized.config.hooks.nourl.type = 'sqlstatus'
    _ { SqlStatus.new.cfg = Oxidized.config.hooks.nourl }.must_raise KeyError
  end

  it 'records a successful run and the node status' do
    n = node
    fire(:node_success, node: n, job: job(:success, @t0))

    r = db[:oxidized_runs].first
    _(r[:node]).must_equal 'sw1'
    _(r[:group]).must_equal 'hpe/aruba-6100'
    _(r[:model]).must_equal 'sqlstatusspecmodel'
    _(r[:status]).must_equal 'success'
    _(r[:err_type]).must_be_nil

    s = status_of('sw1')
    _(s[:last_status]).must_equal 'success'
    _(s[:last_success]).must_equal @t0 + 5
    _(s[:consecutive_failures]).must_equal 0
  end

  it 'counts consecutive failures and resets them on success' do
    n = node
    n.err_type = 'Net::SSH::AuthenticationFailed'
    n.err_reason = 'Authentication failed for user alma'
    fire(:node_fail, node: n, job: job(:no_connection, @t0))
    fire(:node_fail, node: n, job: job(:no_connection, @t0 + 60))

    s = status_of('sw1')
    _(s[:last_status]).must_equal 'no_connection'
    _(s[:consecutive_failures]).must_equal 2
    _(s[:err_type]).must_equal 'Net::SSH::AuthenticationFailed'
    _(s[:last_failure]).must_equal @t0 + 65

    fire(:node_success, node: n, job: job(:success, @t0 + 120))
    s = status_of('sw1')
    _(s[:consecutive_failures]).must_equal 0
    _(s[:err_type]).must_be_nil
    _(s[:last_failure]).must_equal @t0 + 65
    _(db[:oxidized_runs].count).must_equal 3
  end

  it 'records the credentials used' do
    n = node
    n.auth_index = 1
    fire(:node_success, node: n, job: job(:success, @t0))
    r = db[:oxidized_runs].first
    _(r[:auth_index]).must_equal 1
    _(r[:auth_username]).must_equal 'backup'
    _(status_of('sw1')[:auth_username]).must_equal 'backup'
  end

  it 'records the commit of a stored configuration' do
    n = node
    fire(:node_success, node: n, job: job(:success, @t0))
    fire(:post_store, node: n, commitref: 'abc123')

    _(db[:oxidized_runs].first[:commitref]).must_equal 'abc123'
    s = status_of('sw1')
    _(s[:last_commitref]).must_equal 'abc123'
    _(s[:last_change]).wont_be_nil
  end

  it 'shares the database between the instances created for each event' do
    other = SqlStatus.new
    other.cfg = Oxidized.config.hooks.sql
    n = node
    fire(:node_success, node: n, job: job(:success, @t0))
    other.run_hook(Oxidized::HookManager::HookContext.new(event: :post_store, node: n, commitref: 'def456'))

    _(db[:oxidized_runs].first[:commitref]).must_equal 'def456'
  end

  it 'restores the last run, statistics and error of nodes without a last run' do
    old = node
    old.err_type = 'Timeout::Error'
    old.err_reason = 'timeout'
    fire(:node_success, node: old, job: job(:success, @t0))
    fire(:node_fail, node: old, job: job(:timeout, @t0 + 60))

    fresh = node
    known = node('sw2')
    known.last = :already_set
    fire(:nodes_loaded, context: [fresh, known])

    _(fresh.last.status).must_equal :timeout
    _(fresh.last.start).must_equal @t0 + 60
    _(fresh.last.time).must_equal 5.0
    _(fresh.stats.get_counter(:success)).must_equal 1
    _(fresh.stats.get_counter(:timeout)).must_equal 1
    _(fresh.err_type).must_equal 'Timeout::Error'
    _(known.last).must_equal :already_set
  end

  it 'restores the time of the last configuration change' do
    n = node
    fire(:node_success, node: n, job: job(:success, @t0))
    fire(:post_store, node: n, commitref: 'abc123')

    fresh = node
    fire(:nodes_loaded, context: [fresh])
    _(fresh.stats.mtime).must_be_instance_of Time
  end

  it 'does not restore when restore is false' do
    fire(:node_success, node: node, job: job(:success, @t0))
    Oxidized.config.hooks.sql.restore = false
    @hook.cfg = Oxidized.config.hooks.sql

    fresh = node
    fire(:nodes_loaded, context: [fresh])
    _(fresh.last).must_be_nil
  end

  it 'purges the runs older than retention_days' do
    fire(:node_success, node: node, job: job(:success, Time.now.utc - (40 * 86_400)))
    fire(:node_success, node: node, job: job(:success, Time.now.utc - 86_400))
    Oxidized.config.hooks.sql.retention_days = 30
    @hook.cfg = Oxidized.config.hooks.sql

    fire(:nodes_done)
    _(db[:oxidized_runs].count).must_equal 1
    _(status_of('sw1')).wont_be_nil
  end
end
