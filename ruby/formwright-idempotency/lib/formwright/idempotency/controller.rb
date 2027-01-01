# frozen_string_literal: true

module Formwright
  module Idempotency
    # The +idempotent+ class method of a Rails controller. The Railtie includes it in each
    # controller.
    #
    #   class OrdersController < ApplicationController
    #     idempotent only: :create
    #   end
    #
    # A request to such an action with no Idempotency-Key gets 400 missing-key. The middleware
    # protects each request with a key, as for each other route.
    module Controller
      def self.included(base)
        base.extend(ClassMethods)
      end

      # The class methods of a controller.
      module ClassMethods
        # Requires an Idempotency-Key for the actions. It takes the options of before_action,
        # for example only: and except:.
        def idempotent(**options)
          before_action(:require_idempotency_key, **options)
        end
      end

      private

      def require_idempotency_key
        engine = request.env[Middleware::ENGINE]
        unless engine
          raise "Formwright::Idempotency::Middleware is not in the middleware stack. Set config.idempotency.store."
        end
        return unless request.env[Middleware::PASS_REASON] == :missing_key

        problem = engine.refuse_missing_key(request_method: request.request_method, path: request.path)
        problem.headers.each { |name, value| response.headers[name] = value }
        self.status = problem.status
        self.response_body = problem.body
      end
    end
  end
end
