require "test_helper"

class ChangelogTest < ActiveSupport::TestCase
  EN = <<~MD
    # What's new in Atlantis

    ## 20 December 2026
    - New footer.

    ## 17 December 2026
    - Older change.
  MD

  RU = <<~MD
    # Что нового в Atlantis

    ## 20 декабря 2026
    - Новый подвал.

    ## 17 декабря 2026
    - Старое изменение.
  MD

  setup do
    Changelog.stubs(:source).with(:en).returns(EN)
    Changelog.stubs(:source).with(:ru).returns(RU)
  end

  test "the newest entry's tag comes from its English date" do
    assert_equal "v2026.12.20", Changelog.latest_tag
  end

  test "the newest entry in the reader's language" do
    assert_equal({ name: "20 December 2026", markdown: "- New footer." }, Changelog.latest_entry("v2026.12.20", :en))
    assert_equal({ name: "20 декабря 2026", markdown: "- Новый подвал." }, Changelog.latest_entry("v2026.12.20", :ru))
  end

  test "no entry for a tag that is no longer the newest" do
    assert_nil Changelog.latest_entry("v2026.12.17", :en)
    assert_nil Changelog.latest_entry(nil, :en)
  end

  test "no tag without a changelog or with an unreadable date" do
    Changelog.stubs(:source).with(:en).returns(nil)
    assert_nil Changelog.latest_tag

    Changelog.stubs(:source).with(:en).returns("## Soon\n- Something.")
    assert_nil Changelog.latest_tag
  end

  test "the real changelog has a dated newest entry" do
    Changelog.unstub(:source)

    assert_match(/\Av\d{4}\.\d{2}\.\d{2}\z/, Changelog.latest_tag)
    assert Changelog.latest_entry(Changelog.latest_tag, :ru)
  end
end
