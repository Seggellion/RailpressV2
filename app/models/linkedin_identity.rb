# frozen_string_literal: true

class LinkedinIdentity < ApplicationRecord
  belongs_to :site
  belongs_to :member, optional: true
  belongs_to :user, optional: true
end
