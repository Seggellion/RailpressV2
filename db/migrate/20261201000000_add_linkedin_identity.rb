# frozen_string_literal: true

class AddLinkedinIdentity < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :sites, name: "site_membership_policy"
    add_check_constraint :sites, "membership_mode IN ('disabled','email','discord','both','linkedin','email_linkedin','discord_linkedin','all') AND membership_version >= 0", name: "site_membership_policy"
    add_column :sites, :linkedin_staff_enabled, :boolean, null: false, default: false

    remove_check_constraint :member_sessions, name: "member_session_authority"
    add_check_constraint :member_sessions, "authentication_method IN ('email','discord','linkedin') AND auth_version >= 0", name: "member_session_authority"
    remove_check_constraint :members, name: "member_mailbox_proof"
    add_check_constraint :members, "(email IS NULL AND email_key IS NULL AND email_verified_at IS NULL AND email_proof IS NULL) OR (email IS NOT NULL AND email_key IS NOT NULL AND email_verified_at IS NOT NULL AND email_proof IN ('mailbox','discord','linkedin'))", name: "member_mailbox_proof"

    create_table :linkedin_identities do |t|
      t.references :site, null: false, foreign_key: true
      t.references :member, foreign_key: { on_delete: :cascade }
      t.references :user, foreign_key: { on_delete: :cascade }
      t.string :audience, limit: 12, null: false
      t.string :client_binding, limit: 64, null: false
      t.string :subject_digest, limit: 64, null: false
      t.timestamps
      t.index [ :site_id, :audience, :client_binding, :subject_digest ], unique: true, name: "linkedin_identity_scope_unique"
      t.index [ :site_id, :member_id ], unique: true, name: "linkedin_member_identity_unique"
      t.index [ :site_id, :user_id ], unique: true, name: "linkedin_staff_identity_unique"
    end
    add_check_constraint :linkedin_identities, "(audience = 'member' AND member_id IS NOT NULL AND user_id IS NULL) OR (audience = 'staff' AND user_id IS NOT NULL AND member_id IS NULL)",
      name: "linkedin_identity_principal"

    create_table :linkedin_oauth_attempts do |t|
      t.references :site, null: false, foreign_key: true
      t.references :member_session, foreign_key: { on_delete: :nullify }
      t.references :user_session, foreign_key: { on_delete: :nullify }
      t.string :audience, limit: 12, null: false
      t.string :purpose, limit: 12, null: false
      t.string :state_digest, limit: 64, null: false
      t.string :browser_digest, limit: 64, null: false
      t.string :code_digest, limit: 64
      t.text :proof_ciphertext, null: false
      t.string :configuration_digest, limit: 64, null: false
      t.integer :policy_version, null: false
      t.datetime :expires_at, null: false
      t.json :deadline_binding
      t.datetime :deadline_expired_at
      t.datetime :used_at
      t.timestamps
      t.index :state_digest, unique: true
      t.index :code_digest, unique: true
      t.index [ :site_id, :expires_at ]
    end
    add_check_constraint :linkedin_oauth_attempts, "audience IN ('member','staff') AND purpose IN ('signin','link')",
      name: "linkedin_attempt_authority"
  end
end
