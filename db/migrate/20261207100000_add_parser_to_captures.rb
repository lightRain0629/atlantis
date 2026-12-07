class AddParserToCaptures < ActiveRecord::Migration[8.1]
  def change
    add_column :captures, :parser, :string
  end
end
