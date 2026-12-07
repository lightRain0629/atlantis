class CreateFamilyAiKeys < ActiveRecord::Migration[8.1]
  def change
    create_table :family_ai_keys, id: :uuid do |t|
      t.references :family, null: false, foreign_key: true, type: :uuid, index: { unique: true }
      t.string :provider, null: false
      t.text :api_key, null: false
      t.string :model, null: false
      t.datetime :last_verified_at

      t.timestamps
    end
  end
end
