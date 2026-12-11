class IOSXR < Oxidized::Model
  using Refinements

  # IOS XR model #

  prompt /^(\r?[\w.@:\/-]+[#>]\s?)$/
  comment  '! '

  cmd :all do |cfg|
    cfg.gsub! /\r\n?/, "\n"
    cfg.cut_both
  end

  cmd :secret do |cfg|
    cfg.gsub! /^(snmp-server community).*/, '\\1 <configuration removed>'
    cfg.gsub! /secret (\d+) (\S+).*/, '<secret hidden>'
    # reversible type 7 values and encrypted passwords (BGP neighbors, key chains)
    cfg.gsub! /^(\s*(?:key|password)) 7 \S+/, '\\1 7 <secret hidden>'
    cfg.gsub! /(password encrypted) \S+/, '\\1 <secret hidden>'
    cfg
  end

  cmd 'show version' do |cfg|
    cfg.gsub! /^System\suptime.*\n?/, ''
    # classic IOS XR: "<hostname> uptime is ..."
    cfg.gsub! /^\S+ uptime is .*\n?/, ''
    comment cfg
  end

  cmd 'show inventory all' do |cfg|
    comment cfg
  end

  cmd 'show platform' do |cfg|
    comment cfg
  end

  cmd 'show running-config' do |cfg|
    cfg.gsub! /^Building\sconfiguration\.{3}\n?/, ''
    cfg.cut_head
  end

  cfg :telnet do
    username /^Username:/
    password /^\r?Password:/
  end

  cfg :telnet, :ssh do
    post_login 'terminal length 0'
    post_login 'terminal width 0'
    post_login 'terminal exec prompt no-timestamp'
    if vars :enable
      post_login do
        send "enable\n"
        send vars(:enable) + "\n"
      end
    end
    pre_logout 'exit'
  end
end
