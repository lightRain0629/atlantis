class AddParseErrorCodeToCaptures < ActiveRecord::Migration[8.1]
  def change
    add_column :captures, :parse_error_code, :string
  end
end
