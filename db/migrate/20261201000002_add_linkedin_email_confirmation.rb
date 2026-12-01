# frozen_string_literal: true

class AddLinkedinEmailConfirmation < ActiveRecord::Migration[8.1]
  def change
    change_table :linkedin_oauth_attempts, bulk: true do |t|
      t.string :authentication_profile, limit: 32, null: false, default: "strict_oidc"
      t.string :confirmation_digest, limit: 64
      t.text :confirmation_ciphertext
      t.datetime :confirmation_delivered_at
      t.index :confirmation_digest, unique: true, name: "index_linkedin_attempts_on_confirmation_digest"
    end
  end
end
