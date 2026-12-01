# frozen_string_literal: true

class AccountAvatar < ApplicationRecord
  belongs_to :site
  belongs_to :member
  belongs_to :blob, class_name: "ActiveStorage::Blob"

  def self.current_for(member)
    where(site_id: member.site_id, member_id: member.id).order(updated_at: :desc, id: :desc).first if member.active?
  end
end
