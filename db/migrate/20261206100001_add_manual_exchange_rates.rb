# Manual exchange rates: the rates a user enters (manual_exchange_rates) and
# the daily exchange_rates rows derived from them, marked source = 'manual' so
# provider imports leave them alone.
class AddManualExchangeRates < ActiveRecord::Migration[8.1]
  def change
    add_column :exchange_rates, :source, :string, null: false, default: "provider"
    add_check_constraint :exchange_rates, "source IN ('provider', 'manual')", name: "chk_exchange_rates_source"

    create_table :manual_exchange_rates, id: :uuid do |t|
      t.string :from_currency, null: false
      t.string :to_currency, null: false
      t.date :date, null: false
      t.decimal :rate, null: false
      t.timestamps
    end
    add_index :manual_exchange_rates, %i[from_currency to_currency date], unique: true, name: "index_manual_exchange_rates_on_pair_and_date"
    add_check_constraint :manual_exchange_rates, "rate > 0", name: "chk_manual_exchange_rates_rate_positive"
    add_check_constraint :manual_exchange_rates, "from_currency <> to_currency", name: "chk_manual_exchange_rates_distinct_currencies"
  end
end
