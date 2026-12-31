# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/node/actors/node'

RSpec.describe Legion::Extensions::Node::Actor::Node do
  subject(:actor) { described_class.new }

  let(:session) { double('session', open?: true) }
  let(:channel) { double('receiver', connection: session, open?: true, active: true, close: true, prefetch: true) }
  let(:queue_class) { Legion::Extensions::Node::Transport::Queues::Node }

  around do |example|
    Legion::Settings.with_overlay(client: { name: 'worker.example.17', shutting_down: false },
                                  extensions: { node: { enabled: true } }, data: { connected: false },
                                  cache: { connected: false }) { example.run }
  end

  it 'avoids broker declaration even on hosts that eagerly create the handle' do
    publisher = double('publisher', register_queue: nil, connection: session, open?: true)
    expect(publisher).not_to receive(:queue_declare)
    expect(Legion::Transport::Connection).not_to receive(:with_binding_channel)
    handle = actor.queue.new(channel: publisher, no_declare: false)
    expect(handle.name).to eq('node.worker.example.17')
    expect(handle.queue_options).to include(exclusive: true, durable: false, auto_delete: true, arguments: { 'x-queue-type': 'classic' })
  end

  it 'does not prepare or activate a local or retired receiver' do
    local = described_class.new(local_registration: true)
    expect(local).not_to receive(:create_dedicated_channel)
    expect(actor).not_to receive(:create_dedicated_channel)
    local.prepare
    local.activate
    actor.cancel
    actor.prepare
    actor.activate
  end

  context 'with a prepared host subscription' do
    let(:owner) { double('binding owner', connection: session, open?: true) }
    let(:queue) { actor.queue.allocate }
    let(:target) { queue_class.allocate }
    let(:consumer) { double('prepared consumer', cancel: true, consumer_tag: 'test') }
    let(:source) { double('source', instance_cache: Legion::Transport::Exchange.instance_cache) }
    let(:exchange) { double('exchange', passive?: false) }
    let(:runner) { Module.new }
    let(:extension) { double('extension', remote_invocable?: true) }
    let(:keys) { [] }

    before do
      allow(actor).to receive_messages(create_dedicated_channel: channel, default_exchange: source, enabled?: true, actor_name: 'node',
                                       remote_invocable?: true, extension_dispatch_allowed?: true, lex_class: extension, runner_class: runner)
      allow(owner).to receive(:synchronize).and_yield
      allow(channel).to receive(:consumers).and_return('test' => consumer)
      allow(channel).to receive(:close) { allow(channel).to receive_messages(open?: false, active: false) }
      allow(consumer).to receive(:on_delivery)
      allow(queue).to receive(:consumer_count).and_return(1)
      allow(target).to receive(:unbind).and_return(true)
      allow(actor.queue).to receive(:new).and_return(queue)
      allow(queue).to receive_messages(channel: channel, tenant_id: 'first', passive?: false, name: 'node.worker.example.17', subscribe_with: true)
      allow(Legion::Transport::CONNECTOR::Consumer).to receive(:new).with(channel, queue, kind_of(String), false, false).and_return(consumer)
      allow(Legion::Transport::Connection).to receive(:with_binding_channel).with(session: session).and_yield(owner)
      allow(queue_class).to receive(:new).with(channel: owner, tenant_id: 'first').and_return(target)
      allow(target).to receive_messages(tenant_id: 'first', channel: owner, name: queue.name)
      allow(source).to receive(:new).with(channel: owner, tenant_id: 'first').and_return(exchange)
      allow(target).to receive(:bind).with(exchange, routing_key: anything) { |_, routing_key:| keys << routing_key }
    end

    it 'binds exactly once at activation and registers the consumer prepared by the host' do
      2.times { actor.prepare }
      expect(keys).to be_empty
      expect(actor).to have_received(:create_dedicated_channel).once
      expect(queue).not_to have_received(:subscribe_with)
      2.times { actor.activate }
      expect(keys).to eq(%w[node.worker.example.17 node.crypt.#])
      expect(queue).to have_received(:subscribe_with).once.with(consumer)
      actor.cancel
      expect(consumer).to have_received(:cancel)
      expect(channel).to have_received(:close)
      actor.prepare
      actor.activate
      expect(queue).to have_received(:subscribe_with).once
    end

    it 'unbinds the last receiver’s confirmed routes before native cancellation, including former service keys' do
      actor.prepare
      Legion::Settings.with_overlay(data: { connected: true }, cache: { connected: true }) { actor.activate }
      %w[node.worker.example.17 node.data.# node.cache.# node.crypt.#].each do |key|
        expect(target).to receive(:unbind).with(exchange, routing_key: key).ordered.and_return(true)
      end
      expect(consumer).to receive(:cancel).ordered
      actor.cancel
    end

    it 'leaves the binding owner and every route for another worker' do
      actor.prepare
      actor.activate
      allow(queue).to receive(:consumer_count).and_return(2)
      actor.cancel
      expect(target).not_to have_received(:unbind)
      expect(consumer).to have_received(:cancel)
      expect(owner).to be_open
    end

    it 'does not unbind after its consumer has already gone' do
      actor.prepare
      actor.activate
      allow(channel).to receive(:consumers).and_return({})
      actor.cancel
      expect(target).not_to have_received(:unbind)
    end

    it 'reports an unconfirmed unbind and still stops the consumer' do
      actor.prepare
      actor.activate
      allow(target).to receive(:unbind).and_return(false)
      expect { actor.cancel }.to raise_error(IOError, /unbinding not confirmed/)
      expect(consumer).to have_received(:cancel)
      expect(channel).to have_received(:close)
    end

    it 'does not register an actor cancelled after preparation' do
      actor.prepare
      actor.cancel
      actor.activate
      expect(consumer).to have_received(:cancel)
      expect(keys).to be_empty
      expect(queue).not_to have_received(:subscribe_with)
    end

    it 'closes failed preparation before any native consumer exists' do
      allow(Legion::Transport::CONNECTOR::Consumer).to receive(:new).and_return(nil)
      actor.prepare
      actor.cancel
      expect(channel).to have_received(:close)
      actor.activate
      expect(queue).not_to have_received(:subscribe_with)
    end

    it 'uses the actor settings again if the host withdraws remote permission' do
      actor.prepare
      allow(actor).to receive(:settings).and_return({ remote_invocable: false })
      expect { actor.activate }.to raise_error(IOError, /inactive/)
      expect(keys).to be_empty
      expect(queue).not_to have_received(:subscribe_with)
    end

    it 'uses the injected Data helper and the host cache flag independently' do
      actor.prepare
      allow(actor).to receive(:data_connected?).and_return(false)
      Legion::Settings.with_overlay(data: { connected: true }, cache: { connected: true }) { actor.activate }
      expect(actor).to have_received(:data_connected?).once
      expect(keys).to eq(%w[node.worker.example.17 node.cache.# node.crypt.#])
    end

    it 'evaluates connected Data and Cache only when the receiver activates' do
      actor.prepare
      Legion::Settings.with_overlay(data: { connected: true }, cache: { connected: true }) { actor.activate }
      expect(keys).to eq(%w[node.worker.example.17 node.data.# node.cache.# node.crypt.#])
    end

    it 'uses the receiver channel when transport supplies no binding owner' do
      allow(Legion::Transport::Connection).to receive(:with_binding_channel).with(session: session).and_yield(nil)
      allow(queue_class).to receive(:new).with(channel: channel, tenant_id: 'first').and_return(target)
      allow(target).to receive(:channel).and_return(channel)
      expect(source).to receive(:new).with(channel: channel, tenant_id: 'first').and_return(exchange)
      expect(queue).not_to receive(:bind)
      actor.prepare
      actor.activate
      expect(keys).to eq(%w[node.worker.example.17 node.crypt.#])
      expect(queue).to have_received(:subscribe_with).once.with(consumer)
    end

    it 'rejects a changed node identity while waiting to activate' do
      actor.prepare
      allow(target).to receive(:name).and_return('node.different')
      expect { actor.activate }.to raise_error(IOError, /address changed/)
      expect(keys).to be_empty
      expect(consumer).to have_received(:cancel)
      expect(queue).not_to have_received(:subscribe_with)
    end

    it 'rejects a changed tenant before binding' do
      actor.prepare
      allow(target).to receive(:tenant_id).and_return('second')
      expect { actor.activate }.to raise_error(IOError, /address changed/)
      expect(keys).to be_empty
      expect(queue).not_to have_received(:subscribe_with)
    end

    it 'checks ownership again after each broker operation' do
      actor.prepare
      allow(target).to receive(:bind) do
        allow(actor).to receive(:extension_dispatch_allowed?).and_return(false)
        true
      end
      expect { actor.activate }.to raise_error(IOError, /inactive/)
      expect(target).to have_received(:bind).once
      expect(consumer).to have_received(:cancel)
      expect(queue).not_to have_received(:subscribe_with)
    end

    it 'cancels an unconfirmed binding without subscribing' do
      actor.prepare
      allow(target).to receive(:bind).and_return(false)
      expect { actor.activate }.to raise_error(IOError, /not confirmed/)
      expect(consumer).to have_received(:cancel)
      expect(queue).not_to have_received(:subscribe_with)
    end

    [0, 1].each do |peers|
      it "cleans failed activation routes only with no surviving peer (#{peers} peers)" do
        actor.prepare
        allow(channel).to receive(:consumers).and_return({})
        allow(queue).to receive(:consumer_count).and_return(peers)
        allow(target).to receive(:bind).with(exchange, routing_key: 'node.crypt.#').and_return(false)
        expect { actor.activate }.to raise_error(IOError, /not confirmed/)
        if peers.zero?
          expect(target).to have_received(:unbind).with(exchange, routing_key: 'node.worker.example.17')
          expect(target).to have_received(:unbind).with(exchange, routing_key: 'node.crypt.#')
        else
          expect(target).not_to have_received(:unbind)
        end
        expect(queue).not_to have_received(:subscribe_with)
      end
    end

    it 'honors a remote runner preference over an extension default' do
      Legion::Settings.with_overlay(extensions: { node: { remote_invocable: false, runners: { node: { remote_invocable: true } } } }) do
        actor.prepare
        actor.activate
      end
      expect(queue).to have_received(:subscribe_with).once.with(consumer)
    end

    it 'blocks a runner that revoked remote execution after preparation' do
      actor.prepare
      runner.define_singleton_method(:remote_invocable?) { false }
      expect { actor.activate }.to raise_error(IOError, /inactive/)
      expect(keys).to be_empty
      expect(queue).not_to have_received(:subscribe_with)
    end

    {
      extension:       { remote_invocable: false },
      runner:          { runners: { node: { remote_invocable: false } } },
      disabled:        { enabled: false },
      disabled_actor:  { actors: { node: false } },
      disabled_runner: { runners: { node: { enabled: false } } }
    }.each do |name, settings|
      it "refuses an inactive #{name} at activation" do
        actor.prepare
        Legion::Settings.with_overlay(extensions: { node: settings }) do
          expect { actor.activate }.to raise_error(IOError, /inactive/)
        end
        expect(keys).to be_empty
        expect(queue).not_to have_received(:subscribe_with)
      end
    end
  end
end
