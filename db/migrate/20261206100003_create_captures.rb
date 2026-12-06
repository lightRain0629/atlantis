class CreateCaptures < ActiveRecord::Migration[8.1]
  def change
    create_table :captures, id: :uuid do |t|
      t.references :family, null: false, type: :uuid, foreign_key: true
      t.references :user, null: false, type: :uuid, foreign_key: { on_delete: :cascade }, index: false
      t.string :status, null: false, default: "draft"
      t.string :source, null: false, default: "api"
      t.string :mode, null: false, default: "auto"
      t.string :locale
      t.string :client_ref
      t.text :input_text
      t.jsonb :operations, null: false, default: []
      t.jsonb :questions, null: false, default: []
      t.jsonb :answers, null: false, default: []
      t.text :speech
      t.text :parse_error
      t.uuid :entry_ids, array: true, null: false, default: []
      t.datetime :auto_saved_at
      t.datetime :confirmed_at
      t.datetime :discarded_at
      t.timestamps
    end

    add_index :captures, [ :user_id, :created_at ]
    add_index :captures, [ :user_id, :client_ref ], unique: true, where: "client_ref IS NOT NULL"
  end
end
