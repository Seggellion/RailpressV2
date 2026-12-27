# frozen_string_literal: true

class Current < ActiveSupport::CurrentAttributes
  # theme_choices: one theme choice per web request; nil outside a request.
  attribute :user_session, :theme_choices
  def user
    user_session&.user
  end
end
