require "test_helper"

class AtlantisGuideAssetsTest < ActiveSupport::TestCase
  test "the guide shows this installation's screenshots where it has them" do
    load_path = Rails.application.assets.load_path

    %w[guide-create-account.png guide-empty-dashboard.png guide-dashboard-one-account.png].each do |name|
      assert_equal Rails.root.join("docs/personal/guide-assets", name), load_path.find(name).path
    end
    assert_equal Rails.root.join("docs/onboarding/assets/guide-expense-form.png"), load_path.find("guide-expense-form.png").path
  end
end
