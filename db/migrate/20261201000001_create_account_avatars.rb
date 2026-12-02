# frozen_string_literal: true

class CreateAccountAvatars < ActiveRecord::Migration[8.1]
  def change
    create_table :account_avatars do |t|
      t.references :site, null: false, foreign_key: { on_delete: :cascade }
      t.references :member, null: false, foreign_key: { on_delete: :cascade }
      t.references :blob, null: false, foreign_key: { to_table: :active_storage_blobs }
      t.string :provider, limit: 20, null: false
      t.string :source_sha256, limit: 64, null: false
      t.string :sha256, limit: 64, null: false
      t.timestamps
      t.index [ :member_id, :sha256 ], unique: true
    end
  end
end
