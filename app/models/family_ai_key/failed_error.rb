# The family's own AI key failed (revoked, out of credit, rate limited or its
# provider unreachable). Its message is safe to show and asks the person to fix
# the key or remove it; `user_message` lets chat show it as written.
class FamilyAiKey::FailedError < Provider::Openai::Error
  def initialize(reason)
    reason_text = I18n.t("family_ai_key.failure_reasons.#{reason}", default: reason.to_s.humanize(capitalize: false))
    super(I18n.t("family_ai_key.errors.failed", reason: reason_text), failure_code: reason)
  end

  def user_message = message
end
