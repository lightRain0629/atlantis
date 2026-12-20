# A family's own LLM API key. The features it serves (`features`) run on the
# family's provider and model instead of the platform's routes: Ai::Router
# plans them on the key, which generations run on, and chat and capture parsing
# ask FamilyAiKey.provider_for before the platform's provider. Usage rows of
# calls on the key carry metadata["key"] = "family", so the platform's daily
# Ai::Quota leaves them out. A failing key never falls back to the platform key.
#
# The key is checked with a tiny chat call before it's saved (verify_and_save),
# and the base URL comes from the provider, never from the user, so a key can't
# point the server at another host.
class FamilyAiKey < ApplicationRecord
  include Encryptable

  PROVIDERS = {
    "gemini" => { base_url: "https://generativelanguage.googleapis.com/v1beta/openai", default_model: "gemini-2.5-flash" },
    "openai" => { base_url: Ai::Transport::Http::OPENAI_BASE, default_model: "gpt-4.1-mini" }
  }.freeze
  # The LLM features a key can serve on an OpenAI-compatible endpoint. Embeddings
  # and the vector store stay on the platform, and an external assistant answers
  # chat for families that chose one. enhance_merchants shares detect_merchants'
  # consent row, so the two are always served together.
  FEATURES = %w[parse_capture chat categorize detect_merchants enhance_merchants bill_setup extract_pdf].freeze
  # What a person chooses from: enhance_merchants comes with detect_merchants.
  CHOICES = (FEATURES - %w[enhance_merchants]).freeze
  # What the providers' chat models can do. They take images too; a PDF is read
  # as text first on Gemini's compatible endpoint, and natively on OpenAI's.
  CAPABILITIES = %i[structured_output tools streaming vision].freeze
  MODEL_FORMAT = %r{\A[A-Za-z0-9][A-Za-z0-9._:/-]{0,99}\z}
  MAX_KEY_LENGTH = 500
  VERIFY_TIMEOUT = 20
  CALL_TIMEOUT = 60
  ENDPOINT_PREFIX = "family_"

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

  before_validation :apply_default_model, :normalize_features

  validates :provider, inclusion: { in: PROVIDERS.keys }
  validates :api_key, presence: true, length: { maximum: MAX_KEY_LENGTH }
  validates :model, presence: true, format: { with: MODEL_FORMAT, allow_blank: true }
  validates :family_id, uniqueness: true
  validate :features_known

  def self.default_model_for(provider) = PROVIDERS.dig(provider.to_s, :default_model)

  # Endpoints built from a family key (config_model) are named family_<provider>.
  def self.endpoint_name?(name) = name.to_s.start_with?(ENDPOINT_PREFIX)

  # The provider a call site uses for this family and feature: the family's key
  # when it serves the feature, otherwise nil, so the caller keeps the
  # platform's provider (`FamilyAiKey.provider_for(family, :chat) || ...`).
  def self.provider_for(family, feature)
    key = family&.ai_key
    key.llm_provider if key&.serves?(feature)
  end

  # Whether calls for this feature go to the key. Categorization stays with Jev
  # when the instance uses it, and chat with an external assistant.
  def serves?(feature)
    feature = feature.to_s
    return false if feature == "categorize" && Ai::LegacyEnvConfig.categorization_provider == "jev"
    return false if feature == "chat" && family.chat_mode_external?

    features.include?(feature)
  end

  # Checks the key with the provider, outside any database transaction, then
  # saves it. Nothing is saved when the provider refuses it. A second key saved
  # for the family at the same moment fails with an error instead of a 500.
  def verify_and_save
    return false unless valid?

    verify_key if needs_verification?
    return false if errors.any?

    save
  rescue ActiveRecord::RecordNotUnique
    errors.add(:base, :already_added)
    false
  end

  def base_url = PROVIDERS.fetch(provider)[:base_url]

  def api_key_last4 = api_key.to_s.last(4)

  # The provider every call on this key goes through (FamilyAiKey::LlmProvider).
  def llm_provider
    FamilyAiKey::LlmProvider.new(api_key, uri_base: base_url, model: model, family: family, request_timeout: CALL_TIMEOUT)
  end

  # The key and model as the Ai::Config values the router plans with and a
  # transport takes.
  def config_model(timeout: CALL_TIMEOUT)
    endpoint = Ai::Config::Endpoint.new(
      name: "#{ENDPOINT_PREFIX}#{provider}", protocol: :compatible, preset: provider, base_url: base_url, api_key: api_key,
      location: :cloud, timeout_seconds: timeout
    )
    Ai::Config::Model.new(endpoint: endpoint, name: model, capabilities: CAPABILITIES)
  end

  private
    # A model belongs to its provider: switching provider without naming a new
    # model takes the new provider's default instead of keeping the old one.
    def apply_default_model
      self.model = nil if persisted? && will_save_change_to_provider? && model == model_in_database
      self.model = model.to_s.strip.presence || self.class.default_model_for(provider)
      self.api_key = api_key.to_s.strip.presence
    end

    # Known features in FEATURES order, with enhance_merchants following
    # detect_merchants.
    def normalize_features
      list = Array(features).map(&:to_s).compact_blank.uniq - %w[enhance_merchants]
      list << "enhance_merchants" if list.include?("detect_merchants")
      self.features = (FEATURES & list) + (list - FEATURES)
    end

    def features_known
      errors.add(:features, :inclusion) if (features - FEATURES).any?
    end

    def needs_verification?
      errors.none? && (new_record? || will_save_change_to_api_key? || will_save_change_to_provider? || will_save_change_to_model?)
    end

    # The same chat probe the AI health page uses (Ai::Transport#probe): a
    # 16-token "Reply with OK." on the provider's endpoint.
    def verify_key
      model = config_model(timeout: VERIFY_TIMEOUT)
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
