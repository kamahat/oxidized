begin
  require 'sequel'
rescue LoadError
  raise Oxidized::OxidizedError, 'sequel not found: sudo gem install sequel'
end

# Stores the outcome of every node run in an SQL database (PostgreSQL, SQLite,
# ... through Sequel) and restores the last run and statistics of the nodes
# when Oxidized starts, so that they survive a restart.
class SqlStatus < Oxidized::Hook
  RUNS_TABLE   = :oxidized_runs
  STATUS_TABLE = :oxidized_node_status
  DEFAULT_RETENTION_DAYS = 730
  ERR_REASON_MAX = 500

  # HookManager creates one instance per subscribed event: they share the connection
  @databases = {}
  @lock = Mutex.new
  class << self
    def database(cfg)
      @lock.synchronize do
        @databases[cfg.url] ||= Sequel.connect(cfg.url).tap do |database|
          yield database
        end
      end
    end
  end

  def validate_cfg!
    raise KeyError, 'hook.url is required' unless cfg.has_key?('url')
  end

  def run_hook(ctx)
    case ctx.event
    when :node_success, :node_fail then record_run(ctx.node, ctx.job)
    when :post_store               then record_store(ctx.node, ctx.commitref)
    when :nodes_loaded             then restore(ctx.context)
    when :nodes_done               then purge
    end
  end

  private

  def db
    @db ||= self.class.database(cfg) do |database|
      create_tables(database) unless cfg.has_key?('create_tables') && cfg.create_tables == false
    end
  end

  def runs
    db[table(RUNS_TABLE)]
  end

  def statuses
    db[table(STATUS_TABLE)]
  end

  def table(name)
    cfg.has_key?('schema') ? Sequel[cfg.schema.to_sym][name] : name
  end

  def create_tables(database)
    database.create_table?(table(RUNS_TABLE)) do
      primary_key :id
      String :node, null: false
      String :group
      String :model
      String :status, null: false
      String :err_type
      String :err_reason
      Integer :auth_index
      String :auth_username
      String :commitref
      Time :start
      Time :end
      Float :duration
      index %i[node start]
      index :start
    end
    database.create_table?(table(STATUS_TABLE)) do
      String :node, primary_key: true
      String :group
      String :model
      String :last_status
      Time :last_start
      Time :last_end
      Float :last_duration
      Time :last_success
      Time :last_failure
      Time :last_change
      String :last_commitref
      Integer :consecutive_failures, default: 0, null: false
      String :err_type
      String :err_reason
      Integer :auth_index
      String :auth_username
      Time :updated_at
    end
  end

  def record_run(node, job)
    return unless node && job

    success = job.status == :success
    run = {
      node:          node.name,
      group:         node.group,
      model:         node.model.class.name.to_s.downcase,
      status:        job.status.to_s,
      err_type:      success ? nil : node.err_type,
      err_reason:    success ? nil : node.err_reason.to_s[0, ERR_REASON_MAX],
      auth_index:    auth_index(node),
      auth_username: auth_username(node),
      start:         job.start,
      end:           job.end,
      duration:      job.time
    }
    db.transaction do
      runs.insert(run)
      upsert_status(run, success)
    end
  end

  def upsert_status(run, success)
    row = {
      node:          run[:node],
      group:         run[:group],
      model:         run[:model],
      last_status:   run[:status],
      last_start:    run[:start],
      last_end:      run[:end],
      last_duration: run[:duration],
      err_type:      run[:err_type],
      err_reason:    run[:err_reason],
      auth_index:    run[:auth_index],
      auth_username: run[:auth_username],
      updated_at:    Time.now.utc
    }
    row[success ? :last_success : :last_failure] = run[:end]
    current = statuses.where(node: run[:node]).first
    if current
      row[:consecutive_failures] = success ? 0 : current[:consecutive_failures].to_i + 1
      statuses.where(node: run[:node]).update(row.except(:node))
    else
      statuses.insert(row.merge(consecutive_failures: success ? 0 : 1))
    end
  end

  def record_store(node, commitref)
    return unless node

    statuses.where(node: node.name).update(last_change: Time.now.utc, last_commitref: commitref)
    # post_store follows the node_success of the same run
    last_run = runs.where(node: node.name).max(:id)
    runs.where(id: last_run).update(commitref: commitref) if last_run && commitref
  end

  def restore(nodes)
    return if nodes.nil? || (cfg.has_key?('restore') && cfg.restore == false)

    todo = nodes.select { |n| n.last.nil? }
    return if todo.empty?

    names = todo.map(&:name)
    status_by_node = statuses.where(node: names).to_hash(:node)
    history = recent_runs(names)
    todo.each { |node| restore_node(node, status_by_node[node.name], history[node.name] || []) }
    logger.info "Restored the status of #{status_by_node.size} node(s) from the database"
  end

  def restore_node(node, status, history)
    history.reverse_each { |r| node.stats.add(job_struct(r[:start], r[:end], r[:status], r[:duration])) }
    return unless status

    node.last = job_struct(status[:last_start], status[:last_end], status[:last_status], status[:last_duration])
    node.stats.update_mtime(status[:last_change]) if status[:last_change]
    return if status[:last_status] == 'success'

    node.err_type = status[:err_type]
    node.err_reason = status[:err_reason]
  end

  # Last runs of each node, most recent first, at most stats.history_size each
  def recent_runs(names)
    limit = Oxidized.config.stats.history_size? || Oxidized::Node::Stats::MAX_STAT
    ranked = runs.where(node: names).select_append do
      row_number.function.over(partition: :node, order: Sequel.desc(:start)).as(:rn)
    end
    ranked.from_self.where { rn <= limit }.order(:node, Sequel.desc(:start)).all.group_by { |r| r[:node] }
  end

  def job_struct(start, finish, status, duration)
    Oxidized::Node::JobStruct.new(start, finish, status.to_s.to_sym, duration)
  end

  def purge
    days = cfg.has_key?('retention_days') ? cfg.retention_days.to_i : DEFAULT_RETENTION_DAYS
    return unless days.positive?

    deleted = runs.where { start < Time.now.utc - (days * 86_400) }.delete
    logger.debug "Purged #{deleted} run(s) older than #{days} days" if deleted.positive?
  end

  # Position and user of the credentials used, when the input reports them
  def auth_index(node)
    node.respond_to?(:auth_index) ? node.auth_index : nil
  end

  def auth_username(node)
    index = auth_index(node)
    credentials = node.respond_to?(:auth) && node.auth.is_a?(Hash) ? node.auth[:credentials] : nil
    index && credentials ? credentials.dig(index, 0) : nil
  end
end
