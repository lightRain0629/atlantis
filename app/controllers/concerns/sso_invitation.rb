# Finds the invitation a pending SSO sign-in may create an account for.
module SsoInvitation
  extend ActiveSupport::Concern

  private
    # The invitation whose sign-up page the sign-in started from (its token
    # travelled through the provider as an OmniAuth param), or else a pending
    # invitation for the provider's email. The token wins, so an invitee whose
    # provider email differs (Apple's Hide My Email) still joins the family.
    def sso_invitation_for(pending_auth)
      return if pending_auth.blank?

      token = pending_auth["invitation_token"].presence
      invitation = Invitation.pending.find_by(token: token) if token
      invitation || (Invitation.pending.find_by(email: pending_auth["email"]) if pending_auth["email"].present?)
    end
end
