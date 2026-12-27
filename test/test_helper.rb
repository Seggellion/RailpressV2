ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

# Tests keep their observations in docs/evidence, which is not in Git. A clean checkout has to make the folder first.
ENV["RAILPRESS_EVIDENCE_MILESTONE"] ||= "local"
FileUtils.mkdir_p(Rails.root.join("docs/evidence", ENV["RAILPRESS_EVIDENCE_MILESTONE"]))

class ActiveSupport::TestCase
  parallelize(workers: 1)
end

ActiveRecord::Migration.check_pending_migrations

require_relative "support/schema_integrity"
TestSchemaIntegrity.guard!

class ActiveSupport::TestCase
  setup { TestSchemaIntegrity.guard! }
  teardown { TestSchemaIntegrity.guard! }
end

require_relative "support/identity_test_support"
ActiveModel::SecurePassword.min_cost = true
