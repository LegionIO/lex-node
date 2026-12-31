# frozen_string_literal: true

require 'legion/extensions/node/transport/queues/node'

module Legion
  module Extensions
    module Node
      module Actor
        class Node < Legion::Extensions::Actors::Subscription
          def initialize(local_registration: false, **)
            super(local_registration: true, **)
            @local_registration = local_registration
          end

          def queue
            Legion::Extensions::Node::Transport::Queues::Node::Handle
          end

          def prepare(**)
            return if @local_registration || @retired || @dedicated_channel&.open?

            verify_receiver!
            @activated = false
            super
          rescue StandardError => e
            cancel
            raise e
          end

          def activate(**)
            return if @local_registration || @retired || !@dedicated_channel
            return if @activated && @dedicated_channel.open?

            prepare unless @dedicated_channel.open?
            verify_receiver!
            raise IOError, 'Node receiver was not prepared' unless @consumer || transport_lite_mode?
            raise IOError, 'Node cannot bind a passive queue' if @queue.passive?

            Legion::Transport::Connection.with_binding_channel(session: @dedicated_channel.connection) do |channel|
              verify_receiver!
              target = Legion::Extensions::Node::Transport::Queues::Node.new(channel:   channel || @dedicated_channel,
                                                                             tenant_id: @queue.tenant_id)
              raise IOError, 'Node subscription address changed' unless target.name == @queue.name && target.tenant_id == @queue.tenant_id

              @receiver = target if channel
              bind_receiver(target)
              verify_receiver!
              # Keep registration and the last worker's unbind on the same monitor.
              super()
              @activated = !@consumer.nil?
            end
          rescue StandardError => e
            cancel
            raise e
          end

          def cancel(**)
            @retired = true
            return super if respond_to?(:wait_for_callbacks)
            return stop_receiver { super() } if @consumer

            @dedicated_channel.close if @dedicated_channel&.open?
            true
          end

          private

          # A draining host can stop admission well before it cancels the
          # consumer. Check for peers at the actual cancellation boundary.
          def finish_cancellation(**)
            stop_receiver { super() }
          end

          def stop_receiver
            return yield unless @receiver

            @receiver.channel.synchronize do
              begin
                unbind_last_receiver
              ensure
                cancelled = yield
              end
              cancelled
            end
          end

          def unbind_last_receiver
            return unless @consumer && @bound_keys&.any? && @dedicated_channel.open? && @receiver.channel.open?
            return unless @receiver.channel.connection.equal?(@dedicated_channel.connection)

            registered = @dedicated_channel.consumers.key?(@consumer.consumer_tag)
            return if @activated && !registered

            consumers = @queue.consumer_count
            return unless registered ? consumers == 1 : consumers.zero?

            # Auto-delete can briefly route a publication to a disappearing queue.
            # Wait for unbind-ok before the last consumer triggers deletion.
            until @bound_keys.empty?
              raise IOError, 'Node unbinding not confirmed' unless @receiver.unbind(@bound_exchange, routing_key: @bound_keys.first)

              @bound_keys.shift
            end
          end

          def bind_receiver(target)
            source = default_exchange
            exchange = source.instance_cache.bind({}) { source.new(channel: target.channel, tenant_id: target.tenant_id) }
            raise IOError, 'Node cannot bind a passive exchange' if exchange.passive?

            @bound_exchange = exchange
            @bound_keys = [target.queue_name]
            @bound_keys << 'node.data.#' if data_connected?
            # Cache driver state can differ from the connection flag advertised by the host.
            @bound_keys << 'node.cache.#' if Legion::Settings.dig(:cache, :connected)
            @bound_keys << 'node.crypt.#'
            @bound_keys.each do |key|
              verify_receiver!
              raise IOError, 'Node binding not confirmed' unless target.bind(exchange, routing_key: key)
            end
          end

          def verify_receiver!
            raise IOError, 'Node subscription stopped' if @retired || @callbacks_closed || Legion::Settings.dig(:client, :shutting_down)
            return if enabled? && remote_invocable? && extension_dispatch_allowed? && node_remote?

            raise IOError, 'Node subscription inactive'
          end

          def node_remote?
            config = settings
            return false if disabled_entry?(config)

            runner = config&.dig(:runners, actor_name.to_sym)
            return false if disabled_entry?(runner) || disabled_entry?(config&.dig(:actors, actor_name.to_sym))

            remote = runner[:remote_invocable] if runner.is_a?(Hash)
            remote = config[:remote_invocable] if remote.nil? && config
            return remote unless remote.nil?
            return runner_class.remote_invocable? if runner_class.respond_to?(:remote_invocable?)

            lex_class.remote_invocable?
          end

          def disabled_entry?(entry)
            entry == false || (entry.is_a?(Hash) && entry[:enabled] == false)
          end
        end
      end
    end
  end
end
