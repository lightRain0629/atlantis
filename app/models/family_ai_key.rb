# A family's own LLM API key. With one, the family's capture parses go to its
# own provider instead of the platform's routes, and their usage rows carry
# metadata["key"] = "family", so the platform's daily quota leaves them out.
# A failing key never falls back to the platform key (Capture::LlmProviderChain).
#
# The key is checked with a tiny chat call before it's saved, and the base URL
# comes from the provider, never from the user, so a key can't point the
# server at another host.
class FamilyAiKey < ApplicationRecord
  include Encryptable

  PROVIDERS = {
    "gemini" => { base_url: "https://generativelanguage.googleapis.com/v1beta/openai", default_model: "gemini-2.5-flash" },
    "openai" => { base_url: Ai::Transport::Http::OPENAI_BASE, default_model: "gpt-4.1-mini" }
  }.freeze
  MODEL_FORMAT = %r{\A[A-Za-z0-9][A-Za-z0-9._:/-]{0,99}\z}
  MAX_KEY_LENGTH = 500
  VERIFY_TIMEOUT = 20

  # Why the test call failed, as [attribute, error key].
  VERIFICATION_ERRORS = {
    Ai::Error::Unauthorized => [ :api_key, :refused ],
    Ai::Error::NoCredit => [ :api_key, :no_credit ],
    Ai::Error::RateLimited => [ :api_key, :rate_limited ],
    Ai::Error::ModelMissing => [ :model, :model_missing ],
    Ai::Error::Unreachable => [ :api_key, :unreachable ],
    Ai::Error::Timeout => [ :api_key, :unreachable ],
    Ai::Error::Upstream => [ :api_key, :unreachable ]
  }.freeze

  encrypts :api_key if encryption_ready?

  belongs_to :family

  before_validation :apply_default_model

  validates :provider, inclusion: { in: PROVIDERS.keys }
  validates :api_key, presence: true, length: { maximum: MAX_KEY_LENGTH }
  validates :model, presence: true, format: { with: MODEL_FORMAT, allow_blank: true }
  validates :family_id, uniqueness: true
  validate :key_answers, if: :needs_verification?

  def self.default_model_for(provider) = PROVIDERS.dig(provider.to_s, :default_model)

  def base_url = PROVIDERS.fetch(provider)[:base_url]

  def api_key_last4 = api_key.to_s.last(4)

  # The provider capture parsing calls with this key.
  def llm_provider
    FamilyAiKey::LlmProvider.new(api_key, uri_base: base_url, model: model)
  end

  # The key and model as the Ai::Config values a transport takes, for the test call.
  def config_model
    endpoint = Ai::Config::Endpoint.new(
      name: "family_#{provider}", protocol: :compatible, preset: provider, base_url: base_url, api_key: api_key,
      location: :cloud, timeout_seconds: VERIFY_TIMEOUT
    )
    Ai::Config::Model.new(endpoint: endpoint, name: model, capabilities: %i[structured_output])
  end

  private
    def apply_default_model
      self.model = model.to_s.strip.presence || self.class.default_model_for(provider)
      self.api_key = api_key.to_s.strip.presence
    end

    def needs_verification?
      errors.none? && (new_record? || will_save_change_to_api_key? || will_save_change_to_provider? || will_save_change_to_model?)
    end

    # The same chat probe the AI health page uses (Ai::Transport#probe): a
    # 16-token "Reply with OK." on the provider's endpoint.
    def key_answers
      model = config_model
      Ai::Transport.for(model.endpoint).probe(model, :chat, timeout: VERIFY_TIMEOUT)
      self.last_verified_at = Time.current
    rescue Ai::Error::InvalidOutput
      # The provider took the key and answered, without text: a thinking model
      # can spend the probe's few tokens before writing any.
      self.last_verified_at = Time.current
    rescue Ai::Error::Base => error
      attribute, key = VERIFICATION_ERRORS.fetch(error.class, [ :api_key, :unverified ])
      errors.add(attribute, key)
    end
end
