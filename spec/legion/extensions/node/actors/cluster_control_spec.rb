# frozen_string_literal: true

require 'spec_helper'

unless defined?(Legion::Extensions::Node::Runners::Node)
  module Legion
    module Extensions
      module Node
        module Runners
          module Node
          end
        end
      end
    end
  end
end

require 'legion/extensions/node/transport/queues/cluster_control'

require 'legion/extensions/node/actors/cluster_control'

RSpec.describe Legion::Extensions::Node::Actor::ClusterControl do
  subject(:instance) { described_class.allocate }

  def call(method_name)
    described_class.instance_method(method_name).bind_call(instance)
  end

  describe '#runner_class' do
    it 'returns Legion::Extensions::Node::Runners::Node' do
      expect(call(:runner_class)).to eq(Legion::Extensions::Node::Runners::Node)
    end
  end

  describe '#queue_class' do
    it 'returns Legion::Extensions::Node::Transport::Queues::ClusterControl' do
      expect(call(:queue_class)).to eq(Legion::Extensions::Node::Transport::Queues::ClusterControl)
    end
  end

  describe '#disabled?' do
    it 'returns false' do
      expect(call(:disabled?)).to be false
    end
  end

  describe '#use_runner?' do
    it 'returns true' do
      expect(call(:use_runner?)).to be true
    end
  end

  describe '#check_subtask?' do
    it 'returns false' do
      expect(call(:check_subtask?)).to be false
    end
  end

  describe '#generate_task?' do
    it 'returns false' do
      expect(call(:generate_task?)).to be false
    end
  end

  describe '#process_message' do
    let(:payload) { { function: 'update_settings', settings: { beat_interval: 30 } } }
    let(:wire_message) { Legion::JSON.dump(payload) }
    let(:metadata) do
      double('metadata', content_encoding: nil, content_type: 'application/json', headers: {},
                         message_id: 'control-message', correlation_id: 'control-correlation')
    end
    let(:delivery_info) { { routing_key: 'settings' } }

    it 'verifies decoded wire data and preserves native subscription metadata' do
      expect(Legion::Extensions::Node::ControlAuth).to receive(:verify!).with(payload).and_return(payload)
      result = instance.process_message(wire_message, metadata, delivery_info)
      expect(result).to include(payload)
      expect(result).to include(routing_key: 'settings', message_id: 'control-message', correlation_id: 'control-correlation')
    end

    it 'rejects unauthorized wire data before native dispatch' do
      allow(Legion::Extensions::Node::ControlAuth).to receive(:verify!)
        .with(payload).and_raise(Legion::Extensions::Node::ControlAuth::UnauthorizedControlMessage, 'missing signature')
      expect(metadata).not_to receive(:content_encoding)
      expect { instance.process_message(wire_message, metadata, delivery_info) }
        .to raise_error(Legion::Extensions::Node::ControlAuth::UnauthorizedControlMessage)
    end
  end
end
