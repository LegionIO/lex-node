# frozen_string_literal: true

module Legion
  module Extensions
    module Node
      module Transport
        module Queues
          class Node < Legion::Transport::Queue
            # Some hosts create a handle in the actor constructor as well as in
            # preparation. Only the receiver's binding channel declares the queue.
            class Handle < Node
              def initialize(**)
                super(**, no_declare: true)
              end
            end

            def queue_name
              "node.#{Legion::Settings[:client][:name]}"
            end

            def queue_options
              {
                durable:     false,
                exclusive:   false,
                auto_delete: true,
                arguments:   { 'x-queue-type': 'classic' }
              }
            end
          end
        end
      end
    end
  end
end
