source 'https://rubygems.org'
gemspec

# Used by the unit tests of hook/sqlstatus. sqlite3 2.x does not build on Ruby 3.0
gem 'sqlite3', RUBY_VERSION < '3.1' ? '~> 1.7' : '>= 1.7', group: :development
