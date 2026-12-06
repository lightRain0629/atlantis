class CreateCounterparties < ActiveRecord::Migration[8.1]
  def change
    create_table :counterparties, id: :uuid do |t|
      t.references :family, null: false, foreign_key: true, type: :uuid
      t.string :name, null: false
      t.string :aliases, array: true, null: false, default: []
      t.text :notes
      t.timestamps
    end
    add_index :counterparties, "family_id, lower(name)", unique: true, name: "index_counterparties_on_family_id_and_lower_name"

    add_reference :accounts, :counterparty, type: :uuid, foreign_key: true, index: true
  end
end
