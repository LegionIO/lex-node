# frozen_string_literal: true

# The integration example below runs in a clean Ruby process so it can load the
# real LegionIO actor/runner boundary without the lightweight actor doubles used
# by the unit specs in this extension.
require 'open3'
require 'rbconfig'

require 'spec_helper'
require 'legion/extensions/node/actors/vault_token_request'

RSpec.describe Legion::Extensions::Node::Actor::VaultTokenRequest do
  it 'declares request_token through the Core runner function accessor' do
    instance = described_class.allocate
    expect(instance.use_runner?).to be(true)
    expect(instance.function).to eq('request_token')
  end

  it 'dispatches through the real Core runner and requests a vault token' do
    script = <<~'RUBY'
      require 'legion/logging'
      require 'legion/events'
      require 'legion/context'
      require 'legion/settings'
      require 'legion/extensions/helpers/lex'
      require 'legion/extensions/actors/once'
      require 'legion/runner'
      require 'legion/extensions/node'
      require 'legion/extensions/node/runners/vault'
      require 'legion/extensions/node/actors/vault_token_request'

      Legion::Settings[:client] ||= {}
      Legion::Settings[:client][:name] = 'test-agent'
      $token_requested = 0

      Legion::Extensions::Node::Runners::Vault.define_singleton_method(:request_token) do |**_|
        $token_requested += 1
        {}
      end

      actor = Legion::Extensions::Node::Actor::VaultTokenRequest.allocate
      actor.runner

      puts "TOKEN_REQUESTED=#{$token_requested}"
    RUBY

    stdout, stderr, status = Open3.capture3(
      RbConfig.ruby,
      '-Ilib',
      '-rbundler/setup',
      stdin_data: script
    )

    expect(status).to be_success, stderr
    expect(stdout).to include('TOKEN_REQUESTED=1')
  end
end
