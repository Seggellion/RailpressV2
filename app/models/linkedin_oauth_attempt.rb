# frozen_string_literal: true

class LinkedinOauthAttempt < ApplicationRecord
  include SecurityDeadline
  LIFETIME = 5.minutes
  belongs_to :site
end
