class AddParseErrorResetsAtToCaptures < ActiveRecord::Migration[8.1]
  def change
    add_column :captures, :parse_error_resets_at, :datetime
  end
end
