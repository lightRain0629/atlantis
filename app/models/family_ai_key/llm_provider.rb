# Provider::Openai on a family's own key. The instance's OPENAI_EXTRA_HEADERS
# can carry the platform gateway's credentials, so none go to the family's
# provider.
class FamilyAiKey::LlmProvider < Provider::Openai
  def self.extra_headers = {}
end
