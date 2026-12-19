# Links to this installation's own contact channels and source, configured in
# config/initializers/contact.rb. Each returns nil when its setting is empty.
module ContactHelper
  def support_email
    Rails.configuration.x.contact.email.to_s.strip.presence
  end

  # The Telegram username, without the leading "@".
  def support_telegram
    Rails.configuration.x.contact.telegram.to_s.strip.delete_prefix("@").presence
  end

  def support_telegram_url
    "https://t.me/#{support_telegram}" if support_telegram
  end

  def support_email_url(subject: nil)
    return unless support_email

    subject.present? ? "mailto:#{support_email}?subject=#{ERB::Util.url_encode(subject)}" : "mailto:#{support_email}"
  end

  # The one link for "Contact": Telegram when set, otherwise email.
  def support_contact_url
    support_telegram_url || support_email_url
  end

  def source_code_url
    Rails.configuration.x.contact.source_url.to_s.strip.delete_suffix("/").presence
  end

  # A file in this installation's source, e.g. "docs/hosting/docker.md".
  def source_file_url(path)
    "#{source_code_url}/blob/main/#{path}" if source_code_url
  end

  def source_commit_url(sha)
    "#{source_code_url}/commit/#{sha}" if source_code_url && sha.present?
  end
end
