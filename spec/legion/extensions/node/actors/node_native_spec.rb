# frozen_string_literal: true

require 'spec_helper'
require 'securerandom'
require 'timeout'
require 'legion/events'
require 'legion/runner'
require 'legion/extensions/node'
require 'legion/extensions/node/actors/node'
require 'legion/extensions/node/transport/exchanges/node'

RSpec.describe 'Node on the published host' do
  let(:extension) { Legion::Extensions::Node }
  let(:actor_class) { Legion::Extensions::Node::Actor::Node }

  it 'registers one literal native subscription for the existing Node runner' do
    Legion::Settings.with_overlay(extensions: { node: { enabled: true, runners: {} } }) do
      extension.build_runners
      extension.build_actors
      expect(extension.actors.fetch(:node)).to include(actor_class: actor_class, type: 'literal')
      expect(actor_class.superclass).to eq(Legion::Extensions::Actors::Subscription)
      expect(actor_class.instance_method(:prepare).super_method.source_location.first).to start_with(Gem.loaded_specs.fetch('legionio').full_gem_path)
      expect(extension.runners.fetch(:node).fetch(:class_methods)).to include(:message, :update_settings)
    end
  end

  context 'with the isolated CI RabbitMQ service' do
    before do
      skip 'native broker acceptance runs only on isolated CI' unless ENV['CI'] == 'true'

      @actors = []
      @settings = Legion::Settings.loader.settings
      @original_settings = @settings.slice(:client, :extensions, :data, :cache, :fleet)
      @settings[:client] = { name: "node-spec-#{SecureRandom.uuid}", hostname: 'initial-host', shutting_down: false }
      @settings[:extensions] = { node: { enabled: true, runners: {} } }
      @settings[:data] = { connected: false }
      @settings[:cache] = { connected: false }
      @settings[:fleet] = { poison_message_threshold: 2, transport: { retry_base_delay_seconds: 0, retry_max_delay_seconds: 0 } }
      @session = Bunny.new('amqp://guest:guest@127.0.0.1:5672', automatically_recover: true, network_recovery_interval: 0.05).start
      @publisher = @session.create_channel
      @publisher.confirm_select
      allow(Legion::Transport::Connection).to receive_messages(session: @session, channel: @publisher)
      @original_check_subtask = actor_class.check_subtask
      actor_class.check_subtask(false)
      @receipts = Queue.new
      allow(Legion::Extensions::Node::Runners::Node).to receive(:message).and_wrap_original do |original, *args, **kwargs|
        original.call(*args, **kwargs).tap { @receipts << kwargs }
      end
    end

    after do
      @actors&.reverse_each(&:cancel)
    ensure
      @session.close if @session&.open?
      actor_class.check_subtask(@original_check_subtask) unless @original_check_subtask.nil?
      if @original_settings
        %i[client extensions data cache fleet].each do |key|
          @original_settings.key?(key) ? @settings[key] = @original_settings[key] : @settings.delete(key)
        end
      end
    end

    def native_receiver
      actor_class.new.tap do |receiver|
        @actors << receiver
        receiver.prepare
        queue = receiver.instance_variable_get(:@queue)
        expect(receiver.instance_variable_get(:@consumer)).to be_a(Bunny::Consumer)
        acknowledgements = Queue.new
        allow(queue).to receive(:acknowledge).and_wrap_original do |original, *args|
          original.call(*args).tap { acknowledgements << true }
        end
        receiver.instance_variable_set(:@contract_acknowledgements, acknowledgements)
      end
    end

    def deliver_to_receiver(receiver:, label:, acknowledgements: 1)
      expect(receiver.instance_variable_get(:@queue).name).to eq("node.#{@settings[:client][:name]}")
      payload = Legion::JSON.dump({ function: 'message', args: { client: { hostname: label } } })
      source = Legion::Extensions::Node::Transport::Exchanges::Node.new(channel: @publisher)
      source.publish(payload, routing_key: receiver.instance_variable_get(:@queue).name,
                              content_type: 'application/json', headers: { 'contract' => label })
      expect(@publisher.wait_for_confirms).to be(true)
      receipt = Timeout.timeout(10) { @receipts.pop }
      acknowledgements.times { Timeout.timeout(10) { receiver.instance_variable_get(:@contract_acknowledgements).pop } }
      expect(receipt).to include(client: { hostname: label })
      expect(@settings[:client][:hostname]).to eq(label)
      payload
    end

    it 'retries original payloads, preserves peers, recovers natively, and retires the final queue' do
      failed = native_receiver
      allow(failed).to receive(:bind_receiver).and_wrap_original do |original, target|
        allow(target).to receive(:bind).and_call_original
        allow(target).to receive(:bind).with(anything, routing_key: 'node.crypt.#').and_return(false)
        original.call(target)
      end
      expect { failed.activate }.to raise_error(IOError, /binding not confirmed/)
      returned = Queue.new
      source = Legion::Extensions::Node::Transport::Exchanges::Node.new(channel: @publisher)
      source.on_return { |_info, _properties, payload| returned << payload }
      source.publish('unbound', routing_key: failed.instance_variable_get(:@queue).name, mandatory: true)
      expect(@publisher.wait_for_confirms).to be(true)
      expect(Timeout.timeout(10) { returned.pop }).to eq('unbound')

      first = native_receiver
      attempts = 0
      retried = Queue.new
      allow(first).to receive(:process_message).and_wrap_original do |original, payload, metadata, delivery|
        attempts += 1
        raise IOError, 'injected receiver decoding failure' if attempts == 1

        retried << [payload, metadata.headers]
        original.call(payload, metadata, delivery)
      end
      first.activate
      original_payload = deliver_to_receiver(receiver: first, label: 'retry', acknowledgements: 2)
      payload, headers = retried.pop
      expect(payload).to eq(original_payload)
      expect(headers).to include('contract' => 'retry', 'x-retry-count' => 1)
      expect(attempts).to eq(2)

      peer = native_receiver
      peer.activate
      first.cancel
      deliver_to_receiver(receiver: peer, label: 'surviving-peer')
      peer.cancel

      replacement = native_receiver
      replacement.activate
      deliver_to_receiver(receiver: replacement, label: 'replacement')
      recovered = Queue.new
      @session.after_recovery_completed { recovered << true }
      @session.transport.socket.shutdown
      Timeout.timeout(10) { recovered.pop }
      deliver_to_receiver(receiver: replacement, label: 'recovered')
      replacement.cancel
      expect(@receipts).to be_empty
      inspector = @session.create_channel
      expect { inspector.queue(replacement.instance_variable_get(:@queue).name, passive: true) }.to raise_error(Bunny::NotFound)
    end
  end
end
