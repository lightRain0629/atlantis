class AddFeaturesToFamilyAiKeys < ActiveRecord::Migration[8.1]
  # Every LLM feature a family key can serve when the key was added; existing
  # keys get them all, as new keys do.
  DEFAULT_FEATURES = %w[parse_capture chat categorize detect_merchants enhance_merchants bill_setup extract_pdf].freeze

  def change
    add_column :family_ai_keys, :features, :string, array: true, null: false, default: DEFAULT_FEATURES
  end
end
