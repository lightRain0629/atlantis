# Answers whether this instance can send email that a feature would otherwise
# replace with a shareable link (today: invitations).
#
# Managed instances always send. A self-hosted instance may run without an
# outgoing mail server, so it sends only when the running mailer can deliver:
# with SMTP that means an address is set (production reads it from
# SMTP_ADDRESS); any other delivery method (letter_opener in development,
# :test in tests) needs no server and counts as configured. Like
# ConfigurationHealth#smtp, this reads the running mailer settings rather than
# ENV, so it matches what ActionMailer will actually do.
module OutgoingEmail
  def self.available?
    return true unless Rails.configuration.app_mode.self_hosted?
    return false unless ApplicationMailer.perform_deliveries
    return true unless ApplicationMailer.delivery_method == :smtp

    ApplicationMailer.smtp_settings.to_h.symbolize_keys[:address].present?
  end
end
