# Where people using this installation reach the people who run it, and where
# its source lives. An empty value hides the links that use it.
Rails.application.configure do
  config.x.contact = ActiveSupport::OrderedOptions.new
  config.x.contact.email = ENV.fetch("SUPPORT_EMAIL", "n.umyt@proton.me")
  config.x.contact.telegram = ENV.fetch("SUPPORT_TELEGRAM", "UmytN")
  config.x.contact.source_url = ENV.fetch("SOURCE_URL", "https://github.com/lightRain0629/atlantis")
end
