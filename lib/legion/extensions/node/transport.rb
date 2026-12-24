# frozen_string_literal: true

require 'legion/extensions/transport'

module Legion
  module Extensions
    module Node
      module Transport
        extend Legion::Extensions::Transport

        def self.additional_e_to_q
          # The per-node queue belongs to the receiver, never the build session.
          [{ from: 'cluster_control', to: 'cluster_control', routing_key: '#' }]
        end
      end
    end
  end
end
