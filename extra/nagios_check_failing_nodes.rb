#!/usr/bin/env ruby

## contrib via https://github.com/ytti/oxidized/issues/67

require 'open-uri'
require 'json'

critical = false
pending = false
critical_nodes = []
pending_nodes = []
found = false

json = JSON.parse(URI("http://localhost:8888/nodes.json").open(&:read))
json.each do |node|
  next if !ARGV.empty? && (ARGV[0] != node['name'])

  found = true

  if node['last'].nil?
    pending_nodes << node['name']
    pending = true
  elsif node['last']['status'] != 'success'
    critical_nodes << node['name']
    critical = true
  end
end

if !ARGV.empty? && !found
  # a renamed or removed node must not be reported as backed up
  puts '[UNKNOWN] Node ' + ARGV[0] + ' not found in Oxidized'
  exit 3
elsif critical
  puts '[CRIT] Unable to backup: ' + critical_nodes.join(',')
  exit 2
elsif pending
  puts '[WARN] Pending backup: ' + pending_nodes.join(',')
  exit 1
else
  if ARGV.empty?
    puts '[OK] Backup of all nodes completed successfully.'
  else
    puts '[OK] Backup of node ' + ARGV[0] + ' completed successfully.'
  end
  exit 0
end
