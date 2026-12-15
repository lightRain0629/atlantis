require "test_helper"

class OutgoingEmailTest < ActiveSupport::TestCase
  setup do
    ApplicationMailer.stubs(:perform_deliveries).returns(true)
    ApplicationMailer.stubs(:delivery_method).returns(:smtp)
    ApplicationMailer.stubs(:smtp_settings).returns({ address: nil })
  end

  test "managed instances always send, even without an SMTP address" do
    Rails.configuration.stubs(:app_mode).returns("managed".inquiry)

    assert OutgoingEmail.available?
  end

  test "self-hosted sends when an SMTP address is set" do
    self_hosted
    ApplicationMailer.stubs(:smtp_settings).returns({ "address" => "smtp.example.test" })

    assert OutgoingEmail.available?
  end

  test "self-hosted does not send without an SMTP address" do
    self_hosted

    assert_not OutgoingEmail.available?
  end

  test "self-hosted treats a non-SMTP delivery method as configured" do
    self_hosted
    ApplicationMailer.stubs(:delivery_method).returns(:letter_opener)

    assert OutgoingEmail.available?
  end

  test "self-hosted does not send when deliveries are turned off" do
    self_hosted
    ApplicationMailer.stubs(:perform_deliveries).returns(false)
    ApplicationMailer.stubs(:smtp_settings).returns({ address: "smtp.example.test" })

    assert_not OutgoingEmail.available?
  end

  private
    def self_hosted
      Rails.configuration.stubs(:app_mode).returns("self_hosted".inquiry)
    end
end
