# frozen_string_literal: true

module Railpress
  module Extensions
    module DecisionAuthority
      PREFIX = "module_decision_authority:"
      module_function

      # Call within the site's decision transaction. The marker contains an
      # opaque revision only. Native recovery compares it with signed evidence.
      def advance!(site, module_id, subject)
        scope = "#{PREFIX}#{Extensions.uuid!(site)}:#{Extensions.id!(module_id)}"
        row = ::PlatformState.find_or_initialize_by(scope_name: scope, key_name: Extensions.uuid!(subject))
        row.update!(payload: { "revision" => SecureRandom.uuid })
      end
    end
  end
end
