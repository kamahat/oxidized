class Nodegrid < Oxidized::Model
  using Refinements

  # ZPE Nodegrid (Tested with Nodegrid Gate/Bold/NSR)
  # https://www.zpesystems.com/products/

  prompt /(?<!@)\[(.*?\s\/)\]#/
  comment '# '

  cmd 'show system/about/' do |cfg|
    comment cfg # Show System, Model, Software Version
  end

  cmd 'show settings/license/' do |cfg|
    comment cfg # Show License information
  end

  # Print all system config including keys to be importable via import_settings function;
  # with remove_secret, the passwords stay encrypted
  cmd 'export_settings settings/ --plain-password', if: -> { !vars(:remove_secret) } do |cfg|
    cfg
  end

  cmd 'export_settings settings/', if: -> { vars(:remove_secret) } do |cfg|
    cfg
  end

  cfg :ssh do
    pre_logout 'exit'
  end
end
