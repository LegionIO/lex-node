# frozen_string_literal: true

require 'simplecov'
SimpleCov.start

require 'bundler/setup'
require 'legion/logging'
require 'legion/settings'
require 'legion/cache/helper'
require 'legion/crypt/helper'
require 'legion/data/helper'
require 'legion/json/helper'
require 'legion/transport'

module Legion
  module Extensions
    module Helpers
      module Lex
        include Legion::Logging::Helper
        include Legion::Settings::Helper
        include Legion::Cache::Helper
        include Legion::Crypt::Helper
        include Legion::Data::Helper
        include Legion::JSON::Helper
        include Legion::Transport::Helper
      end
    end

    module Actors
      class Subscription
        include Helpers::Lex

        def initialize(**); end

        def prepare(**)
          @dedicated_channel = create_dedicated_channel
          @queue = queue.new
          @consumer = Legion::Transport::CONNECTOR::Consumer.new(@dedicated_channel, @queue, 'test', false, false)
        end

        def activate(**)
          @queue.subscribe_with(@consumer)
        end

        def cancel(**)
          return true if @callback_pending

          finish_cancellation
        end

        def wait_for_callbacks(**)
          @callback_pending = false
          finish_cancellation
        end

        def finish_cancellation(**)
          @consumer&.cancel
          @dedicated_channel&.close
          true
        end
        private :finish_cancellation

        def process_message(message, _metadata, _delivery_info)
          [:processed, message]
        end
      end

      class Every
        include Helpers::Lex
      end

      class Once
        include Helpers::Lex
      end
    end
  end
end

RSpec.configure do |config|
  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }
end
