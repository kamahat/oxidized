# Backward compatibility shim for deprecated model `supermicro`.
# Migrate your source from `supermicro` to `edgecos`.

require_relative 'edgecos'

Supermicro = EdgeCOS

# logger is not defined at the top level: a NameError here stopped the loading of every node
Oxidized.logger.warn "Using deprecated model supermicro, use edgecos instead."

# Deprecated
