# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

transport = File.expand_path('.ci-dependencies/legion-transport', __dir__)
gem 'legion-transport', path: transport if ENV['GITHUB_EVENT_NAME'] == 'pull_request' && File.directory?(transport)

group :test do
  gem 'rake'
  gem 'rspec'
  gem 'rspec_junit_formatter'
  gem 'rubocop'
  gem 'rubocop-legion', '~> 0.1', require: false
  gem 'simplecov'
end
