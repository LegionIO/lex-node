# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/node/actors/vault_token_request'

RSpec.describe Legion::Extensions::Node::Actor::VaultTokenRequest do
  it 'declares request_token through the Core runner function accessor' do
    instance = described_class.allocate
    expect(instance.use_runner?).to be(true)
    expect(instance.function).to eq('request_token')
  end
end
