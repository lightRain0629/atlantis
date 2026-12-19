require "test_helper"

class ContactHelperTest < ActionView::TestCase
  setup do
    @contact = Rails.configuration.x.contact
  end

  test "builds Telegram, email and commit links from the settings" do
    @contact.stubs(:telegram).returns("@UmytN")
    @contact.stubs(:email).returns("n.umyt@proton.me")
    @contact.stubs(:source_url).returns("https://github.com/lightRain0629/atlantis/")

    assert_equal "UmytN", support_telegram
    assert_equal "https://t.me/UmytN", support_telegram_url
    assert_equal "https://t.me/UmytN", support_contact_url
    assert_equal "mailto:n.umyt@proton.me?subject=Atlantis%3A%20bug%20report", support_email_url(subject: "Atlantis: bug report")
    assert_equal "https://github.com/lightRain0629/atlantis", source_code_url
    assert_equal "https://github.com/lightRain0629/atlantis/blob/main/docs/hosting/docker.md", source_file_url("docs/hosting/docker.md")
    assert_equal "https://github.com/lightRain0629/atlantis/commit/abc123", source_commit_url("abc123")
  end

  test "contact falls back to email without Telegram" do
    @contact.stubs(:telegram).returns("")
    @contact.stubs(:email).returns("n.umyt@proton.me")

    assert_nil support_telegram_url
    assert_equal "mailto:n.umyt@proton.me", support_contact_url
  end

  test "empty settings hide the links" do
    @contact.stubs(:telegram).returns(" ")
    @contact.stubs(:email).returns(nil)
    @contact.stubs(:source_url).returns("")

    assert_nil support_contact_url
    assert_nil support_email_url(subject: "x")
    assert_nil source_code_url
    assert_nil source_file_url("docs/hosting/docker.md")
    assert_nil source_commit_url("abc123")
  end
end
