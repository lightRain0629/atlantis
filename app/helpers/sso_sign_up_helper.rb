# Buttons for signing up with an SSO provider on the registration page.
module SsoSignUpHelper
  # Offered with an invitation (the account joins its family) or when
  # just-in-time account creation is open; never in link-only mode without one.
  def sso_sign_up_buttons(invitation)
    return [] unless invitation.present? || !AuthConfig.jit_link_only?

    query = invitation ? "?#{{ invitation: invitation.token }.to_query}" : ""
    AuthConfig.sso_providers.map do |provider|
      google = provider[:id].to_s == "google" || provider[:strategy].to_s == "google_oauth2"
      provider_label = google ? "Google" : t("registrations.sso_sign_up.providers.#{provider[:id]}", default: provider[:name].to_s.titleize)

      {
        href: "/auth/#{provider[:name]}#{query}",
        text: t("registrations.sso_sign_up.button", provider: provider_label),
        icon: google ? "google-icon" : provider[:icon].presence,
        icon_custom: google
      }
    end
  end
end
