require "test_helper"

# The "What's new" popup shows the newest entry of docs/personal/changelog
# instead of upstream's GitHub releases.
class OwnReleaseHighlightTest < ActionDispatch::IntegrationTest
  setup do
    Changelog.stubs(:source).with(:en).returns("# What's new\n\n## 20 December 2026\n- **New footer.**\n\n## 17 December 2026\n- Older.\n")
    Provider::Registry.expects(:get_provider).with(:github).never
    sign_in @user = users(:family_admin)
    @user.update!(preferences: {})
  end

  test "the dashboard mounts the popup for the newest changelog entry" do
    get root_path

    assert_response :ok
    assert_select "[data-controller='release-highlight'][data-release-highlight-tag-value=?]", "v2026.12.20"
  end

  test "the popup shows the newest entry without asking GitHub" do
    get release_highlight_path

    assert_response :ok
    assert_select "h2", text: "20 December 2026"
    assert_select "strong", text: "New footer."
    assert_no_match(/Older/, response.body)
  end

  test "dismissing the entry hides the popup until a newer entry" do
    patch release_highlight_dismiss_path, params: { tag: "v2026.12.20" }
    assert_response :ok

    get release_highlight_path
    assert_response :no_content

    get root_path
    assert_select "[data-controller='release-highlight']", count: 0
  end
end
